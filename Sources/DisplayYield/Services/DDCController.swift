import Foundation
import IOKit

enum DDCError: LocalizedError {
    case unsupportedPlatform
    case serviceNotFound
    case writeFailed(IOReturn)
    case readFailed(IOReturn)

    var errorDescription: String? {
        switch self {
        case .unsupportedPlatform:
            return "DDC/CI via IOAVService requires Apple Silicon."
        case .serviceNotFound:
            return "No matching DDC/CI I2C service found for this display."
        case .writeFailed(let code):
            return "Monitor did not acknowledge DDC/CI write (code \(code))."
        case .readFailed(let code):
            return "Monitor did not reply to DDC/CI read (code \(code))."
        }
    }
}

/// Apple Silicon DDC/CI controller using IOKit's IOAVService I2C interface.
/// Supports both reading the active monitor input (VCP 0x60) and switching inputs / standby.
final class DDCController: @unchecked Sendable {
    static let shared = DDCController()

    private typealias IOAVServiceRef = CFTypeRef
    private typealias CreateWithServiceFn = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias WriteI2CFn = @convention(c) (IOAVServiceRef, UInt32, UInt32, UnsafeMutablePointer<UInt8>, UInt32) -> IOReturn
    private typealias ReadI2CFn = @convention(c) (IOAVServiceRef, UInt32, UInt32, UnsafeMutablePointer<UInt8>, UInt32) -> IOReturn

    private let createWithServiceFn: CreateWithServiceFn?
    private let writeI2CFn: WriteI2CFn?
    private let readI2CFn: ReadI2CFn?
    private let ioQueue = DispatchQueue(label: "dev.panda0x.DisplayYield.ddc", qos: .userInitiated)

    private struct AVServiceCandidate {
        let service: io_service_t
        let interfaceName: String
        let registryPath: String
    }

    private init() {
        let iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
        if let createSym = iokit.flatMap({ dlsym($0, "IOAVServiceCreateWithService") }),
           let writeSym = iokit.flatMap({ dlsym($0, "IOAVServiceWriteI2C") }),
           let readSym = iokit.flatMap({ dlsym($0, "IOAVServiceReadI2C") }) {
            self.createWithServiceFn = unsafeBitCast(createSym, to: CreateWithServiceFn.self)
            self.writeI2CFn = unsafeBitCast(writeSym, to: WriteI2CFn.self)
            self.readI2CFn = unsafeBitCast(readSym, to: ReadI2CFn.self)
        } else {
            self.createWithServiceFn = nil
            self.writeI2CFn = nil
            self.readI2CFn = nil
        }
    }

    var isAvailable: Bool {
        createWithServiceFn != nil && writeI2CFn != nil && readI2CFn != nil
    }

    func hasService(
        forIOLocation ioLocation: String?,
        allIOLocations: [String?],
        externalDisplayIndex: Int
    ) -> Bool {
        guard isAvailable else { return false }
        let candidates = discoverExternalAVServices()
        defer { candidates.forEach { IOObjectRelease($0.service) } }
        return matchCandidate(
            in: candidates,
            ioLocation: ioLocation,
            allIOLocations: allIOLocations,
            externalDisplayIndex: externalDisplayIndex
        ) != nil
    }

    /// Reads the monitor's current active input source (VCP 0x60) off the main thread.
    func readCurrentInput(
        forIOLocation ioLocation: String?,
        allIOLocations: [String?],
        externalDisplayIndex: Int
    ) async -> DDCInputSource? {
        guard isAvailable else { return nil }
        return await withCheckedContinuation { continuation in
            ioQueue.async { [self] in
                let result = self.readCurrentInputSync(
                    forIOLocation: ioLocation,
                    allIOLocations: allIOLocations,
                    externalDisplayIndex: externalDisplayIndex
                )
                continuation.resume(returning: result)
            }
        }
    }

