import Foundation
import CoreGraphics
import ColorSync

enum CoreDisplayError: LocalizedError {
    case symbolUnavailable(String)
    case configurationBeginFailed(CGError)
    case configureDisplayFailed(CGError)
    case configurationCommitFailed(CGError)

    var errorDescription: String? {
        switch self {
        case .symbolUnavailable(let name):
            return "macOS system symbol unavailable: \(name)"
        case .configurationBeginFailed(let err):
            return "Failed to begin display configuration (CGError \(err.rawValue))."
        case .configureDisplayFailed(let err):
            return "Failed to change display enabled state (CGError \(err.rawValue))."
        case .configurationCommitFailed(let err):
            return "Failed to commit display configuration (CGError \(err.rawValue))."
        }
    }
}

/// Dynamic bridge to private CoreGraphics / SkyLight / CoreDisplay symbols used for
/// genuine hardware signal disconnection (`CGSConfigureDisplayEnabled`) and rich metadata lookup.
final class CoreDisplayBridge: @unchecked Sendable {
    static let shared = CoreDisplayBridge()

    private typealias ConfigureDisplayEnabledFn = @convention(c) (
        CGDisplayConfigRef?,
        CGDirectDisplayID,
        Bool
    ) -> CGError

    private typealias DisplayCreateInfoDictionaryFn = @convention(c) (
        CGDirectDisplayID
    ) -> Unmanaged<CFDictionary>?

    private let configureDisplayEnabledFn: ConfigureDisplayEnabledFn?
    private let displayInfoDictionaryFn: DisplayCreateInfoDictionaryFn?

    private init() {
        let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        let coreGraphics = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY)
        let coreDisplay = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY)

        if let sym = (skyLight.flatMap { dlsym($0, "CGSConfigureDisplayEnabled") })
            ?? (coreGraphics.flatMap { dlsym($0, "CGSConfigureDisplayEnabled") }) {
            self.configureDisplayEnabledFn = unsafeBitCast(sym, to: ConfigureDisplayEnabledFn.self)
        } else {
            self.configureDisplayEnabledFn = nil
        }

        if let sym = coreDisplay.flatMap({ dlsym($0, "CoreDisplay_DisplayCreateInfoDictionary") }) {
            self.displayInfoDictionaryFn = unsafeBitCast(sym, to: DisplayCreateInfoDictionaryFn.self)
        } else {
            self.displayInfoDictionaryFn = nil
        }
    }

    var isSignalControlAvailable: Bool {
        configureDisplayEnabledFn != nil
    }

    /// Cuts or restores the video signal to a specific display ID.
    /// Setting `enabled = false` disconnects the display at the WindowServer level so the monitor
    /// detects signal loss and automatically switches to another active input (e.g., Windows PC on DP).
    func setDisplayEnabled(
        _ displayID: CGDirectDisplayID,
        enabled: Bool,
        persistAcrossRestart: Bool = false
    ) throws {
        guard let configureFn = configureDisplayEnabledFn else {
            throw CoreDisplayError.symbolUnavailable("CGSConfigureDisplayEnabled")
        }

        var config: CGDisplayConfigRef?
        let beginStatus = CGBeginDisplayConfiguration(&config)
        guard beginStatus == .success, let validConfig = config else {
            throw CoreDisplayError.configurationBeginFailed(beginStatus)
        }

        let setStatus = configureFn(validConfig, displayID, enabled)
        guard setStatus == .success else {
            CGCancelDisplayConfiguration(validConfig)
            throw CoreDisplayError.configureDisplayFailed(setStatus)
        }

        let option: CGConfigureOption = persistAcrossRestart ? .permanently : .forSession
        let completeStatus = CGCompleteDisplayConfiguration(validConfig, option)
        guard completeStatus == .success else {
            throw CoreDisplayError.configurationCommitFailed(completeStatus)
        }
    }

    /// Re-enables multiple displays in a single atomic WindowServer transaction.
    func enableDisplays(_ displayIDs: [CGDirectDisplayID], persistAcrossRestart: Bool = false) throws {
        guard !displayIDs.isEmpty else { return }
        guard let configureFn = configureDisplayEnabledFn else {
            throw CoreDisplayError.symbolUnavailable("CGSConfigureDisplayEnabled")
        }

        var config: CGDisplayConfigRef?
        let beginStatus = CGBeginDisplayConfiguration(&config)
        guard beginStatus == .success, let validConfig = config else {
            throw CoreDisplayError.configurationBeginFailed(beginStatus)
        }

        for id in displayIDs {
            let status = configureFn(validConfig, id, true)
            if status != .success {
                CGCancelDisplayConfiguration(validConfig)
                throw CoreDisplayError.configureDisplayFailed(status)
            }
        }

        let option: CGConfigureOption = persistAcrossRestart ? .permanently : .forSession
        let completeStatus = CGCompleteDisplayConfiguration(validConfig, option)
        guard completeStatus == .success else {
            throw CoreDisplayError.configurationCommitFailed(completeStatus)
        }
    }

    func infoDictionary(for displayID: CGDirectDisplayID) -> [String: Any]? {
        guard let fn = displayInfoDictionaryFn else { return nil }
        return fn(displayID)?.takeRetainedValue() as? [String: Any]
    }

    func displayUUID(for displayID: CGDirectDisplayID) -> String {
        if let cfUUID = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue(),
           let str = CFUUIDCreateString(kCFAllocatorDefault, cfUUID) as String? {
            return str
        }
        if let info = infoDictionary(for: displayID),
           let uuid = info["kCGDisplayUUID"] as? String {
            return uuid
        }
        let vendor = CGDisplayVendorNumber(displayID)
        let model = CGDisplayModelNumber(displayID)
        let serial = CGDisplaySerialNumber(displayID)
        return "fallback-\(vendor)-\(model)-\(serial)-\(displayID)"
    }

    func productName(for displayID: CGDirectDisplayID, fallbackIndex: Int) -> String {
        if CGDisplayIsBuiltin(displayID) != 0 {
            return "Built-in Display"
        }
        if let info = infoDictionary(for: displayID),
           let names = info["DisplayProductName"] as? [String: String] {
            if let en = names["en_US"], !en.isEmpty { return en }
            if let first = names.values.first(where: { !$0.isEmpty }) { return first }
        }
        return "External Display \(fallbackIndex)"
    }

    func transportName(for displayID: CGDirectDisplayID) -> String {
        if CGDisplayIsBuiltin(displayID) != 0 {
            return "Internal"
        }
        guard let info = infoDictionary(for: displayID) else {
            return "External"
        }
        if let transport = info["kDisplayTransportType"] as? Int {
            switch transport {
            case 1: return "DisplayPort"
            case 2: return "DVI"
            case 3: return "HDMI"
            case 4: return "VGA"
            default: break
            }
        }
        if let isHDMI = info["IODisplayIsHDMISink"] as? Int, isHDMI == 1 {
            return "HDMI"
        }
        return "External"
    }

    func ioLocation(for displayID: CGDirectDisplayID) -> String? {
        infoDictionary(for: displayID)?["IODisplayLocation"] as? String
    }
}
