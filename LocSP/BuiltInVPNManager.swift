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

/// Manages LocSP's embedded `LocSPTunnel` NEPacketTunnelProvider (exact same mechanism as LocalDevVPN).
/// Automatically resolves the runtime `.appex` bundle identifier even after sideloading re-signing
/// (e.g. when SideStore/Feather appends a Team ID suffix to bundle identifiers).
@MainActor
final class BuiltInVPNManager: ObservableObject {
    @Published var status: BuiltInVPNStatus = .disconnected
    @Published var isTunnelExtensionEmbedded: Bool = false
    @Published var resolvedExtensionBundleId: String = ""
    @Published var lastError: String?

    @Published var tunnelDeviceIP: String
    @Published var tunnelFakeIP: String
    @Published var tunnelSubnetMask: String

    var onStatusChanged: ((BuiltInVPNStatus) -> Void)?

    private var vpnManager: NETunnelProviderManager?
    private nonisolated(unsafe) var statusObserver: NSObjectProtocol?

    init() {
        self.tunnelDeviceIP = UserDefaults.standard.string(forKey: "LocSPBuiltInTunnelDeviceIP") ?? "10.7.0.0"
        self.tunnelFakeIP = UserDefaults.standard.string(forKey: "LocSPBuiltInTunnelFakeIP") ?? "10.7.0.1"
        self.tunnelSubnetMask = UserDefaults.standard.string(forKey: "LocSPBuiltInTunnelSubnetMask") ?? "255.255.255.0"

        let detected = Self.discoverPacketTunnelExtensionBundleId()
        self.isTunnelExtensionEmbedded = detected.embedded
        self.resolvedExtensionBundleId = detected.bundleId

        if !detected.embedded {
            self.status = .unavailable("L'estensione LocSPTunnel.appex non è presente in questa build (es. build Free Apple ID senza AppEx). Usa la modalità WireGuard + EMProxy.")
            LocSPLogger.shared.log(.info, category: "BuiltInVPN", "LocSPTunnel.appex non incorporata — modalità Tunnel Integrato non disponibile")
        } else {
            LocSPLogger.shared.log(.info, category: "BuiltInVPN", "Estensione LocSPTunnel rilevata: \(detected.bundleId)")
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

    // MARK: - Discovery

    private static func discoverPacketTunnelExtensionBundleId() -> (embedded: Bool, bundleId: String) {
        let fallback = (Bundle.main.bundleIdentifier ?? "com.kred.locsp") + ".LocSPTunnel"
        guard let plugInsURL = Bundle.main.builtInPlugInsURL,
              let contents = try? FileManager.default.contentsOfDirectory(
                at: plugInsURL,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
              ) else {
            return (false, fallback)
        }

        for url in contents where url.pathExtension.lowercased() == "appex" {
            let infoURL = url.appendingPathComponent("Info.plist")
            guard let data = try? Data(contentsOf: infoURL),
                  let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                  let nsExt = plist["NSExtension"] as? [String: Any],
                  let pointId = nsExt["NSExtensionPointIdentifier"] as? String,
                  pointId == "com.apple.networkextension.packet-tunnel",
                  let extBundleId = plist["CFBundleIdentifier"] as? String,
                  !extBundleId.isEmpty else {
                continue
            }
            return (true, extBundleId)
        }

        return (false, fallback)
    }

    // MARK: - Configuration & Lifecycle

    func updateIPSettings(deviceIP: String, fakeIP: String, subnetMask: String) {
        let cleanDev = deviceIP.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanFake = fakeIP.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanMask = subnetMask.trimmingCharacters(in: .whitespacesAndNewlines)

        tunnelDeviceIP = cleanDev.isEmpty ? "10.7.0.0" : cleanDev
        tunnelFakeIP = cleanFake.isEmpty ? "10.7.0.1" : cleanFake
        tunnelSubnetMask = cleanMask.isEmpty ? "255.255.255.0" : cleanMask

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
                return "Impossibile salvare il profilo VPN: l'entitlement NetworkExtension (packet-tunnel-provider) non è autorizzato dal profilo di firma (Apple ID gratuito). Usa la modalità WireGuard + EMProxy."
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
