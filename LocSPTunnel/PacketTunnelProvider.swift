import Foundation
import NetworkExtension

/// On-device loopback Packet Tunnel Provider embedded directly inside LocSP.
/// Uses the exact same IPv4 source/destination swap mechanism as LocalDevVPN / StosVPN
/// so LocSP can communicate with iOS developer services (`remotepairingd` / `lockdownd`)
/// without requiring any external LocalDevVPN app or remote VPN server.
final class PacketTunnelProvider: NEPacketTunnelProvider {
    private var tunnelDeviceIp: String = "10.7.0.0"
    private var tunnelFakeIp: String = "10.7.0.1"
    private var tunnelSubnetMask: String = "255.255.255.0"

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

        deviceIpValue = Self.ipToUInt32(tunnelDeviceIp)
        fakeIpValue = Self.ipToUInt32(tunnelFakeIp)

        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: tunnelDeviceIp)
        let ipv4 = NEIPv4Settings(addresses: [tunnelDeviceIp], subnetMasks: [tunnelSubnetMask])

        // Route both the local tunnel subnet and the explicit /32 fake peer IP into utun
        // while excluding the default route so normal Wi-Fi / 4G / 5G internet traffic is untouched.
        ipv4.includedRoutes = [
            NEIPv4Route(destinationAddress: tunnelDeviceIp, subnetMask: tunnelSubnetMask),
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

    private func readAndReflectPackets() {
        packetFlow.readPackets { [weak self] packets, protocols in
            guard let self, self.isRunning else { return }

            let deviceIp = self.deviceIpValue
            let fakeIp = self.fakeIpValue
            var modified = packets

            // Swapping src (bytes 12..15) and dst (bytes 16..19) between deviceIp and fakeIp
            // preserves both IPv4 header checksum and TCP/UDP pseudo-header checksum invariants.
            for i in modified.indices where protocols[i].int32Value == AF_INET && modified[i].count >= 20 {
                modified[i].withUnsafeMutableBytes { bytes in
                    guard let ptr = bytes.baseAddress?.assumingMemoryBound(to: UInt32.self) else { return }
                    let src = UInt32(bigEndian: ptr[3])
                    let dst = UInt32(bigEndian: ptr[4])
                    if src == deviceIp {
                        ptr[3] = fakeIp.bigEndian
                    }
                    if dst == fakeIp {
                        ptr[4] = deviceIp.bigEndian
                    }
                }
            }

            self.packetFlow.writePackets(modified, withProtocols: protocols)
            self.readAndReflectPackets()
        }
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