    /// Switches the monitor input (VCP 0x60) off the main thread.
    func switchInput(
        forIOLocation ioLocation: String?,
        allIOLocations: [String?],
        externalDisplayIndex: Int,
        to input: DDCInputSource
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            ioQueue.async { [self] in
                do {
                    try self.writeVCPSync(
                        forIOLocation: ioLocation,
                        allIOLocations: allIOLocations,
                        externalDisplayIndex: externalDisplayIndex,
                        vcpCode: 0x60,
                        value: UInt16(input.rawValue)
                    )
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func readCurrentInputSync(
        forIOLocation ioLocation: String?,
        allIOLocations: [String?],
        externalDisplayIndex: Int
    ) -> DDCInputSource? {
        guard let createFn = createWithServiceFn,
              let writeFn = writeI2CFn,
              let readFn = readI2CFn else {
            return nil
        }

        let candidates = discoverExternalAVServices()
        defer { candidates.forEach { IOObjectRelease($0.service) } }

        guard let matched = matchCandidate(
            in: candidates,
            ioLocation: ioLocation,
            allIOLocations: allIOLocations,
            externalDisplayIndex: externalDisplayIndex
        ), let avService = createFn(kCFAllocatorDefault, matched.service)?.takeRetainedValue() else {
            return nil
        }

        // DDC/CI Get VCP Feature (0x01) for Input Select (0x60)
        var request: [UInt8] = [0x82, 0x01, 0x60, 0x00]
        request[3] = 0x6E ^ 0x51 ^ request[0] ^ request[1] ^ request[2]

        let writeStatus = request.withUnsafeMutableBufferPointer { buf -> IOReturn in
            guard let base = buf.baseAddress else { return kIOReturnBadArgument }
            return writeFn(avService, 0x37, 0x51, base, UInt32(buf.count))
        }
        guard writeStatus == kIOReturnSuccess else { return nil }

        usleep(45_000)

        var reply = [UInt8](repeating: 0, count: 12)
        let readStatus = reply.withUnsafeMutableBufferPointer { buf -> IOReturn in
            guard let base = buf.baseAddress else { return kIOReturnBadArgument }
            return readFn(avService, 0x37, 0x51, base, UInt32(buf.count))
        }
        guard readStatus == kIOReturnSuccess else { return nil }

        // Standard VCP Reply: [0x6E, 0x88, 0x02, resultCode(0=ok), vcpCode(0x60), type, mh, ml, sh, sl, chk]
        guard reply[2] == 0x02, reply[3] == 0x00, reply[4] == 0x60 else {
            return nil
        }
        return DDCInputSource.fromRawVCP(reply[9])
    }

    private func writeVCPSync(
        forIOLocation ioLocation: String?,
        allIOLocations: [String?],
        externalDisplayIndex: Int,
        vcpCode: UInt8,
        value: UInt16
    ) throws {
        guard let createFn = createWithServiceFn, let writeFn = writeI2CFn else {
            throw DDCError.unsupportedPlatform
        }

        let candidates = discoverExternalAVServices()
        defer { candidates.forEach { IOObjectRelease($0.service) } }

        guard let matched = matchCandidate(
            in: candidates,
            ioLocation: ioLocation,
            allIOLocations: allIOLocations,
            externalDisplayIndex: externalDisplayIndex
        ), let avService = createFn(kCFAllocatorDefault, matched.service)?.takeRetainedValue() else {
            throw DDCError.serviceNotFound
        }

        let highByte = UInt8((value >> 8) & 0xFF)
        let lowByte = UInt8(value & 0xFF)
        var packet: [UInt8] = [0x84, 0x03, vcpCode, highByte, lowByte, 0x00]

        var checksum: UInt8 = 0x6E ^ 0x51
        for i in 0..<(packet.count - 1) {
            checksum ^= packet[i]
        }
        packet[packet.count - 1] = checksum

        var lastResult: IOReturn = kIOReturnError
        for attempt in 0..<3 {
            var mutablePacket = packet
            let status = mutablePacket.withUnsafeMutableBufferPointer { buf -> IOReturn in
                guard let base = buf.baseAddress else { return kIOReturnBadArgument }
                return writeFn(avService, 0x37, 0x51, base, UInt32(buf.count))
            }
            lastResult = status
            if status == kIOReturnSuccess {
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

    private func extractDispPrefix(from ioLocation: String?) -> String? {
        guard let loc = ioLocation else { return nil }
        let tokens = loc.split(separator: "/").map(String.init)
        guard let dispToken = tokens.first(where: { $0.hasPrefix("disp") }) else { return nil }
        return String(dispToken.split(separator: "@").first ?? Substring(dispToken))
    }

    private func matchCandidate(
        in candidates: [AVServiceCandidate],
        ioLocation: String?,
        allIOLocations: [String?],
        externalDisplayIndex: Int
    ) -> AVServiceCandidate? {
        guard !candidates.isEmpty else { return nil }

        if let prefix = extractDispPrefix(from: ioLocation) {
            // 1. Direct exact prefix match (e.g. "dispext0" -> "dispext0:dcpav-service-epic:0")
            if let exact = candidates.first(where: {
                $0.interfaceName.hasPrefix("\(prefix):") || $0.registryPath.contains("/\(prefix)")
            }) {
                return exact
            }

            // 2. For Apple Silicon HDMI ports mapped to disp0 while proxy uses dispextE or another unclaimed dispext*
            let claimedPrefixes = Set(allIOLocations.compactMap { extractDispPrefix(from: $0) })
            if let unclaimed = candidates.first(where: { candidate in
                let candidatePrefix = String(candidate.interfaceName.split(separator: ":").first ?? "")
                return !candidatePrefix.isEmpty && !claimedPrefixes.contains(candidatePrefix)
            }) {
                return unclaimed
            }
        }

        if externalDisplayIndex >= 0 && externalDisplayIndex < candidates.count {
            return candidates[externalDisplayIndex]
        }
        return candidates.first
    }
}
