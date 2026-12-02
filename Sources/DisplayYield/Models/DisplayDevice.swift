import Foundation
import CoreGraphics

enum DDCInputSource: UInt8, CaseIterable, Identifiable, Codable {
    case displayPort1 = 0x0F
    case displayPort2 = 0x10
    case hdmi1 = 0x11
    case hdmi2 = 0x12
    case usbC = 0x1B

    var id: UInt8 { rawValue }

    var label: String {
        switch self {
        case .displayPort1: return "DisplayPort 1"
        case .displayPort2: return "DisplayPort 2"
        case .hdmi1: return "HDMI 1"
        case .hdmi2: return "HDMI 2"
        case .usbC: return "USB-C"
        }
    }

    var shortLabel: String {
        switch self {
        case .displayPort1: return "DP 1"
        case .displayPort2: return "DP 2"
        case .hdmi1: return "HDMI 1"
        case .hdmi2: return "HDMI 2"
        case .usbC: return "USB-C"
        }
    }

    static func fromRawVCP(_ value: UInt8) -> DDCInputSource? {
        DDCInputSource(rawValue: value)
    }
}

struct DisplayDevice: Identifiable, Equatable {
    let displayID: CGDirectDisplayID
    let uuid: String
    let productName: String
    var customName: String?
    let vendorID: UInt32
    let modelID: UInt32
    let serialNumber: UInt32
    let isActive: Bool
    let isMain: Bool
    let isBuiltIn: Bool
    let pixelWidth: Int
    let pixelHeight: Int
    let logicalWidth: Int
    let logicalHeight: Int
    let refreshRate: Double
    let bounds: CGRect
    var positionLabel: String
    let transportType: String
    let ioLocation: String?
    let hasDDCService: Bool
    var currentDDCInput: DDCInputSource?

    var id: String { uuid }

    var effectiveName: String {
        if let custom = customName?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        return productName
    }

    var shortPosition: String {
        if positionLabel.hasPrefix("Left") { return "Left" }
        if positionLabel.hasPrefix("Right") { return "Right" }
        if positionLabel.hasPrefix("Center") { return "Center" }
        return positionLabel
    }

    var connectionBadge: String {
        if let currentDDCInput {
            return currentDDCInput.shortLabel
        }
        return transportType
    }

    var resolutionSummary: String {
        let w = logicalWidth > 0 ? logicalWidth : pixelWidth
        let h = logicalHeight > 0 ? logicalHeight : pixelHeight
        guard w > 0, h > 0 else { return "Signal disconnected" }
        if refreshRate > 1 {
            return "\(w)×\(h) · \(Int(refreshRate.rounded())) Hz"
        }
        return "\(w)×\(h)"
    }

    var shortSerial: String? {
        guard serialNumber != 0 else { return nil }
        let s = String(serialNumber)
        return s.count > 4 ? "#\(s.suffix(4))" : "#\(s)"
    }
}

struct CachedDisplayMetadata: Codable {
    let productName: String
    let pixelWidth: Int
    let pixelHeight: Int
    let logicalWidth: Int
    let logicalHeight: Int
    let refreshRate: Double
    let positionLabel: String
    let transportType: String
    let ioLocation: String?
    let lastBoundsX: Double?
}
