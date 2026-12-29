import Foundation
import NetworkExtension

/// On-device loopback Packet Tunnel Provider embedded directly inside LocSP.
/// Uses the exact same IPv4 source/destination swap mechanism as LocalDevVPN / StosVPN
/// so LocSP can communicate with iOS developer services (`remotepairingd` / `lockdownd`)
/// without requiring any external LocalDevVPN app or remote VPN server.
final class PacketTunnelProvider: NEPacketTunnelProvider {
    private var tunnelDeviceIp: String = "10.7.0.2"
    private var tunnelFakeIp: String = "10.7.0.1"
    private var tunnelSubnetMask: String = "255.255.255.255"

    private var deviceIpValue: UInt32 = 0
    private var fakeIpValue: UInt32 = 0
    private var isRunning = false

    override func startTunnel(
        options: [String: NSObject]?,
        completionHandler: @escaping (Error?) -> Void
    ) {
        if let deviceIp = options?["TunnelDeviceIP"] as? String, !deviceIp.isEmpty {
            tunnelDeviceIp = deviceIp
        }
        if let fakeIp = options?["TunnelFakeIP"] as? String, !fakeIp.isEmpty {
            tunnelFakeIp = fakeIp
        }
        if let mask = options?["TunnelSubnetMask"] as? String, !mask.isEmpty {
            tunnelSubnetMask = mask
        }

        if tunnelDeviceIp == "10.7.0.0" {
            tunnelDeviceIp = "10.7.0.2"
        }
        if tunnelDeviceIp == tunnelFakeIp {
            tunnelDeviceIp = (tunnelFakeIp == "10.7.0.2") ? "10.7.0.1" : "10.7.0.2"
        }
        tunnelSubnetMask = "255.255.255.255"
        deviceIpValue = Self.ipToUInt32(tunnelDeviceIp)
        fakeIpValue = Self.ipToUInt32(tunnelFakeIp)
        guard deviceIpValue != 0, fakeIpValue != 0, deviceIpValue != fakeIpValue else {
            let err = NSError(
                domain: "com.kred.locsp.LocSPTunnel",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Invalid tunnel IPv4 addresses (device=\(tunnelDeviceIp), peer=\(tunnelFakeIp))"]
            )
            completionHandler(err)
            return
        }

        // Point-to-point /32. A /24 (or the network address 10.7.0.0) makes 10.7.0.1
        // on-link on utun, so the kernel RSTs the SYN before this provider can reflect it.
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: tunnelFakeIp)
        let ipv4 = NEIPv4Settings(addresses: [tunnelDeviceIp], subnetMasks: ["255.255.255.255"])
        ipv4.includedRoutes = [
            NEIPv4Route(destinationAddress: tunnelFakeIp, subnetMask: "255.255.255.255")
        ]
        ipv4.excludedRoutes = [.default()]
        settings.ipv4Settings = ipv4
        settings.mtu = NSNumber(value: 1500)

        setTunnelNetworkSettings(settings) { [weak self] error in
            if let error {
                completionHandler(error)
                return
            }
            guard let self else {
                completionHandler(nil)
                return
            }
            self.isRunning = true
            self.readAndReflectPackets()
            completionHandler(nil)
        }
    }

    override func stopTunnel(
        with reason: NEProviderStopReason,
        completionHandler: @escaping () -> Void
    ) {
        isRunning = false
        completionHandler()
    }

    override func sleep(completionHandler: @escaping () -> Void) {
        // Keep tunnel network settings alive across device sleep / Airplane Mode transitions
        completionHandler()
    }

    override func wake() {
        // No-op: packetFlow read loop remains armed on wake
    }

    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        let reply = "OK:\(tunnelDeviceIp)->\(tunnelFakeIp)"
        completionHandler?(Data(reply.utf8))
    }

    private func readAndReflectPackets() {
        packetFlow.readPackets { [weak self] packets, protocols in
            guard let self, self.isRunning else { return }
            guard !packets.isEmpty else {
                self.readAndReflectPackets()
                return
            }

            let deviceIp = self.deviceIpValue
            let fakeIp = self.fakeIpValue
            var modified = packets

            // Swap src (bytes 12..15) and dst (bytes 16..19). Byte access stays valid when
            // the packet buffer is not 4-byte aligned. Swapping both addresses keeps the
            // IPv4 header checksum and the TCP/UDP pseudo-header checksum unchanged.
            for i in modified.indices where protocols[i].int32Value == AF_INET && modified[i].count >= 20 {
                modified[i].withUnsafeMutableBytes { bytes in
                    guard let base = bytes.baseAddress else { return }
                    let b = base.assumingMemoryBound(to: UInt8.self)
                    guard b[0] >> 4 == 4 else { return }
                    let src = Self.readIPv4(b, 12)
                    let dst = Self.readIPv4(b, 16)
                    if src == deviceIp {
                        Self.writeIPv4(b, 12, fakeIp)
                    }
                    if dst == fakeIp {
                        Self.writeIPv4(b, 16, deviceIp)
                    }
                }
            }

            self.packetFlow.writePackets(modified, withProtocols: protocols)
            self.readAndReflectPackets()
        }
    }

    private static func readIPv4(_ b: UnsafeMutablePointer<UInt8>, _ offset: Int) -> UInt32 {
        (UInt32(b[offset]) << 24) | (UInt32(b[offset + 1]) << 16) | (UInt32(b[offset + 2]) << 8) | UInt32(b[offset + 3])
    }

    private static func writeIPv4(_ b: UnsafeMutablePointer<UInt8>, _ offset: Int, _ value: UInt32) {
        b[offset] = UInt8((value >> 24) & 0xff)
        b[offset + 1] = UInt8((value >> 16) & 0xff)
        b[offset + 2] = UInt8((value >> 8) & 0xff)
        b[offset + 3] = UInt8(value & 0xff)
    }

    private static func ipToUInt32(_ ipString: String) -> UInt32 {
        let components = ipString.split(separator: ".")
        guard components.count == 4,
              let b1 = UInt32(components[0]), b1 <= 255,
              let b2 = UInt32(components[1]), b2 <= 255,
              let b3 = UInt32(components[2]), b3 <= 255,
              let b4 = UInt32(components[3]), b4 <= 255 else {
            return 0
        }
        return (b1 << 24) | (b2 << 16) | (b3 << 8) | b4
    }
}
