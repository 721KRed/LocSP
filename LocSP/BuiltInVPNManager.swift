import Foundation
import NetworkExtension
import SwiftUI

enum BuiltInVPNStatus: Equatable {
    case unavailable(String)
    case disconnected
    case connecting
    case connected
    case disconnecting
    case error(String)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    var isBusy: Bool {
        switch self {
        case .connecting, .disconnecting: return true
        default: return false
        }
    }

    var displayTitle: String {
        switch self {
        case .unavailable: return "Estensione VPN non disponibile"
        case .disconnected: return "Disconnesso"
        case .connecting: return "Connessione tunnel..."
        case .connected: return "Tunnel LocSP Attivo"
        case .disconnecting: return "Disconnessione..."
        case .error: return "Errore Tunnel Integrato"
        }
    }

    var accentColor: Color {
        switch self {
        case .connected: return .green
        case .connecting, .disconnecting: return .orange
        case .disconnected: return .secondary
        case .unavailable, .error: return .red
        }
    }
}

struct BuiltInVPNSigningAudit: Equatable {
    let appBundleId: String
    let extensionBundleId: String
    let extensionEmbedded: Bool
    let bundleIdPrefixValid: Bool
    let versionsMatch: Bool
    let appTeamId: String?
    let extensionTeamId: String?
    let appProfileNetworkExtensionValues: [String]
    let extensionProfileNetworkExtensionValues: [String]
    let hasAppProfileFile: Bool
    let hasExtensionProfileFile: Bool
    let summary: String

    var isAuthorizedForPacketTunnel: Bool {
        extensionEmbedded
            && bundleIdPrefixValid
            && appProfileNetworkExtensionValues.contains("packet-tunnel-provider")
            && extensionProfileNetworkExtensionValues.contains("packet-tunnel-provider")
    }
}

/// Manages LocSP's embedded `LocSPTunnel` NEPacketTunnelProvider (exact same mechanism as LocalDevVPN).
/// Automatically resolves the runtime `.appex` bundle identifier even after sideloading re-signing
/// (e.g. when SideStore/Feather appends a Team ID suffix to bundle identifiers) and audits both
/// provisioning profiles for the `com.apple.developer.networking.networkextension` (`packet-tunnel-provider`) entitlement.
@MainActor
final class BuiltInVPNManager: ObservableObject {
    @Published var status: BuiltInVPNStatus = .disconnected
    @Published var isTunnelExtensionEmbedded: Bool = false
    @Published var resolvedExtensionBundleId: String = ""
    @Published var signingAudit: BuiltInVPNSigningAudit
    @Published var lastError: String?

    @Published var tunnelDeviceIP: String
    @Published var tunnelFakeIP: String
    @Published var tunnelSubnetMask: String

    var onStatusChanged: ((BuiltInVPNStatus) -> Void)?

    private var vpnManager: NETunnelProviderManager?
    private nonisolated(unsafe) var statusObserver: NSObjectProtocol?

    init() {
        self.tunnelDeviceIP = UserDefaults.standard.string(forKey: "LocSPBuiltInTunnelDeviceIP") ?? "10.7.0.2"
        self.tunnelFakeIP = UserDefaults.standard.string(forKey: "LocSPBuiltInTunnelFakeIP") ?? "10.7.0.1"
        self.tunnelSubnetMask = UserDefaults.standard.string(forKey: "LocSPBuiltInTunnelSubnetMask") ?? "255.255.255.255"
        // 10.7.0.0 is the subnet base. iOS will not deliver packets to it, so the
        // previous default never reflected traffic onto remotepairingd.
        if self.tunnelDeviceIP == "10.7.0.0" {
            self.tunnelDeviceIP = "10.7.0.2"
            UserDefaults.standard.set("10.7.0.2", forKey: "LocSPBuiltInTunnelDeviceIP")
        }
        if self.tunnelSubnetMask == "255.255.255.0" {
            self.tunnelSubnetMask = "255.255.255.255"
            UserDefaults.standard.set("255.255.255.255", forKey: "LocSPBuiltInTunnelSubnetMask")
        }

        let audit = Self.auditProvisioningAndExtension()
        self.signingAudit = audit
        self.isTunnelExtensionEmbedded = audit.extensionEmbedded
        self.resolvedExtensionBundleId = audit.extensionBundleId

        LocSPLogger.shared.log(.info, category: "BuiltInVPN", "Signing audit: \(audit.summary)")

        if !audit.extensionEmbedded {
            self.status = .unavailable("L'estensione LocSPTunnel.appex non è presente in questa build (es. build Free Apple ID senza AppEx). Usa la modalità WireGuard + EMProxy.")
            LocSPLogger.shared.log(.info, category: "BuiltInVPN", "LocSPTunnel.appex non incorporata — modalità Tunnel Integrato non disponibile")
        } else {
            LocSPLogger.shared.log(.info, category: "BuiltInVPN", "Estensione LocSPTunnel rilevata: \(audit.extensionBundleId)")
            setupStatusObserver()
            Task {
                await loadPreferences()
            }
        }
    }

