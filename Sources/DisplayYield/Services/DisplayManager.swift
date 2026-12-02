import Foundation
import CoreGraphics
import AppKit
import ServiceManagement

enum StatusBannerKind: Equatable {
    case info
    case success
    case warning
    case error
}

struct StatusBanner: Equatable {
    let message: String
    let kind: StatusBannerKind
}

@MainActor
final class DisplayManager: ObservableObject {
    static let shared = DisplayManager()

    @Published private(set) var displays: [DisplayDevice] = []
    @Published private(set) var busyUUID: String?
    @Published var statusBanner: StatusBanner?
    @Published var quickTargetUUID: String? {
        didSet { defaults.set(quickTargetUUID, forKey: Keys.quickTargetUUID) }
    }
    @Published var restoreOnQuit: Bool {
        didSet { defaults.set(restoreOnQuit, forKey: Keys.restoreOnQuit) }
    }
    @Published var globalHotkeysEnabled: Bool {
        didSet {
            defaults.set(globalHotkeysEnabled, forKey: Keys.globalHotkeysEnabled)
            onHotkeysSettingChanged?(globalHotkeysEnabled)
        }
    }
    @Published var autoSwitchDDCBeforeYield: Bool {
        didSet { defaults.set(autoSwitchDDCBeforeYield, forKey: Keys.autoSwitchDDCBeforeYield) }
    }
    @Published var defaultPCInput: DDCInputSource {
        didSet { defaults.set(Int(defaultPCInput.rawValue), forKey: Keys.defaultPCInput) }
    }
    @Published var launchAtLogin: Bool = false

    var onDisplaysChanged: (([DisplayDevice]) -> Void)?
    var onHotkeysSettingChanged: ((Bool) -> Void)?

    private let bridge = CoreDisplayBridge.shared
    private let ddc = DDCController.shared
    private let defaults = UserDefaults.standard

    private var customNames: [String: String] = [:]
    private var preferredInputs: [String: DDCInputSource] = [:]
    private var cachedMetadata: [String: CachedDisplayMetadata] = [:]
    private var yieldedDisplayIDs: [String: CGDirectDisplayID] = [:]
    private var knownCurrentInputs: [String: DDCInputSource] = [:]
    private var refreshDebounceWorkItem: DispatchWorkItem?
    private var bannerDismissTask: Task<Void, Never>?
    private var ddcProbeTask: Task<Void, Never>?
    private var callbackRegistered = false

    private enum Keys {
        static let customNames = "displayyield.customNames"
        static let preferredInputs = "displayyield.preferredInputs"
        static let cachedMetadata = "displayyield.cachedMetadata"
        static let quickTargetUUID = "displayyield.quickTargetUUID"
        static let restoreOnQuit = "displayyield.restoreOnQuit"
        static let globalHotkeysEnabled = "displayyield.globalHotkeysEnabled"
        static let autoSwitchDDCBeforeYield = "displayyield.autoSwitchDDCBeforeYield"
        static let defaultPCInput = "displayyield.defaultPCInput"
    }

    var activeDisplayCount: Int {
        displays.filter(\.isActive).count
    }

    var yieldedDisplayCount: Int {
        displays.filter { !$0.isActive }.count
    }

    var hasAnyYieldedDisplay: Bool {
        yieldedDisplayCount > 0
    }

    var hasDuplicateModelNames: Bool {
        let names = displays.map(\.productName)
        return Set(names).count < names.count
    }

    private init() {
        self.customNames = (defaults.dictionary(forKey: Keys.customNames) as? [String: String]) ?? [:]
        if let rawInputs = defaults.dictionary(forKey: Keys.preferredInputs) as? [String: Int] {
            for (uuid, raw) in rawInputs {
                if let input = DDCInputSource(rawValue: UInt8(raw)) {
                    self.preferredInputs[uuid] = input
                }
            }
        }
        if let data = defaults.data(forKey: Keys.cachedMetadata),
           let decoded = try? JSONDecoder().decode([String: CachedDisplayMetadata].self, from: data) {
            self.cachedMetadata = decoded
        }
        self.quickTargetUUID = defaults.string(forKey: Keys.quickTargetUUID)
        self.restoreOnQuit = defaults.object(forKey: Keys.restoreOnQuit) == nil
            ? true
            : defaults.bool(forKey: Keys.restoreOnQuit)
        self.globalHotkeysEnabled = defaults.object(forKey: Keys.globalHotkeysEnabled) == nil
            ? true
            : defaults.bool(forKey: Keys.globalHotkeysEnabled)
        self.autoSwitchDDCBeforeYield = defaults.bool(forKey: Keys.autoSwitchDDCBeforeYield)
        let savedInputRaw = defaults.integer(forKey: Keys.defaultPCInput)
        self.defaultPCInput = DDCInputSource(rawValue: UInt8(savedInputRaw)) ?? .displayPort1

        syncLaunchAtLoginState()
        registerReconfigurationCallback()
        refreshDisplays()
    }

