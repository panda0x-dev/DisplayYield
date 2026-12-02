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
    private var refreshDebounceWorkItem: DispatchWorkItem?
    private var bannerDismissTask: Task<Void, Never>?
    private var callbackRegistered = false

    private enum Keys {
        static let customNames = "displayyield.customNames"
        static let preferredInputs = "displayyield.preferredInputs"
        static let cachedMetadata = "displayyield.cachedMetadata"
        static let quickTargetUUID = "displayyield.quickTargetUUID"
        static let restoreOnQuit = "displayyield.restoreOnQuit"
        static let globalHotkeysEnabled = "displayyield.globalHotkeysEnabled"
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
        if defaults.object(forKey: Keys.restoreOnQuit) == nil {
            self.restoreOnQuit = true
        } else {
            self.restoreOnQuit = defaults.bool(forKey: Keys.restoreOnQuit)
        }
        if defaults.object(forKey: Keys.globalHotkeysEnabled) == nil {
            self.globalHotkeysEnabled = true
        } else {
            self.globalHotkeysEnabled = defaults.bool(forKey: Keys.globalHotkeysEnabled)
        }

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

    func refreshDisplays() {
        var onlineIDs = [CGDirectDisplayID](repeating: 0, count: 16)
        var onlineCount: UInt32 = 0
        CGGetOnlineDisplayList(UInt32(onlineIDs.count), &onlineIDs, &onlineCount)

        let rawIDs = Array(onlineIDs.prefix(Int(onlineCount)))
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
            let ioLocation = bridge.ioLocation(for: id)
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

            let hasDDC = !isBuiltIn && ddc.hasService(forIOLocation: finalIOLocation, externalDisplayIndex: externalIdx)
            if !isBuiltIn {
                externalIdx += 1
            }

            if isActive {
                yieldedDisplayIDs.removeValue(forKey: uuid)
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
                bounds: bounds,
                positionLabel: cached?.positionLabel ?? "",
                transportType: finalTransport,
                ioLocation: finalIOLocation,
                hasDDCService: hasDDC
            )
            built.append(device)
        }

        // Preserve displays we explicitly yielded even if the monitor temporarily drops off the online list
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
                bounds: .zero,
                positionLabel: cached?.positionLabel ?? "Yielded",
                transportType: cached?.transportType ?? "External",
                ioLocation: cached?.ioLocation,
                hasDDCService: false
            )
            built.append(device)
        }

        // Assign spatial labels (Left / Center / Right) among active displays based on X origin
        let activeSorted = built.filter(\.isActive).sorted { $0.bounds.origin.x < $1.bounds.origin.x }
        var positionByUUID: [String: String] = [:]
        if activeSorted.count == 2 {
            positionByUUID[activeSorted[0].uuid] = "Left"
            positionByUUID[activeSorted[1].uuid] = "Right"
        } else if activeSorted.count == 3 {
            positionByUUID[activeSorted[0].uuid] = "Left"
            positionByUUID[activeSorted[1].uuid] = "Center"
            positionByUUID[activeSorted[2].uuid] = "Right"
        } else if activeSorted.count > 3 {
            for (i, d) in activeSorted.enumerated() {
                positionByUUID[d.uuid] = "Display \(i + 1)"
            }
        } else if let single = activeSorted.first {
            positionByUUID[single.uuid] = single.isMain ? "Primary" : "Active"
        }

        for i in built.indices {
            if let spatial = positionByUUID[built[i].uuid] {
                built[i].positionLabel = built[i].isMain && activeSorted.count > 1 ? "\(spatial) · Main" : spatial
            } else if built[i].positionLabel.isEmpty {
                built[i].positionLabel = built[i].isActive ? "Active" : "Yielded"
            }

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
                    ioLocation: built[i].ioLocation
                )
            }
        }
        saveCachedMetadata()

        // Sort consistently: active left-to-right first, then yielded displays
        built.sort { lhs, rhs in
            if lhs.isActive != rhs.isActive { return lhs.isActive }
            if lhs.bounds.origin.x != rhs.bounds.origin.x {
                return lhs.bounds.origin.x < rhs.bounds.origin.x
            }
            return lhs.effectiveName < rhs.effectiveName
        }

        // Default quick target to a non-main external display if unset
        if quickTargetUUID == nil || !built.contains(where: { $0.uuid == quickTargetUUID }) {
            quickTargetUUID = built.first(where: { !$0.isMain && !$0.isBuiltIn })?.uuid
                ?? built.first(where: { !$0.isMain })?.uuid
                ?? built.last?.uuid
        }

        self.displays = built
        onDisplaysChanged?(built)
    }

    func canYield(_ display: DisplayDevice) -> Bool {
        display.isActive && activeDisplayCount > 1
    }

    func yieldDisplay(_ display: DisplayDevice, switchInputFirst: DDCInputSource? = nil) {
        guard display.isActive else { return }
        guard activeDisplayCount > 1 else {
            showBanner("Cannot yield the last active display.", kind: .warning)
            return
        }

        if let input = switchInputFirst {
            let extIdx = externalIndex(for: display)
            try? ddc.switchInput(forIOLocation: display.ioLocation, externalDisplayIndex: extIdx, to: input)
            usleep(120_000)
        }

        do {
            yieldedDisplayIDs[display.uuid] = display.displayID
            try bridge.setDisplayEnabled(display.displayID, enabled: false, persistAcrossRestart: false)
            if let input = switchInputFirst {
                showBanner("Switched \(display.effectiveName) to \(input.shortLabel) & cut Mac signal.", kind: .success)
            } else {
                showBanner("Yielded \(display.effectiveName) — signal cut.", kind: .success)
            }
            scheduleRefresh(delay: 0.35)
        } catch {
            yieldedDisplayIDs.removeValue(forKey: display.uuid)
            showBanner(error.localizedDescription, kind: .error)
        }
    }

    func reclaimDisplay(_ display: DisplayDevice) {
        guard !display.isActive else { return }
        do {
            try bridge.setDisplayEnabled(display.displayID, enabled: true, persistAcrossRestart: false)
            yieldedDisplayIDs.removeValue(forKey: display.uuid)
            showBanner("Reclaimed \(display.effectiveName) back to Mac.", kind: .success)
            scheduleRefresh(delay: 0.45)
        } catch {
            showBanner(error.localizedDescription, kind: .error)
        }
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
        let disabledIDs = displays.filter { !$0.isActive }.map(\.displayID)
        let extraIDs = yieldedDisplayIDs.values.filter { !disabledIDs.contains($0) }
        let allIDs = disabledIDs + extraIDs

        guard !allIDs.isEmpty else {
            showBanner("All connected displays are already active.", kind: .info)
            return
        }

        do {
            try bridge.enableDisplays(allIDs, persistAcrossRestart: false)
            yieldedDisplayIDs.removeAll()
            showBanner("Restored all displays to macOS.", kind: .success)
            scheduleRefresh(delay: 0.45)
        } catch {
            showBanner(error.localizedDescription, kind: .error)
        }
    }

    func switchDDCInput(for display: DisplayDevice, to input: DDCInputSource) {
        let extIdx = externalIndex(for: display)
        do {
            try ddc.switchInput(forIOLocation: display.ioLocation, externalDisplayIndex: extIdx, to: input)
            setPreferredInput(input, for: display.uuid)
            showBanner("Sent \(input.label) command to \(display.effectiveName).", kind: .success)
        } catch {
            showBanner(error.localizedDescription, kind: .error)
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
        refreshDisplays()
    }

    func preferredInput(for uuid: String) -> DDCInputSource {
        preferredInputs[uuid] ?? .displayPort1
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
            showBanner("Launch at Login requires running from the .app bundle.", kind: .warning)
            syncLaunchAtLoginState()
        }
    }

    func handleApplicationWillTerminate() {
        guard restoreOnQuit else { return }
        let disabledIDs = displays.filter { !$0.isActive }.map(\.displayID)
        let extraIDs = yieldedDisplayIDs.values.filter { !disabledIDs.contains($0) }
        let allIDs = disabledIDs + extraIDs
        guard !allIDs.isEmpty else { return }
        try? bridge.enableDisplays(allIDs, persistAcrossRestart: false)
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
            try? await Task.sleep(nanoseconds: 3_500_000_000)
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
        manager.scheduleRefresh(delay: 0.3)
    }
}
