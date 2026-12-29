import Foundation

/// Generates ready-to-import loopback VPN profiles for App Store-signed VPN clients
/// that work with Free Apple IDs without requiring the paid `NetworkExtension` entitlement.
///
/// Supported zero-entitlement architectures:
/// 1. **SideStore (`WireGuard + EMProxy`)**: routes `10.7.0.1/32` via official WireGuard to LocSP's
///    embedded userspace `EMProxy` UDP loopback server on `127.0.0.1:51820`.
/// 2. **StikDebug (`Clash Mi Loopback`)**: uses Clash Mi's native Mihomo TUN `loopback-address: [10.7.0.1]`
///    directly inside Clash Mi's App Store-signed tunnel (no background UDP socket inside LocSP).
enum TunnelProfileExporter {
    static let defaultLoopbackPeerIP = "10.7.0.1"
    static let wireGuardClientIP = "10.7.0.10"

    /// Generates `LocSP_WireGuard.conf` (point-to-point `/32` matching `EMProxy.xcframework` keys).
    static func exportWireGuardConfig(in directory: URL) -> URL {
        let config = """
        [Interface]
        PrivateKey = AIIeeUDvk3NeAFJ9BWCQvPJize/9WZibMnGJ/0rt5k4=
        Address = 10.7.0.10/32

        [Peer]
        PublicKey = kHDoekeYhBvfW9a9UQ+UCmpbG423eejTjcjW+DT+JF0=
        AllowedIPs = 10.7.0.1/32
        Endpoint = 127.0.0.1:51820
        PersistentKeepalive = 25
        """
        let url = directory.appendingPathComponent("LocSP_WireGuard.conf")
        try? Data(config.utf8).write(to: url, options: .atomic)
        LocSPLogger.shared.log(.info, category: "TunnelProfile", "Esportato profilo WireGuard (/32): \(url.lastPathComponent)")
        return url
    }

    /// Generates `LocSP_ClashMi_loopback.yaml` (exact StikDebug / Mihomo TUN loopback profile).
    static func exportClashMiLoopbackConfig(in directory: URL, loopbackIP: String = defaultLoopbackPeerIP) -> URL {
        let cleanIP = loopbackIP.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? defaultLoopbackPeerIP
            : loopbackIP.trimmingCharacters(in: .whitespacesAndNewlines)

        let yaml = """
        mode: rule
        tun:
          enable: true
          loopback-address:
            - \(cleanIP)
        proxies:
          - name: Local Direct
            type: direct
        rules:
          - MATCH,DIRECT
          - MATCH,Local Direct
        """
        let url = directory.appendingPathComponent("LocSP_ClashMi_loopback.yaml")
        try? Data(yaml.utf8).write(to: url, options: .atomic)
        LocSPLogger.shared.log(.info, category: "TunnelProfile", "Esportato profilo Clash Mi loopback (\(cleanIP)): \(url.lastPathComponent)")
        return url
    }
}