    deinit {
        if callbackRegistered {
            let ptr = Unmanaged.passUnretained(self).toOpaque()
            CGDisplayRemoveReconfigurationCallback(displayReconfigurationCallback, ptr)
        }
    }

    func refreshDisplays(probeDDC: Bool = true) {
        var onlineIDs = [CGDirectDisplayID](repeating: 0, count: 16)
        var onlineCount: UInt32 = 0
        CGGetOnlineDisplayList(UInt32(onlineIDs.count), &onlineIDs, &onlineCount)

        let rawIDs = Array(onlineIDs.prefix(Int(onlineCount)))
        let allIOLocations = rawIDs.map { bridge.ioLocation(for: $0) }

        var seenUUIDs = Set<String>()
        var built: [DisplayDevice] = []
        var externalIdx = 0

        for (index, id) in rawIDs.enumerated() {
            let uuid = bridge.displayUUID(for: id)
            seenUUIDs.insert(uuid)

            let isActive = CGDisplayIsActive(id) != 0
            let isMain = CGDisplayIsMain(id) != 0
            let isBuiltIn = CGDisplayIsBuiltin(id) != 0
            let bounds = CGDisplayBounds(id)
            let mode = CGDisplayCopyDisplayMode(id)
            let pixelWidth = mode?.pixelWidth ?? Int(CGDisplayPixelsWide(id))
            let pixelHeight = mode?.pixelHeight ?? Int(CGDisplayPixelsHigh(id))
            let logicalWidth = mode?.width ?? Int(bounds.width)
            let logicalHeight = mode?.height ?? Int(bounds.height)
            let refreshRate = mode?.refreshRate ?? 0
            let ioLocation = allIOLocations[index]
            let productName = bridge.productName(for: id, fallbackIndex: index + 1)
            let transport = bridge.transportName(for: id)

            let cached = cachedMetadata[uuid]
            let finalProductName = (productName.hasPrefix("External Display") && cached != nil)
                ? cached!.productName
                : productName

            let finalLogicalW = isActive ? logicalWidth : (cached?.logicalWidth ?? logicalWidth)
            let finalLogicalH = isActive ? logicalHeight : (cached?.logicalHeight ?? logicalHeight)
            let finalPixelW = isActive ? pixelWidth : (cached?.pixelWidth ?? pixelWidth)
            let finalPixelH = isActive ? pixelHeight : (cached?.pixelHeight ?? pixelHeight)
            let finalHz = (isActive && refreshRate > 1) ? refreshRate : (cached?.refreshRate ?? refreshRate)
            let finalTransport = (transport == "External" && cached != nil) ? cached!.transportType : transport
            let finalIOLocation = ioLocation ?? cached?.ioLocation
            let effectiveBounds: CGRect = isActive
                ? bounds
                : CGRect(x: cached?.lastBoundsX ?? bounds.origin.x, y: 0, width: Double(finalLogicalW), height: Double(finalLogicalH))

            let hasDDC = !isBuiltIn && ddc.hasService(
                forIOLocation: finalIOLocation,
                allIOLocations: allIOLocations,
                externalDisplayIndex: externalIdx
            )
            if !isBuiltIn {
                externalIdx += 1
            }

            if isActive {
                yieldedDisplayIDs.removeValue(forKey: uuid)
            } else {
                yieldedDisplayIDs[uuid] = id
            }

            let device = DisplayDevice(
                displayID: id,
                uuid: uuid,
                productName: finalProductName,
                customName: customNames[uuid],
                vendorID: CGDisplayVendorNumber(id),
                modelID: CGDisplayModelNumber(id),
                serialNumber: CGDisplaySerialNumber(id),
                isActive: isActive,
                isMain: isMain,
                isBuiltIn: isBuiltIn,
                pixelWidth: finalPixelW,
                pixelHeight: finalPixelH,
                logicalWidth: finalLogicalW,
                logicalHeight: finalLogicalH,
                refreshRate: finalHz,
                bounds: effectiveBounds,
                positionLabel: cached?.positionLabel ?? "",
                transportType: finalTransport,
                ioLocation: finalIOLocation,
                hasDDCService: hasDDC,
                currentDDCInput: isActive ? knownCurrentInputs[uuid] : nil
            )
            built.append(device)
        }

        // Preserve explicitly yielded displays even if the monitor drops off the online list when switching to PC
        for (uuid, id) in yieldedDisplayIDs where !seenUUIDs.contains(uuid) {
            let cached = cachedMetadata[uuid]
            let device = DisplayDevice(
                displayID: id,
                uuid: uuid,
                productName: cached?.productName ?? "Yielded Display",
                customName: customNames[uuid],
                vendorID: 0,
                modelID: 0,
                serialNumber: 0,
                isActive: false,
                isMain: false,
                isBuiltIn: false,
                pixelWidth: cached?.pixelWidth ?? 0,
                pixelHeight: cached?.pixelHeight ?? 0,
                logicalWidth: cached?.logicalWidth ?? 0,
                logicalHeight: cached?.logicalHeight ?? 0,
                refreshRate: cached?.refreshRate ?? 0,
                bounds: CGRect(x: cached?.lastBoundsX ?? 10000, y: 0, width: Double(cached?.logicalWidth ?? 1920), height: Double(cached?.logicalHeight ?? 1080)),
                positionLabel: cached?.positionLabel ?? "Yielded",
                transportType: cached?.transportType ?? "External",
                ioLocation: cached?.ioLocation,
                hasDDCService: false,
                currentDDCInput: nil
            )
            built.append(device)
        }

        // Sort spatially left-to-right (preserving last known X for yielded displays so the desk layout never jumps)
        built.sort { lhs, rhs in
            if lhs.bounds.origin.x != rhs.bounds.origin.x {
                return lhs.bounds.origin.x < rhs.bounds.origin.x
            }
            if lhs.isActive != rhs.isActive { return lhs.isActive }
            return lhs.effectiveName < rhs.effectiveName
        }

        // Assign spatial labels based on full desk order
        let total = built.count
        for i in built.indices {
            let spatial: String
            if total == 1 {
                spatial = built[i].isMain ? "Primary" : "Display 1"
            } else if total == 2 {
                spatial = (i == 0) ? "Left" : "Right"
            } else if total == 3 {
                spatial = (i == 0) ? "Left" : (i == 1 ? "Center" : "Right")
            } else {
                spatial = "Display \(i + 1)"
            }
            built[i].positionLabel = (built[i].isMain && total > 1) ? "\(spatial) · Main" : spatial

            if built[i].isActive {
                cachedMetadata[built[i].uuid] = CachedDisplayMetadata(
                    productName: built[i].productName,
                    pixelWidth: built[i].pixelWidth,
                    pixelHeight: built[i].pixelHeight,
                    logicalWidth: built[i].logicalWidth,
                    logicalHeight: built[i].logicalHeight,
                    refreshRate: built[i].refreshRate,
                    positionLabel: built[i].positionLabel,
                    transportType: built[i].transportType,
                    ioLocation: built[i].ioLocation,
                    lastBoundsX: built[i].bounds.origin.x
                )
            }
        }
        saveCachedMetadata()

        if quickTargetUUID == nil || !built.contains(where: { $0.uuid == quickTargetUUID }) {
            quickTargetUUID = built.first(where: { !$0.isMain && !$0.isBuiltIn })?.uuid
                ?? built.first(where: { !$0.isMain })?.uuid
                ?? built.last?.uuid
        }

        self.displays = built
        onDisplaysChanged?(built)

        if probeDDC {
            probeActiveDDCInputs(for: built)
        }
    }