    deinit {
        if let obs = statusObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    // MARK: - Discovery & Provisioning Profile Audit

    func refreshSigningAudit() {
        let audit = Self.auditProvisioningAndExtension()
        self.signingAudit = audit
        self.isTunnelExtensionEmbedded = audit.extensionEmbedded
        self.resolvedExtensionBundleId = audit.extensionBundleId
    }

    private static func parseMobileProvision(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url),
              let startToken = "<plist".data(using: .ascii),
              let endToken = "</plist>".data(using: .ascii),
              let startRange = data.range(of: startToken),
              let endRange = data.range(of: endToken, options: .backwards),
              startRange.lowerBound < endRange.upperBound else {
            return nil
        }
        let plistData = data.subdata(in: startRange.lowerBound..<endRange.upperBound)
        return (try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil)) as? [String: Any]
    }

    private static func extractProvisioningInfo(bundleURL: URL) -> (exists: Bool, teamId: String?, neValues: [String]) {
        let profileURL = bundleURL.appendingPathComponent("embedded.mobileprovision")
        guard FileManager.default.fileExists(atPath: profileURL.path) else {
            return (false, nil, [])
        }
        guard let plist = parseMobileProvision(at: profileURL) else {
            return (true, nil, [])
        }
        let teamId = (plist["TeamIdentifier"] as? [String])?.first
            ?? (plist["Entitlements"] as? [String: Any])?["com.apple.developer.team-identifier"] as? String
        let entitlements = plist["Entitlements"] as? [String: Any]
        let neValues = entitlements?["com.apple.developer.networking.networkextension"] as? [String] ?? []
        return (true, teamId, neValues)
    }

    private static func auditProvisioningAndExtension() -> BuiltInVPNSigningAudit {
        let appBundleId = Bundle.main.bundleIdentifier ?? "com.kred.locsp"
        let appShortVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let appBuildVer = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        let appProv = extractProvisioningInfo(bundleURL: Bundle.main.bundleURL)

        var embedded = false
        var extBundleId = appBundleId + ".LocSPTunnel"
        var extURL: URL?
        var extShortVer = ""
        var extBuildVer = ""

        if let plugInsURL = Bundle.main.builtInPlugInsURL,
           let contents = try? FileManager.default.contentsOfDirectory(
            at: plugInsURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
           ) {
            for url in contents where url.pathExtension.lowercased() == "appex" {
                let infoURL = url.appendingPathComponent("Info.plist")
                guard let data = try? Data(contentsOf: infoURL),
                      let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                      let nsExt = plist["NSExtension"] as? [String: Any],
                      let pointId = nsExt["NSExtensionPointIdentifier"] as? String,
                      pointId == "com.apple.networkextension.packet-tunnel",
                      let foundId = plist["CFBundleIdentifier"] as? String,
                      !foundId.isEmpty else {
                    continue
                }
                embedded = true
                extBundleId = foundId
                extURL = url
                extShortVer = plist["CFBundleShortVersionString"] as? String ?? ""
                extBuildVer = plist["CFBundleVersion"] as? String ?? ""
                break
            }
        }

        let extProv = extURL.map { extractProvisioningInfo(bundleURL: $0) } ?? (false, nil, [])
        let prefixValid = extBundleId.hasPrefix(appBundleId + ".")
        let versionsMatch = !embedded || (appShortVer == extShortVer && appBuildVer == extBuildVer)

        var issues: [String] = []
        if !embedded {
            issues.append("LocSPTunnel.appex non incorporata")
        } else {
            if !prefixValid {
                issues.append("BundleID AppEx (\(extBundleId)) non prefissato da App (\(appBundleId).)")
            }
            if !versionsMatch {
                issues.append("Versione mismatch App(\(appShortVer)/\(appBuildVer)) vs AppEx(\(extShortVer)/\(extBuildVer))")
            }
            if appProv.exists && !appProv.neValues.contains("packet-tunnel-provider") {
                issues.append("Profilo App senza packet-tunnel-provider")
            }
            if extProv.exists && !extProv.neValues.contains("packet-tunnel-provider") {
                issues.append("Profilo AppEx senza packet-tunnel-provider")
            }
            if let t1 = appProv.teamId, let t2 = extProv.teamId, t1 != t2 {
                issues.append("TeamID mismatch App(\(t1)) vs AppEx(\(t2))")
            }
        }

        let summary: String
        if issues.isEmpty {
            let modeTag = appProv.exists ? "Team=\(appProv.teamId ?? "?"), NE=OK" : "TrollStore/NoProfile"
            summary = "OK (\(modeTag), App=\(appBundleId), Ext=\(extBundleId))"
        } else {
            summary = "MISSING/MISMATCH [\(issues.joined(separator: "; "))] (Team=\(appProv.teamId ?? "none"), AppNE=\(appProv.neValues), ExtNE=\(extProv.neValues))"
        }

        return BuiltInVPNSigningAudit(
            appBundleId: appBundleId,
            extensionBundleId: extBundleId,
            extensionEmbedded: embedded,
            bundleIdPrefixValid: prefixValid,
            versionsMatch: versionsMatch,
            appTeamId: appProv.teamId,
            extensionTeamId: extProv.teamId,
            appProfileNetworkExtensionValues: appProv.neValues,
            extensionProfileNetworkExtensionValues: extProv.neValues,
            hasAppProfileFile: appProv.exists,
            hasExtensionProfileFile: extProv.exists,
            summary: summary
        )
    }

    // MARK: - Configuration & Lifecycle

    func updateIPSettings(deviceIP: String, fakeIP: String, subnetMask: String) {
        let cleanDev = deviceIP.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanFake = fakeIP.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanMask = subnetMask.trimmingCharacters(in: .whitespacesAndNewlines)

        var resolvedDev = (cleanDev.isEmpty || cleanDev == "10.7.0.0") ? "10.7.0.2" : cleanDev
        let resolvedFake = cleanFake.isEmpty ? "10.7.0.1" : cleanFake
        if resolvedDev == resolvedFake {
            resolvedDev = (resolvedFake == "10.7.0.2") ? "10.7.0.1" : "10.7.0.2"
        }
        let resolvedMask = (cleanMask.isEmpty || cleanMask == "255.255.255.0") ? "255.255.255.255" : cleanMask

        tunnelDeviceIP = resolvedDev
        tunnelFakeIP = resolvedFake
        tunnelSubnetMask = resolvedMask

        UserDefaults.standard.set(tunnelDeviceIP, forKey: "LocSPBuiltInTunnelDeviceIP")
        UserDefaults.standard.set(tunnelFakeIP, forKey: "LocSPBuiltInTunnelFakeIP")
        UserDefaults.standard.set(tunnelSubnetMask, forKey: "LocSPBuiltInTunnelSubnetMask")

        LocSPLogger.shared.log(.info, category: "BuiltInVPN", "Impostazioni IP salvate: device=\(tunnelDeviceIP), fakePeer=\(tunnelFakeIP), mask=\(tunnelSubnetMask)")

        if status.isConnected {
            Task {
                stopTunnel()
                try? await Task.sleep(nanoseconds: 500_000_000)
                _ = await startTunnel()
            }
        }
    }

    private func setupStatusObserver() {
        statusObserver = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let connection = notification.object as? NEVPNConnection else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let manager = self.vpnManager, connection === manager.connection {
                    self.applyNEStatus(connection.status)
                }
            }
        }
    }

    private func applyNEStatus(_ neStatus: NEVPNStatus) {
        let mapped: BuiltInVPNStatus
        switch neStatus {
        case .invalid, .disconnected:
            mapped = .disconnected
        case .connecting, .reasserting:
            mapped = .connecting
        case .connected:
            mapped = .connected
            lastError = nil
        case .disconnecting:
            mapped = .disconnecting
        @unknown default:
            mapped = .disconnected
        }
        if status != mapped {
            LocSPLogger.shared.log(.info, category: "BuiltInVPN", "Stato tunnel integrato: \(mapped.displayTitle) (NEVPNStatus=\(neStatus.rawValue))")
            status = mapped
            onStatusChanged?(mapped)
        }
    }

    func loadPreferences() async {
        guard isTunnelExtensionEmbedded else { return }
        do {
            let managers = try await NETunnelProviderManager.loadAllFromPreferences()
            let matching = managers.filter { manager in
                guard let proto = manager.protocolConfiguration as? NETunnelProviderProtocol else { return false }
                return proto.providerBundleIdentifier == resolvedExtensionBundleId
            }

            if let active = matching.first(where: { $0.connection.status == .connected || $0.connection.status == .connecting }) ?? matching.first {
                self.vpnManager = active
                self.applyNEStatus(active.connection.status)
                for dup in matching where dup !== active {
                    try? await dup.removeFromPreferences()
                }
            } else {
                self.vpnManager = nil
                self.status = .disconnected
            }
        } catch {
            let msg = friendlyNEError(error)
            self.lastError = msg
            self.status = .error(msg)
            LocSPLogger.shared.log(.error, category: "BuiltInVPN", "loadAllFromPreferences fallito: \(error.localizedDescription)")
        }
    }

    @discardableResult
    func startTunnel() async -> Bool {
        guard isTunnelExtensionEmbedded else {
            let msg = "Estensione LocSPTunnel.appex non presente. Usa WireGuard + EMProxy."
            lastError = msg
            status = .unavailable(msg)
            return false
        }

        if let manager = vpnManager, manager.connection.status == .connected {
            applyNEStatus(.connected)
            return true
        }

        status = .connecting
        lastError = nil

        do {
            let manager = try await loadOrCreateManager()
            self.vpnManager = manager

            // Update protocol configuration & on-demand rules before starting
            let proto = (manager.protocolConfiguration as? NETunnelProviderProtocol) ?? NETunnelProviderProtocol()
            proto.providerBundleIdentifier = resolvedExtensionBundleId
            proto.serverAddress = "LocSP Local Loopback Tunnel"
            manager.protocolConfiguration = proto
            manager.localizedDescription = "LocSP Tunnel"

            let rule = NEOnDemandRuleEvaluateConnection()
            rule.interfaceTypeMatch = .any
            rule.connectionRules = [
                NEEvaluateConnectionRule(
                    matchDomains: [tunnelDeviceIP, tunnelFakeIP],
                    andAction: .connectIfNeeded
                )
            ]
            manager.onDemandRules = [rule]
            manager.isOnDemandEnabled = false
            manager.isEnabled = true

            try await manager.saveToPreferences()
            try await manager.loadFromPreferences()

            if manager.connection.status == .connected {
                applyNEStatus(.connected)
                return true
            }

            if manager.connection.status != .connecting {
                let options: [String: NSObject] = [
                    "TunnelDeviceIP": tunnelDeviceIP as NSObject,
                    "TunnelFakeIP": tunnelFakeIP as NSObject,
                    "TunnelSubnetMask": tunnelSubnetMask as NSObject
                ]

                try manager.connection.startVPNTunnel(options: options)
                LocSPLogger.shared.log(.info, category: "BuiltInVPN", "Avvio tunnel integrato richiesto (device=\(tunnelDeviceIP), peer=\(tunnelFakeIP), mask=\(tunnelSubnetMask))")
            } else {
                LocSPLogger.shared.log(.info, category: "BuiltInVPN", "Tunnel integrato già in fase di connessione, attendo completamento...")
            }

            // Wait up to 6 seconds for NEVPNStatus to reach .connected
            for _ in 0..<24 {
                if manager.connection.status == .connected {
                    applyNEStatus(.connected)
                    return true
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }

            applyNEStatus(manager.connection.status)
            if manager.connection.status != .connected {
                let msg = "Il tunnel integrato non si è connesso (stato \(manager.connection.status.rawValue)). Se hai firmato con Apple ID gratuito senza entitlement NetworkExtension, usa WireGuard + EMProxy."
                lastError = msg
                status = .error(msg)
                LocSPLogger.shared.log(.warn, category: "BuiltInVPN", msg)
                return false
            }
            return true
        } catch {
            let msg = friendlyNEError(error)
            lastError = msg
            status = .error(msg)
            LocSPLogger.shared.log(.error, category: "BuiltInVPN", "Avvio tunnel integrato fallito: \(error)")
            return false
        }
    }

    func stopTunnel() {
        guard let manager = vpnManager else {
            status = isTunnelExtensionEmbedded ? .disconnected : status
            return
        }
        status = .disconnecting
        manager.connection.stopVPNTunnel()
        LocSPLogger.shared.log(.info, category: "BuiltInVPN", "Stop tunnel integrato richiesto")
    }

    func toggleTunnel() {
        if status.isConnected || status.isBusy {
            stopTunnel()
        } else {
            Task {
                _ = await startTunnel()
            }
        }
    }

    func resetProfile() async {
        guard isTunnelExtensionEmbedded else { return }
        stopTunnel()
        do {
            let managers = try await NETunnelProviderManager.loadAllFromPreferences()
            for manager in managers {
                if let proto = manager.protocolConfiguration as? NETunnelProviderProtocol,
                   proto.providerBundleIdentifier == resolvedExtensionBundleId {
                    manager.connection.stopVPNTunnel()
                    try? await manager.removeFromPreferences()
                }
            }
            vpnManager = nil
            status = .disconnected
            lastError = nil
            LocSPLogger.shared.log(.info, category: "BuiltInVPN", "Profilo VPN integrato rimosso")
        } catch {
            let msg = friendlyNEError(error)
            lastError = msg
            status = .error(msg)
        }
    }

    private func loadOrCreateManager() async throws -> NETunnelProviderManager {
        let managers = try await NETunnelProviderManager.loadAllFromPreferences()
        if let existing = managers.first(where: {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == resolvedExtensionBundleId
        }) {
            return existing
        }

        let manager = NETunnelProviderManager()
        manager.localizedDescription = "LocSP Tunnel"
        let proto = NETunnelProviderProtocol()
        proto.providerBundleIdentifier = resolvedExtensionBundleId
        proto.serverAddress = "LocSP Local Loopback Tunnel"
        manager.protocolConfiguration = proto
        manager.isEnabled = true
        return manager
    }

    private func friendlyNEError(_ error: Error) -> String {
        if let neErr = error as? NEVPNError {
            switch neErr.code {
            case .configurationReadWriteFailed:
                let profileHint: String
                if signingAudit.hasAppProfileFile && !signingAudit.isAuthorizedForPacketTunnel {
                    profileHint = " Profilo rilevato: Team \(signingAudit.appTeamId ?? "?") • App NE=\(signingAudit.appProfileNetworkExtensionValues) • AppEx NE=\(signingAudit.extensionProfileNetworkExtensionValues)."
                } else {
                    profileHint = ""
                }
                return "Permesso NetworkExtension negato (NEVPNError #5): il provisioning profile non autorizza 'packet-tunnel-provider' (non supportato da Apple ID gratuiti).\(profileHint) Firma con account Apple Developer a pagamento (o TrollStore), oppure usa WireGuard + EMProxy."
            case .configurationInvalid:
                return "Configurazione VPN non valida o permesso VPN negato. Riprova o usa WireGuard + EMProxy."
            default:
                break
            }
        }
        let nsErr = error as NSError
        return "Errore VPN integrata (\(nsErr.domain) #\(nsErr.code)): \(error.localizedDescription). Con Apple ID gratuito usa WireGuard + EMProxy."
    }
}
