import Darwin
import Foundation

/// Clean-room Wake-on-LAN (Magic Packet, AMD/IEEE 102-byte payload) helper
/// plus macOS primary active hardware MAC address lookup for LAN wake.
public enum WakeOnLAN {
    /// Normalizes `AA:BB:CC:DD:EE:FF`, `aa-bb-cc-dd-ee-ff`, or `aabbccddeeff` into uppercase colon-separated form.
    /// Rejects all-zero and broadcast addresses.
    public static func normalizeMACAddress(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let bytes: [UInt8]
        if trimmed.contains(":") || trimmed.contains("-") {
            let parts = trimmed.split(whereSeparator: { $0 == ":" || $0 == "-" })
            guard parts.count == 6 else { return nil }
            var parsed: [UInt8] = []
            parsed.reserveCapacity(6)
            for part in parts {
                guard part.count == 2, let b = UInt8(part, radix: 16) else { return nil }
                parsed.append(b)
            }
            bytes = parsed
        } else if trimmed.count == 12 {
            var parsed: [UInt8] = []
            parsed.reserveCapacity(6)
            var idx = trimmed.startIndex
            for _ in 0..<6 {
                let next = trimmed.index(idx, offsetBy: 2)
                guard let b = UInt8(trimmed[idx..<next], radix: 16) else { return nil }
                parsed.append(b)
                idx = next
            }
            bytes = parsed
        } else {
            return nil
        }

        if bytes.allSatisfy({ $0 == 0x00 }) || bytes.allSatisfy({ $0 == 0xFF }) {
            return nil
        }
        return bytes.map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    /// Builds a standard 102-byte Wake-on-LAN magic packet (`6 × 0xFF` followed by `16 × 6-byte MAC`).
    public static func buildMagicPacket(macAddress: String) -> Data? {
        guard let normalized = normalizeMACAddress(macAddress) else { return nil }
        let octets = normalized.split(separator: ":").compactMap { UInt8($0, radix: 16) }
        guard octets.count == 6 else { return nil }

        var packet = Data(capacity: 102)
        packet.append(contentsOf: repeatElement(UInt8(0xFF), count: 6))
        for _ in 0..<16 {
            packet.append(contentsOf: octets)
        }
        return packet
    }

    /// Derives a `/24` directed broadcast address from a LAN IPv4 address (e.g. `192.168.1.42` → `192.168.1.255`).
    public static func directedBroadcastIPv4(for lanIP: String) -> String? {
        let host = lanIP.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ":").first.map(String.init) ?? ""
        let parts = host.split(separator: ".").compactMap { UInt8($0) }
        guard parts.count == 4 else { return nil }
        return "\(parts[0]).\(parts[1]).\(parts[2]).255"
    }

    /// Sends a UDP Wake-on-LAN magic packet to the given broadcast IPv4 address and port (default UDP 9).
    @discardableResult
    public static func sendMagicPacket(
        macAddress: String,
        broadcastAddress: String = "255.255.255.255",
        port: UInt16 = 9
    ) -> Bool {
        guard let packet = buildMagicPacket(macAddress: macAddress) else { return false }
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        var broadcastFlag: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &broadcastFlag, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, broadcastAddress, &addr.sin_addr) == 1 else {
            return false
        }

        let sent = packet.withUnsafeBytes { raw -> ssize_t in
            guard let base = raw.baseAddress else { return -1 }
            return withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.sendto(fd, base, raw.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        return sent == packet.count
    }

    /// Discovers the primary active physical Ethernet/Wi-Fi MAC address on macOS (`en0` preferred).
    public static func primaryHardwareMACAddress() -> String? {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return nil }
        defer { freeifaddrs(ifaddrPtr) }

        var ipv4ActiveInterfaces: Set<String> = []
        var macByInterface: [String: String] = [:]

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let iface = current.pointee
            defer { cursor = iface.ifa_next }

            guard let namePtr = iface.ifa_name, let saPtr = iface.ifa_addr else { continue }
            let name = String(cString: namePtr)
            let flags = Int32(iface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0 && (flags & IFF_LOOPBACK) == 0
            guard isUp, name.hasPrefix("en") else { continue }

            let family = Int32(saPtr.pointee.sa_family)
            if family == AF_INET {
                ipv4ActiveInterfaces.insert(name)
            } else if family == AF_LINK {
                let sdl = saPtr.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { $0.pointee }
                let alen = Int(sdl.sdl_alen)
                guard alen == 6 else { continue }
                let nlen = Int(sdl.sdl_nlen)
                var sdlCopy = sdl
                let mac: String? = withUnsafePointer(to: &sdlCopy.sdl_data) { dataPtr in
                    dataPtr.withMemoryRebound(to: UInt8.self, capacity: nlen + alen) { raw in
                        let bytes = (0..<6).map { raw[nlen + $0] }
                        let formatted = bytes.map { String(format: "%02X", $0) }.joined(separator: ":")
                        return normalizeMACAddress(formatted)
                    }
                }
                if let mac {
                    macByInterface[name] = mac
                }
            }
        }

        if let en0 = macByInterface["en0"], ipv4ActiveInterfaces.contains("en0") {
            return en0
        }
        for name in ipv4ActiveInterfaces.sorted() {
            if let mac = macByInterface[name] {
                return mac
            }
        }
        if let en0 = macByInterface["en0"] {
            return en0
        }
        return macByInterface.sorted(by: { $0.key < $1.key }).first?.value
    }
}