    func canYield(_ display: DisplayDevice) -> Bool {
        display.isActive && activeDisplayCount > 1 && busyUUID == nil
    }

    func yieldDisplay(_ display: DisplayDevice, switchInputFirst: DDCInputSource? = nil) {
        guard display.isActive, busyUUID == nil else { return }
        guard activeDisplayCount > 1 else {
            showBanner("Safety guard: cannot yield the last active display.", kind: .warning)
            return
        }

        let targetInput: DDCInputSource?
        if let explicit = switchInputFirst {
            targetInput = explicit
        } else if autoSwitchDDCBeforeYield && display.hasDDCService {
            targetInput = preferredInputs[display.uuid] ?? defaultPCInput
        } else {
            targetInput = nil
        }

        busyUUID = display.uuid
        let allLocs = displays.map(\.ioLocation)
        let extIdx = externalIndex(for: display)

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.busyUUID = nil }

            var ddcSwitched = false
            if let input = targetInput {
                do {
                    try await self.ddc.switchInput(
                        forIOLocation: display.ioLocation,
                        allIOLocations: allLocs,
                        externalDisplayIndex: extIdx,
                        to: input
                    )
                    ddcSwitched = true
                    try? await Task.sleep(nanoseconds: 120_000_000)
                } catch {
                    // Proceed with WindowServer signal cut even if DDC wasn't acknowledged
                }
            }

