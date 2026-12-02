import Foundation
import IOKit

enum DDCError: LocalizedError {
    case unsupportedPlatform
    case serviceNotFound
    case writeFailed(IOReturn)

    var errorDescription: String? {
        switch self {
        case .unsupportedPlatform:
            return "DDC/CI via IOAVService is only supported on Apple Silicon Macs."
        case .serviceNotFound:
            return "Could not match a DDC/CI I2C service for this display."
        case .writeFailed(let code):
            return "Monitor did not acknowledge DDC/CI command (IOReturn \(code))."
        }
    }
}

/// Apple Silicon DDC/CI controller using IOKit's IOAVService I2C interface.
/// Allows switching monitor input sources (VCP 0x60) or sending power standby (VCP 0xD6).
final class DDCController: @unchecked Sendable {
    static let shared = DDCController()

    private typealias IOAVServiceRef = CFTypeRef
    private typealias CreateWithServiceFn = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias WriteI2CFn = @convention(c) (IOAVServiceRef, UInt32, UInt32, UnsafeMutablePointer<UInt8>, UInt32) -> IOReturn

    private let createWithServiceFn: CreateWithServiceFn?
    private let writeI2CFn: WriteI2CFn?

    private struct AVServiceCandidate {
        let service: io_service_t
        let interfaceName: String
        let registryPath: String
    }

    private init() {
        let iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
        if let createSym = iokit.flatMap({ dlsym($0, "IOAVServiceCreateWithService") }),
           let writeSym = iokit.flatMap({ dlsym($0, "IOAVServiceWriteI2C") }) {
            self.createWithServiceFn = unsafeBitCast(createSym, to: CreateWithServiceFn.self)
            self.writeI2CFn = unsafeBitCast(writeSym, to: WriteI2CFn.self)
        } else {
            self.createWithServiceFn = nil
            self.writeI2CFn = nil
        }
    }

    var isAvailable: Bool {
        createWithServiceFn != nil && writeI2CFn != nil
    }

    /// Checks whether we can resolve an external DCPAVServiceProxy for the given display IODisplayLocation.
    func hasService(forIOLocation ioLocation: String?, externalDisplayIndex: Int) -> Bool {
        guard isAvailable else { return false }
        let candidates = discoverExternalAVServices()
        defer { candidates.forEach { IOObjectRelease($0.service) } }
        return matchCandidate(in: candidates, ioLocation: ioLocation, externalDisplayIndex: externalDisplayIndex) != nil
    }

    /// Sends DDC/CI VCP 0x60 (Input Select) to switch the monitor to a target input (e.g. DisplayPort 1).
    func switchInput(
        forIOLocation ioLocation: String?,
        externalDisplayIndex: Int,
        to input: DDCInputSource
    ) throws {
        try writeVCP(
            forIOLocation: ioLocation,
            externalDisplayIndex: externalDisplayIndex,
            vcpCode: 0x60,
            value: UInt16(input.rawValue)
        )
    }

    /// Sends DDC/CI VCP 0xD6 (Power Mode) with value 0x04 (Standby) or 0x05 (Off).
    func sendPowerStandby(forIOLocation ioLocation: String?, externalDisplayIndex: Int) throws {
        try writeVCP(
            forIOLocation: ioLocation,
            externalDisplayIndex: externalDisplayIndex,
            vcpCode: 0xD6,
            value: 0x04
        )
    }