            do {
                self.yieldedDisplayIDs[display.uuid] = display.displayID
                try self.bridge.setDisplayEnabled(display.displayID, enabled: false, persistAcrossRestart: false)
                if let input = targetInput, ddcSwitched {
                    self.showBanner("Switched \(display.effectiveName) to \(input.shortLabel) & cut Mac signal.", kind: .success)
                } else {
                    self.showBanner("Yielded \(display.effectiveName) — Mac signal cut.", kind: .success)
                }
                self.scheduleRefresh(delay: 0.4)
            } catch {
                self.yieldedDisplayIDs.removeValue(forKey: display.uuid)
                self.showBanner(error.localizedDescription, kind: .error)
            }
        }
    }

    func reclaimDisplay(_ display: DisplayDevice) {
        guard !display.isActive, busyUUID == nil else { return }
        busyUUID = display.uuid

        // Resolve fresh online CGDirectDisplayID for this UUID in case ID changed after unplug/sleep
        let targetID = resolveCurrentDisplayID(for: display.uuid) ?? display.displayID

        do {
            try bridge.setDisplayEnabled(targetID, enabled: true, persistAcrossRestart: false)
            yieldedDisplayIDs.removeValue(forKey: display.uuid)
            showBanner("Reclaimed \(display.effectiveName) back to Mac.", kind: .success)
            scheduleRefresh(delay: 0.5)
        } catch {
            // Fallback: enable all currently inactive online displays
            let inactiveOnline = findInactiveOnlineDisplayIDs()
            if !inactiveOnline.isEmpty, (try? bridge.enableDisplays(inactiveOnline, persistAcrossRestart: false)) != nil {
                yieldedDisplayIDs.removeValue(forKey: display.uuid)
                showBanner("Reclaimed \(display.effectiveName) back to Mac.", kind: .success)
                scheduleRefresh(delay: 0.5)
            } else {
                showBanner(error.localizedDescription, kind: .error)
            }
        }
        busyUUID = nil
    }

    func toggleDisplay(_ display: DisplayDevice) {
        if display.isActive {
            yieldDisplay(display)
        } else {
            reclaimDisplay(display)
        }
    }

    func toggleQuickTarget() {
        let target = displays.first(where: { $0.uuid == quickTargetUUID })
            ?? displays.first(where: { !$0.isActive })
            ?? displays.first(where: { !$0.isMain })

        guard let target else {
            showBanner("No secondary display found to toggle.", kind: .warning)
            return
        }
        toggleDisplay(target)
    }

    func restoreAllDisplays() {
        let inactiveOnline = findInactiveOnlineDisplayIDs()
        let tracked = displays.filter { !$0.isActive }.map(\.displayID) + Array(yieldedDisplayIDs.values)
        let allIDs = Array(Set(inactiveOnline + tracked))

        guard !allIDs.isEmpty else {
            showBanner("All connected displays are already active.", kind: .info)
            return
        }

        do {
            try bridge.enableDisplays(allIDs, persistAcrossRestart: false)
            yieldedDisplayIDs.removeAll()
            showBanner("Restored all displays to macOS.", kind: .success)
            scheduleRefresh(delay: 0.5)
        } catch {
            showBanner(error.localizedDescription, kind: .error)
        }
    }

    func switchDDCInput(for display: DisplayDevice, to input: DDCInputSource) {
        guard busyUUID == nil else { return }
        busyUUID = display.uuid
        let allLocs = displays.map(\.ioLocation)
        let extIdx = externalIndex(for: display)

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.busyUUID = nil }
            do {
                try await self.ddc.switchInput(
                    forIOLocation: display.ioLocation,
                    allIOLocations: allLocs,
                    externalDisplayIndex: extIdx,
                    to: input
                )
                self.setPreferredInput(input, for: display.uuid)
                self.showBanner("Switched \(display.effectiveName) to \(input.label).", kind: .success)
            } catch {
                self.showBanner(error.localizedDescription, kind: .error)
            }
        }
    }

    func setCustomName(_ name: String, for uuid: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            customNames.removeValue(forKey: uuid)
        } else {
            customNames[uuid] = trimmed
        }
        defaults.set(customNames, forKey: Keys.customNames)
        refreshDisplays(probeDDC: false)
    }

    func preferredInput(for uuid: String) -> DDCInputSource {
        preferredInputs[uuid] ?? defaultPCInput
    }

    func setPreferredInput(_ input: DDCInputSource, for uuid: String) {
        preferredInputs[uuid] = input
        let encoded = preferredInputs.mapValues { Int($0.rawValue) }
        defaults.set(encoded, forKey: Keys.preferredInputs)
        objectWillChange.send()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            syncLaunchAtLoginState()
        } catch {
            showBanner("Launch at Login requires running from /Applications/DisplayYield.app.", kind: .warning)
            syncLaunchAtLoginState()
        }
    }

    func handleApplicationWillTerminate() {
        guard restoreOnQuit else { return }
        let inactiveOnline = findInactiveOnlineDisplayIDs()
        let tracked = displays.filter { !$0.isActive }.map(\.displayID) + Array(yieldedDisplayIDs.values)
        let allIDs = Array(Set(inactiveOnline + tracked))
        guard !allIDs.isEmpty else { return }
        try? bridge.enableDisplays(allIDs, persistAcrossRestart: false)
    }

    private func probeActiveDDCInputs(for snapshot: [DisplayDevice]) {
        ddcProbeTask?.cancel()
        let allLocs = snapshot.map(\.ioLocation)
        let externalSnapshots = snapshot.filter { !$0.isBuiltIn && $0.isActive && $0.hasDDCService }
        guard !externalSnapshots.isEmpty else { return }

        ddcProbeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for (idx, disp) in externalSnapshots.enumerated() {
                if Task.isCancelled { return }
                if let current = await self.ddc.readCurrentInput(
                    forIOLocation: disp.ioLocation,
                    allIOLocations: allLocs,
                    externalDisplayIndex: idx
                ) {
                    self.knownCurrentInputs[disp.uuid] = current
                    if let pos = self.displays.firstIndex(where: { $0.uuid == disp.uuid }) {
                        self.displays[pos].currentDDCInput = current
                    }
                }
            }
        }
    }

    private func resolveCurrentDisplayID(for targetUUID: String) -> CGDirectDisplayID? {
        var onlineIDs = [CGDirectDisplayID](repeating: 0, count: 16)
        var onlineCount: UInt32 = 0
        CGGetOnlineDisplayList(UInt32(onlineIDs.count), &onlineIDs, &onlineCount)
        for id in onlineIDs.prefix(Int(onlineCount)) {
            if bridge.displayUUID(for: id) == targetUUID {
                return id
            }
        }
        return nil
    }

    private func findInactiveOnlineDisplayIDs() -> [CGDirectDisplayID] {
        var onlineIDs = [CGDirectDisplayID](repeating: 0, count: 16)
        var onlineCount: UInt32 = 0
        CGGetOnlineDisplayList(UInt32(onlineIDs.count), &onlineIDs, &onlineCount)
        return onlineIDs.prefix(Int(onlineCount)).filter { CGDisplayIsActive($0) == 0 }
    }

    private func syncLaunchAtLoginState() {
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }

    private func externalIndex(for display: DisplayDevice) -> Int {
        let externals = displays.filter { !$0.isBuiltIn }
        return externals.firstIndex(where: { $0.uuid == display.uuid }) ?? 0
    }

    private func saveCachedMetadata() {
        if let data = try? JSONEncoder().encode(cachedMetadata) {
            defaults.set(data, forKey: Keys.cachedMetadata)
        }
    }

    private func showBanner(_ message: String, kind: StatusBannerKind) {
        bannerDismissTask?.cancel()
        statusBanner = StatusBanner(message: message, kind: kind)
        bannerDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_600_000_000)
            guard !Task.isCancelled else { return }
            self?.statusBanner = nil
        }
    }

    fileprivate func scheduleRefresh(delay: TimeInterval = 0.25) {
        refreshDebounceWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.refreshDisplays()
        }
        refreshDebounceWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func registerReconfigurationCallback() {
        guard !callbackRegistered else { return }
        let ptr = Unmanaged.passUnretained(self).toOpaque()
        let err = CGDisplayRegisterReconfigurationCallback(displayReconfigurationCallback, ptr)
        callbackRegistered = (err == .success)
    }
}

private func displayReconfigurationCallback(
    _ display: CGDirectDisplayID,
    _ flags: CGDisplayChangeSummaryFlags,
    _ userInfo: UnsafeMutableRawPointer?
) {
    guard let userInfo else { return }
    let manager = Unmanaged<DisplayManager>.fromOpaque(userInfo).takeUnretainedValue()
    Task { @MainActor in
        manager.scheduleRefresh(delay: 0.35)
    }
}