    private func writeVCP(
        forIOLocation ioLocation: String?,
        externalDisplayIndex: Int,
        vcpCode: UInt8,
        value: UInt16
    ) throws {
        guard let createFn = createWithServiceFn, let writeFn = writeI2CFn else {
            throw DDCError.unsupportedPlatform
        }

        let candidates = discoverExternalAVServices()
        defer { candidates.forEach { IOObjectRelease($0.service) } }

        guard let matched = matchCandidate(in: candidates, ioLocation: ioLocation, externalDisplayIndex: externalDisplayIndex),
              let avService = createFn(kCFAllocatorDefault, matched.service)?.takeRetainedValue() else {
            throw DDCError.serviceNotFound
        }

        // Standard DDC/CI Set VCP Feature packet over I2C chip address 0x37, data address 0x51
        let highByte = UInt8((value >> 8) & 0xFF)
        let lowByte = UInt8(value & 0xFF)
        var packet: [UInt8] = [
            0x84,       // Length (4 bytes following) | 0x80
            0x03,       // Set VCP Feature opcode
            vcpCode,
            highByte,
            lowByte,
            0x00        // Checksum placeholder
        ]

        // DDC/CI checksum: XOR of (0x6E ^ 0x51 ^ payload bytes)
        var checksum: UInt8 = 0x6E ^ 0x51
        for i in 0..<(packet.count - 1) {
            checksum ^= packet[i]
        }
        packet[packet.count - 1] = checksum

        // Monitors commonly require 2-3 writes spaced ~10ms apart for reliable I2C acknowledgement
        var lastResult: IOReturn = kIOReturnError
        for attempt in 0..<3 {
            var mutablePacket = packet
            let status = mutablePacket.withUnsafeMutableBufferPointer { buf -> IOReturn in
                guard let base = buf.baseAddress else { return kIOReturnBadArgument }
                return writeFn(avService, 0x37, 0x51, base, UInt32(buf.count))
            }
            lastResult = status
            if status == kIOReturnSuccess {
                // Send a confirmation write on first success for sluggish DDC controllers
                if attempt == 0 {
                    usleep(12_000)
                    continue
                }
                return
            }
            usleep(15_000)
        }

        throw DDCError.writeFailed(lastResult)
    }

    private func discoverExternalAVServices() -> [AVServiceCandidate] {
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("DCPAVServiceProxy"),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var results: [AVServiceCandidate] = []
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }

            let location = IORegistryEntryCreateCFProperty(
                service,
                "Location" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? String

            if location == "External" {
                var parent: io_registry_entry_t = 0
                var ifaceName = ""
                if IORegistryEntryGetParentEntry(service, kIOServicePlane, &parent) == KERN_SUCCESS {
                    if let name = IORegistryEntryCreateCFProperty(
                        parent,
                        "interface-name" as CFString,
                        kCFAllocatorDefault,
                        0
                    )?.takeRetainedValue() as? String {
                        ifaceName = name
                    }
                    IOObjectRelease(parent)
                }

                var pathBuf = [CChar](repeating: 0, count: 512)
                var regPath = ""
                if IORegistryEntryGetPath(service, kIOServicePlane, &pathBuf) == KERN_SUCCESS {
                    regPath = String(cString: pathBuf)
                }

                results.append(AVServiceCandidate(
                    service: service,
                    interfaceName: ifaceName,
                    registryPath: regPath
                ))
            } else {
                IOObjectRelease(service)
            }
        }
        return results
    }

    private func matchCandidate(
        in candidates: [AVServiceCandidate],
        ioLocation: String?,
        externalDisplayIndex: Int
    ) -> AVServiceCandidate? {
        guard !candidates.isEmpty else { return nil }

        // Extract Apple Silicon display controller token like "dispext0", "dispext1", or "disp0"
        if let loc = ioLocation {
            let tokens = loc.split(separator: "/").map(String.init)
            if let dispToken = tokens.first(where: { $0.hasPrefix("disp") }) {
                let prefix = String(dispToken.split(separator: "@").first ?? Substring(dispToken))

                // Exact prefix match (e.g., "dispext0" -> "dispext0:dcpav-service-epic:0")
                if let exact = candidates.first(where: {
                    $0.interfaceName.hasPrefix("\(prefix):") || $0.registryPath.contains("/\(prefix)")
                }) {
                    return exact
                }

                // On M4/M3/M2 Mac mini / Studio, HDMI port uses disp0 while its AV proxy is often dispextE
                if prefix == "disp0",
                   let hdmiProxy = candidates.first(where: { $0.interfaceName.hasPrefix("dispextE:") }) {
                    return hdmiProxy
                }
            }
        }

        if externalDisplayIndex >= 0 && externalDisplayIndex < candidates.count {
            return candidates[externalDisplayIndex]
        }
        return candidates.first
    }
}
