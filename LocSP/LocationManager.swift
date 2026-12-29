import Foundation
import Darwin
import UIKit
import CoreLocation
import Combine
import Network
import Minimuxer

enum PreferredPairingProtocol: String, CaseIterable, Identifiable {
    case auto = "auto"
    case rppairing = "rppairing"
    case lockdown = "lockdown"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return "Automatico (SideStore)"
        case .rppairing: return "RemotePairing (RPPairing)"
        case .lockdown: return "Lockdown (.mobiledevicepairing)"
        }
    }
}

enum LocSPTunnelMode: String, CaseIterable, Identifiable {
    case builtInVPN = "builtInVPN"
    case wireGuardEMProxy = "wireGuardEMProxy"
    case externalLocalVPN = "externalLocalVPN"
    case remoteServer = "remoteServer"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .builtInVPN: return "Tunnel Integrato LocSP"
        case .wireGuardEMProxy: return "WireGuard + EMProxy"
        case .externalLocalVPN: return "VPN Esterna (LocalDevVPN / StosVPN)"
        case .remoteServer: return "Server Remoto"
        }
    }

    var shortName: String {
        switch self {
        case .builtInVPN: return "Tunnel LocSP"
        case .wireGuardEMProxy: return "WireGuard + EMProxy"
        case .externalLocalVPN: return "VPN Esterna"
        case .remoteServer: return "Server Remoto"
        }
    }

    var minimuxerMode: DeviceConnectionMode {
        switch self {
        case .remoteServer: return .remoteServer
        case .builtInVPN, .wireGuardEMProxy, .externalLocalVPN: return .localVPN
        }
    }
}

enum ConnectionHealth: Equatable {
    case noPairing
    case checking
    case ready(protocolName: String, peerIP: String)
    case warning(String)

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

enum LocSPError: LocalizedError {
    case invalidPairingFile(String)
    case minimuxerFailed(String)
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidPairingFile(let detail):
            return "File di pairing non valido: \(detail)"
        case .minimuxerFailed(let detail):
            return "Connessione SideStore/Minimuxer: \(detail)"
        case .commandFailed(let msg):
            return "Errore GPS: \(msg)"
        }
    }
}

private final class LocSPConnectionBindingState: @unchecked Sendable {
    private let lock = NSLock()
    var tunnelMode: LocSPTunnelMode
    var mode: DeviceConnectionMode
    var overridePeerIp: String
    var builtInFakeIp: String
    var remoteServerIp: String
    var customRemotePairingPort: UInt16
    var tunnelIfaceIp: String?
    var tunnelIfaceSubnetMask: String?
    var tunnelPeerIp: String?
    var tunnelPeerSubnetMask: String?
    var tunnelPeerReachable: Bool = false
    var overrideTunnelPeerReachable: Bool = false
    var remoteReachable: Bool = false

    // Short cache for Bonjour _remotepairing._tcp dynamic port + resolved addresses lookup
    private var lastBonjourLookupAt: Date = .distantPast
    private var cachedBonjourPort: UInt16?
    private var cachedBonjourAddresses: [String] = []

    init() {
        let savedTunnelMode = UserDefaults.standard.string(forKey: "LocSPTunnelMode")
        if let raw = savedTunnelMode, let parsed = LocSPTunnelMode(rawValue: raw) {
            self.tunnelMode = parsed
        } else if UserDefaults.standard.bool(forKey: "LocSPEMProxyEnabled") {
            self.tunnelMode = .wireGuardEMProxy
        } else if UserDefaults.standard.string(forKey: "LocSPConnectionMode") == DeviceConnectionMode.remoteServer.rawValue {
            self.tunnelMode = .remoteServer
        } else {
            self.tunnelMode = .builtInVPN
        }
        self.mode = self.tunnelMode.minimuxerMode
        self.overridePeerIp = UserDefaults.standard.string(forKey: "TunnelOverridePeerIp") ?? ""
        self.builtInFakeIp = UserDefaults.standard.string(forKey: "LocSPBuiltInTunnelFakeIP") ?? "10.7.0.1"
        self.remoteServerIp = UserDefaults.standard.string(forKey: "RemoteServerIp") ?? "10.7.0.2"
        let savedPort = UserDefaults.standard.integer(forKey: "RemotePairingPort")
        self.customRemotePairingPort = (savedPort > 0 && savedPort <= Int(UInt16.max)) ? UInt16(savedPort) : 0
    }

    func updateConfig(
        tunnelMode: LocSPTunnelMode,
        overridePeerIp: String,
        builtInFakeIp: String,
        remoteServerIp: String,
        customRemotePairingPort: UInt16
    ) {
        lock.withLock {
            self.tunnelMode = tunnelMode
            self.mode = tunnelMode.minimuxerMode
            self.overridePeerIp = overridePeerIp.trimmingCharacters(in: .whitespacesAndNewlines)
            self.builtInFakeIp = builtInFakeIp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "10.7.0.1" : builtInFakeIp.trimmingCharacters(in: .whitespacesAndNewlines)
            self.remoteServerIp = remoteServerIp.trimmingCharacters(in: .whitespacesAndNewlines)
            self.customRemotePairingPort = customRemotePairingPort
            self.lastBonjourLookupAt = .distantPast
            self.cachedBonjourPort = nil
        }
        UserDefaults.standard.set(tunnelMode.rawValue, forKey: "LocSPTunnelMode")
        UserDefaults.standard.set(tunnelMode.minimuxerMode.rawValue, forKey: "LocSPConnectionMode")
        UserDefaults.standard.set(tunnelMode == .wireGuardEMProxy, forKey: "LocSPEMProxyEnabled")
        UserDefaults.standard.set(self.overridePeerIp, forKey: "TunnelOverridePeerIp")
        UserDefaults.standard.set(self.remoteServerIp, forKey: "RemoteServerIp")
        UserDefaults.standard.set(Int(customRemotePairingPort), forKey: "RemotePairingPort")
    }

    private func effectiveOverridePeerIpLocked() -> String {
        let manual = overridePeerIp.trimmingCharacters(in: .whitespacesAndNewlines)
        if !manual.isEmpty { return manual }
        switch tunnelMode {
        case .wireGuardEMProxy:
            // WireGuard + EMProxy (LocSP_WireGuard.conf) always reflects peer 10.7.0.1
            return "10.7.0.1"
        case .builtInVPN:
            // Embedded LocSPTunnel reflects configured fake/peer IP (default 10.7.0.1)
            return builtInFakeIp
        case .externalLocalVPN, .remoteServer:
            return ""
        }
    }

    func effectivePeerForHandshake() -> String {
        lock.withLock {
            let eff = effectiveOverridePeerIpLocked()
            return eff.isEmpty ? "10.7.0.1" : eff
        }
    }

    func invalidateBonjourCache() {
        lock.withLock {
            lastBonjourLookupAt = .distantPast
            cachedBonjourPort = nil
        }
    }

    private static func isUnusableBonjourAddress(_ ip: String) -> Bool {
        let lower = ip.lowercased()
        return lower == "::1"
            || lower.hasPrefix("127.")
            || lower.hasPrefix("169.254.")
            || lower.hasPrefix("fe80:")
            || lower.hasSuffix("%lo0")
    }

    func updateDiscoveredBonjourServices(_ services: [DiscoveredBonjourService]) {
        var uniqueAddrs: [String] = []
        for svc in services {
            for addr in svc.addresses where !Self.isUnusableBonjourAddress(addr) && !uniqueAddrs.contains(addr) {
                uniqueAddrs.append(addr)
            }
        }
        lock.withLock {
            cachedBonjourAddresses = uniqueAddrs
        }
    }

    func currentBonjourAddresses() -> [String] {
        lock.withLock { cachedBonjourAddresses }
    }

    func currentCachedBonjourPort() -> UInt16? {
        lock.withLock { cachedBonjourPort }
    }

    func currentSettings() -> (tunnelMode: LocSPTunnelMode, mode: DeviceConnectionMode, overridePeerIp: String, remoteServerIp: String, customRemotePairingPort: UInt16) {
        lock.withLock { (tunnelMode, mode, overridePeerIp, remoteServerIp, customRemotePairingPort) }
    }

    func diagnosticState() -> (
        tunnelIfaceIp: String?,
        tunnelPeerIp: String?,
        tunnelPeerReachable: Bool,
        overridePeerReachable: Bool,
        remoteReachable: Bool
    ) {
        lock.withLock {
            (tunnelIfaceIp, tunnelPeerIp, tunnelPeerReachable, overrideTunnelPeerReachable, remoteReachable)
        }
    }

    func resolvedPeerIP() -> String? {
        lock.withLock {
            switch mode {
            case .localVPN:
                let effOverride = effectiveOverridePeerIpLocked()
                if !effOverride.isEmpty, overrideTunnelPeerReachable {
                    return effOverride
                }
                if tunnelPeerReachable {
                    return tunnelPeerIp
                }
                return nil
            case .remoteServer:
                let remote = remoteServerIp.trimmingCharacters(in: .whitespacesAndNewlines)
                return (!remote.isEmpty && remoteReachable) ? remote : nil
            case .notConfigured:
                return nil
            }
        }
    }

    private func resolveDynamicRemotePairingPort(currentPort: UInt16) async -> UInt16 {
        let (manualPort, cached, recentEnough, candidateHosts) = lock.withLock {
            () -> (UInt16, UInt16?, Bool, [String]) in
            var hosts: [String] = []
            if mode == .remoteServer, !remoteServerIp.isEmpty {
                hosts.append(remoteServerIp)
            } else {
                let eff = effectiveOverridePeerIpLocked()
                if !eff.isEmpty { hosts.append(eff) }
                if tunnelMode != .wireGuardEMProxy {
                    if let tp = tunnelPeerIp, !tp.isEmpty, !hosts.contains(tp) { hosts.append(tp) }
                    for defHost in ["10.7.0.1", "10.7.0.2"] where !hosts.contains(defHost) {
                        hosts.append(defHost)
                    }
                    for bAddr in cachedBonjourAddresses where !hosts.contains(bAddr) {
                        hosts.append(bAddr)
                    }
                }
                for lo in ["127.0.0.1", "::1"] where !hosts.contains(lo) {
                    hosts.append(lo)
                }
            }
            return (
                customRemotePairingPort,
                cachedBonjourPort,
                Date().timeIntervalSince(lastBonjourLookupAt) < 8.0,
                hosts
            )
        }

        // If user set a manual port and it hasn't been tried yet, try it first!
        if manualPort > 0 && manualPort != currentPort {
            return manualPort
        }

        // Respect the 8s cache even when cached == currentPort so repeated probes
        // don't trigger redundant 2-second Bonjour scans during Cellular -> Airplane transitions!
        if recentEnough, let cached, cached > 0 {
            return cached
        }

        // Fast check: if currentPort is already listening locally on 127.0.0.1,
        // remotepairingd hasn't moved ports — cache immediately without a 1.8s Bonjour scan!
        if currentPort > 0 && NetworkUtils.testTCP(ip: "127.0.0.1", port: currentPort, timeoutMs: 120) {
            lock.withLock {
                lastBonjourLookupAt = Date()
                cachedBonjourPort = currentPort
            }
            return currentPort
        }

        LocSPLogger.shared.log(.info, category: "Bonjour", "Porta \(currentPort) non raggiungibile: avvio ricerca dinamica _remotepairing._tcp. (come SideStore)...")
        let services = await BonjourPortDiscovery.discover(
            serviceType: MinimuxerConstants.remotePairingDaemonServiceType,
            domain: "local.",
            timeoutSeconds: 1.5
        )

        var bonjourAddrs: [String] = []
        for svc in services {
            for addr in svc.addresses where !Self.isUnusableBonjourAddress(addr) && !bonjourAddrs.contains(addr) {
                bonjourAddrs.append(addr)
            }
        }
        lock.withLock { cachedBonjourAddresses = bonjourAddrs }

        // Probe VPN peers + non-loopback Bonjour addresses first; use 127.0.0.1 ONLY to confirm
        // which dynamic port remotepairingd is listening on (never as a device endpoint IP).
        var allHosts = candidateHosts
        for addr in bonjourAddrs where !allHosts.contains(addr) {
            allHosts.append(addr)
        }

        var candidatePorts: [UInt16] = Array(Set(services.map(\.port))).sorted()
        if !candidatePorts.contains(MinimuxerConstants.remotePairingPort) {
            candidatePorts.append(MinimuxerConstants.remotePairingPort)
        }
        if manualPort > 0 && !candidatePorts.contains(manualPort) {
            candidatePorts.append(manualPort)
        }

        var chosenPort: UInt16?
        if !services.isEmpty {
            LocSPLogger.shared.log(
                .info,
                category: "Bonjour",
                "Porte _remotepairing._tcp. trovate: \(services.map(\.port)) • indirizzi: [\(bonjourAddrs.joined(separator: ", "))]"
            )
        } else {
            LocSPLogger.shared.log(.warn, category: "Bonjour", "Nessun servizio _remotepairing._tcp. trovato in rete locale.")
        }

        // Probe every candidate port against VPN peers + Bonjour resolved addresses
        outer: for port in candidatePorts {
            for host in allHosts {
                if NetworkUtils.testTCP(ip: host, port: port, timeoutMs: 300) {
                    LocSPLogger.shared.log(.info, category: "Bonjour", "Porta dinamica confermata via TCP: \(host):\(port)")
                    chosenPort = port
                    break outer
                }
            }
        }

        if chosenPort == nil {
            let bonjourPorts = Array(Set(services.map(\.port))).sorted()
            chosenPort = bonjourPorts.first(where: { $0 != currentPort })
                ?? bonjourPorts.first
                ?? (currentPort != MinimuxerConstants.remotePairingPort ? MinimuxerConstants.remotePairingPort : nil)
        }

        lock.withLock {
            lastBonjourLookupAt = Date()
            cachedBonjourPort = chosenPort
        }

        return chosenPort ?? (currentPort != 0 ? currentPort : MinimuxerConstants.remotePairingPort)
    }

    func makeBinding() -> ConnectionConfigBinding {
        ConnectionConfigBinding(
            setTunnelIfaceIp: { [weak self] val in
                self?.lock.withLock { self?.tunnelIfaceIp = val }
            },
            setTunnelPeerIp: { [weak self] val in
                self?.lock.withLock { self?.tunnelPeerIp = val }
            },
            setTunnelPeerSubnetMask: { [weak self] val in
                self?.lock.withLock { self?.tunnelPeerSubnetMask = val }
            },
            setTunnelPeerReachable: { [weak self] val in
                self?.lock.withLock { self?.tunnelPeerReachable = val }
            },
            setTunnelIfaceSubnetMask: { [weak self] val in
                self?.lock.withLock { self?.tunnelIfaceSubnetMask = val }
            },
            getRemoteServerIp: { [weak self] in
                self?.lock.withLock { self?.remoteServerIp ?? "" } ?? ""
            },
            setRemoteReachable: { [weak self] val in
                self?.lock.withLock { self?.remoteReachable = val }
            },
            getOverrideTunnelPeerIp: { [weak self] in
                self?.lock.withLock { self?.effectiveOverridePeerIpLocked() ?? "" } ?? ""
            },
            setOverrideTunnelPeerReachable: { [weak self] val in
                self?.lock.withLock { self?.overrideTunnelPeerReachable = val }
            },
            getConnectionMode: { [weak self] in
                self?.lock.withLock { self?.mode ?? .localVPN } ?? .localVPN
            },
            resolveServicePort: { [weak self] servicePort in
                guard let self else {
                    return ServicePort(protocolType: servicePort.protocolType, port: servicePort.protocolType.defaultPort)
                }
                if servicePort.protocolType == .rppairing {
                    let resolvedPort = await self.resolveDynamicRemotePairingPort(currentPort: servicePort.port)
                    return ServicePort(protocolType: .rppairing, port: resolvedPort)
                }
                if servicePort.port != 0 {
                    return servicePort
                }
                return ServicePort(protocolType: servicePort.protocolType, port: servicePort.protocolType.defaultPort)
            },
            getExtraCandidateIps: { [weak self] in
                self?.currentBonjourAddresses() ?? []
            }
        )
    }
}

@MainActor
final class LocationManager: ObservableObject {
    // Pairing files (SideStore naming convention)
    @Published var hasRemotePairingFile = false
    @Published var hasLockdownPairingFile = false
    @Published var preferredProtocol: PreferredPairingProtocol
    @Published var activeProtocol: PairingProtocol = .unknown

    // Connection, Cellular, Bonjour & DDI status
    @Published var connectionHealth: ConnectionHealth = .noPairing
    @Published var tunnelMode: LocSPTunnelMode
    @Published var connectionMode: DeviceConnectionMode
    @Published var overridePeerIp: String
    @Published var remoteServerIp: String
    @Published var customRemotePairingPort: UInt16
    @Published var activeServicePort: UInt16 = MinimuxerConstants.remotePairingPort
    @Published var detectedPeerIP: String?
    @Published var networkTransportLabel: String = "Rilevamento rete..."
    @Published var discoveredBonjourServices: [DiscoveredBonjourService] = []
    @Published var isScanningBonjour = false
    @Published var isDDIMounted = false
    @Published var isMountingDDI = false
    @Published var isDDICachedOffline = false
    @Published var isDownloadingDDI = false
    @Published var isCellularOnlyWithoutWifi = false

    // Embedded LocalDevVPN-equivalent tunnel manager (LocSPTunnel.appex)
    let builtInVPN = BuiltInVPNManager()

    // SideStore EMProxy (WireGuard local server on 127.0.0.1:51820)
    @Published var isEMProxyEnabled = false
    @Published var isEMProxyRunning = false
    @Published var isWireGuardEMProxyLoopbackVerified = false
    @Published var isLegacyWireGuardSubnetDetected = false

    // Error log tracking
    @Published var lastErrorLogURL: URL?
    @Published var lastErrorDate: Date?
    @Published var hasActiveError = false

    // Wireless pairing (SideStore on-device pairing)
    @Published var isWirelessPairingActive = false
    @Published var wirelessPairingPin: String?
    @Published var wirelessPairingStatus = ""

    // GPS simulation state
    @Published var isSimulating = false
    @Published var isWalkingRoute = false
    @Published var isBusy = false
    @Published var currentSimulatedCoordinate: CLLocationCoordinate2D?
    @Published var routeProgress: Double = 0
    @Published var remainingDistanceMeters: Double = 0
    @Published var statusMessage = ""

    var hasAnyPairingFile: Bool {
        hasRemotePairingFile || hasLockdownPairingFile
    }

    var activePairingLabel: String {
        switch activeProtocol {
        case .rppairing: return "RemotePairing"
        case .lockdown: return "Lockdown"
        case .unknown:
            if hasRemotePairingFile { return "RemotePairing" }
            if hasLockdownPairingFile { return "Lockdown" }
            return "Nessun pairing"
        }
    }

    private let bindingState = LocSPConnectionBindingState()
    private var minimuxerStarted = false
    private var hasBoundConfig = false
    private var isRefreshingConnection = false
    private var pendingNetworkRefresh = false
    private var userStoppedBuiltInVPN = false
    private var startedPairingProtocol: PairingProtocol = .unknown
    private var lastNetworkFingerprint: String = ""
    private var lastFailedRefreshAt: Date = .distantPast
    private var lastFailedRefreshFingerprint: String = ""
    private var statusCancellable: AnyCancellable?
    private var pathCancellable: AnyCancellable?
    private var builtInVPNCancellable: AnyCancellable?
    private nonisolated(unsafe) var foregroundObserver: NSObjectProtocol?
    private var autoReconnectTask: Task<Void, Never>?
    private var liveTunnelVerifyTask: Task<Void, Never>?
    private var autoMountDDITask: Task<Void, Never>?
    private var keepAliveTask: Task<Void, Never>?
    private var singlePointTask: Task<Void, Never>?
    private var walkTask: Task<Void, Never>?
    private var wirelessBgTaskID: UIBackgroundTaskIdentifier = .invalid

    private var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    // Same file names used by SideStore 0.7+ / Minimuxer
    private var remotePairingFileURL: URL {
        documentsURL.appendingPathComponent("PairingFile_RemoteRP.plist")
    }

    private var lockdownPairingFileURL: URL {
        documentsURL.appendingPathComponent("PairingFile_Lockdown.plist")
    }

    init() {
        // Initialize precision file logger + Rust idevice file logger FIRST
        LocSPLogger.shared.setup()

        let savedPref = UserDefaults.standard.string(forKey: "LocSPPreferredPairingProtocol")
        self.preferredProtocol = PreferredPairingProtocol(rawValue: savedPref ?? "") ?? .auto

        let settings = bindingState.currentSettings()
        let initialTunnelMode: LocSPTunnelMode
        if UserDefaults.standard.string(forKey: "LocSPTunnelMode") == nil,
           settings.tunnelMode == .builtInVPN,
           !builtInVPN.isTunnelExtensionEmbedded {
            // Build without embedded LocSPTunnel.appex (e.g. Free Apple ID build): default to WireGuard + EMProxy
            initialTunnelMode = .wireGuardEMProxy
            bindingState.updateConfig(
                tunnelMode: .wireGuardEMProxy,
                overridePeerIp: settings.overridePeerIp,
                builtInFakeIp: builtInVPN.tunnelFakeIP,
                remoteServerIp: settings.remoteServerIp,
                customRemotePairingPort: settings.customRemotePairingPort
            )
        } else {
            initialTunnelMode = settings.tunnelMode
        }

        self.tunnelMode = initialTunnelMode
        self.connectionMode = initialTunnelMode.minimuxerMode
        self.overridePeerIp = settings.overridePeerIp
        self.remoteServerIp = settings.remoteServerIp
        self.customRemotePairingPort = settings.customRemotePairingPort

        let initialPort = settings.customRemotePairingPort > 0
            ? settings.customRemotePairingPort
            : MinimuxerConstants.remotePairingPort
        self.activeServicePort = initialPort
        self.isEMProxyEnabled = (initialTunnelMode == .wireGuardEMProxy)

        let probeTimeout = (initialTunnelMode == .wireGuardEMProxy) ? 800 : MinimuxerConstants.defaultTCPProbeTimeoutMs
        Minimuxer.shared.set(MinimuxerParams(backend: .idevice, remotePairingPort: initialPort, deviceProbeTimeout: probeTimeout))
        reloadPairingFilePresence()
        refreshDDICacheStatus()
        updateNetworkTransportLabel()

        if FileManager.default.fileExists(atPath: LocSPLogger.shared.latestErrorLogURL.path) {
            lastErrorLogURL = LocSPLogger.shared.latestErrorLogURL
        }

        builtInVPNCancellable = builtInVPN.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        builtInVPN.onStatusChanged = { [weak self] newStatus in
            guard let self else { return }
            self.updateNetworkTransportLabel()
            if case .connected = newStatus, self.hasAnyPairingFile {
                Task {
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    await self.refreshConnectionStatus()
                }
            }
        }

        observeMinimuxerStatus()
        observeAppLifecycle()

        if hasAnyPairingFile {
            Task {
                if self.tunnelMode == .wireGuardEMProxy {
                    await self.restartEMProxyAndHandshake(triggerHandshake: Minimuxer.shared.network.isUTunAvailable)
                }
                await self.refreshConnectionStatus(autoStartTunnel: false)
            }
        } else {
            if isEMProxyEnabled {
                Task {
                    await self.restartEMProxyAndHandshake(triggerHandshake: false)
                }
            }
            connectionHealth = .noPairing
            statusMessage = "Importa un file di pairing di SideStore (o usa il Pairing Wireless) e attiva il Tunnel."
        }
    }

    deinit {
        if let obs = foregroundObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    private func observeAppLifecycle() {
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.updateNetworkTransportLabel()
                // Critical for WireGuard + EMProxy: iOS reclaims background UDP sockets (127.0.0.1:51820)
                // while switching to the WireGuard app. Check live tunnel health or rebind EMProxy + trigger handshake.
                if self.tunnelMode == .wireGuardEMProxy {
                    var liveTunnelAlive = false
                    if Minimuxer.shared.hasActiveTunnel {
                        liveTunnelAlive = (try? await Minimuxer.shared.core.fetchUDID()) != nil
                    }
                    if !liveTunnelAlive {
                        let hasUTun = Minimuxer.shared.network.isUTunAvailable
                        LocSPLogger.shared.log(.info, category: "EMProxy", "Ritorno in primo piano: riavvio EMProxy (utun=\(hasUTun)) e handshake WireGuard su \(self.bindingState.effectivePeerForHandshake())...")
                        await self.restartEMProxyAndHandshake(triggerHandshake: hasUTun)
                        if self.hasAnyPairingFile {
                            await self.refreshConnectionStatus(autoStartTunnel: false)
                        }
                    }
                } else if self.hasAnyPairingFile && !self.connectionHealth.isReady && !self.isRefreshingConnection {
                    await self.refreshConnectionStatus(autoStartTunnel: false)
                }
            }
        }
    }

    private func currentNetworkFingerprint() -> String {
        let net = Minimuxer.shared.network
        let utunV4 = net.activeInterfaces
            .first(where: { $0.type == .vpnUtun && !$0.ip.isEmpty && !$0.ip.contains(":") })
        let utunTag = utunV4.map { "\($0.name):\($0.ip)/\($0.subnet)" } ?? "none"
        return "\(net.isWifiSatisfied)|\(net.isCellularSatisfied)|\(net.isWiredSatisfied)|\(net.isUTunAvailable)|\(net.isIKEv2IPSecAvailable)|\(utunTag)"
    }

    private func teardownStaleTunnelSession(reason: String, keepEMProxy: Bool) async {
        stopTunnelKeepAlive()
        autoMountDDITask?.cancel()
        autoMountDDITask = nil
        liveTunnelVerifyTask?.cancel()
        liveTunnelVerifyTask = nil
        LocSPLogger.shared.log(.info, category: "Lifecycle", "Teardown controllato tunnel (\(reason))")

        if minimuxerStarted || Minimuxer.shared.hasActiveTunnel {
            try? await Minimuxer.shared.core.stop()
            minimuxerStarted = false
        }
        detectedPeerIP = nil
        isDDIMounted = false
        if !keepEMProxy {
            isWireGuardEMProxyLoopbackVerified = false
        }
    }

    private func observeMinimuxerStatus() {
        pathCancellable = Minimuxer.shared.network.pathPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.updateNetworkTransportLabel()

                    let net = Minimuxer.shared.network
                    let hasInternet = net.isCellularSatisfied || net.isWifiSatisfied || net.isWiredSatisfied
                    let hasVPN = net.isUTunAvailable || net.isIKEv2IPSecAvailable
                    let fingerprint = self.currentNetworkFingerprint()
                    let fingerprintChanged = (fingerprint != self.lastNetworkFingerprint)
                    self.lastNetworkFingerprint = fingerprint

                    if fingerprintChanged {
                        LocSPLogger.shared.log(.info, category: "Network", "Cambio rete reale: \(net.networkSummary) [fp=\(fingerprint)]")
                    }

                    // Case 0: VPN interface vanished completely in localVPN mode -> controlled teardown!
                    if self.connectionMode == .localVPN && !hasVPN {
                        self.autoReconnectTask?.cancel()
                        self.autoReconnectTask = nil
                        if self.minimuxerStarted || Minimuxer.shared.hasActiveTunnel || self.connectionHealth.isReady {
                            await self.teardownStaleTunnelSession(reason: "interfaccia VPN scomparsa", keepEMProxy: false)
                            if self.hasAnyPairingFile {
                                let msg = self.friendlyMinimuxerMessage(.noVPN("VPN interface vanished"))
                                self.connectionHealth = .warning(msg)
                                if !self.isSimulating && !self.isWalkingRoute {
                                    self.statusMessage = msg
                                }
                            }
                        } else {
                            self.isWireGuardEMProxyLoopbackVerified = false
                        }
                        return
                    }

                    // Case 1: Tunnel ALREADY LIVE (e.g. established in Airplane Mode) and network changed
                    // (e.g. Airplane Mode OFF -> 4G/5G returns, or Wi-Fi <-> Cellular).
                    // Actively verify tunnel health after WireGuard/iOS route settle; if broken, cleanly tear down and recover!
                    if self.connectionHealth.isReady && Minimuxer.shared.hasActiveTunnel {
                        self.startTunnelKeepAlive()
                        guard fingerprintChanged else { return }
                        self.liveTunnelVerifyTask?.cancel()
                        self.liveTunnelVerifyTask = Task { [weak self] in
                            try? await Task.sleep(nanoseconds: 750_000_000)
                            guard !Task.isCancelled, let self else { return }
                            guard self.connectionHealth.isReady, Minimuxer.shared.hasActiveTunnel else { return }

                            let alive = (try? await Minimuxer.shared.core.fetchUDID()) != nil
                            if alive {
                                LocSPLogger.shared.log(.info, category: "Lifecycle", "Tunnel RSD verificato vivo dopo cambio rete (\(self.networkTransportLabel))")
                                let curNet = Minimuxer.shared.network
                                let internetReady = curNet.isCellularSatisfied || curNet.isWifiSatisfied || curNet.isWiredSatisfied
                                if internetReady && !self.isDDIMounted && !self.isMountingDDI && !self.isBusy {
                                    self.autoMountDDITask?.cancel()
                                    self.autoMountDDITask = Task { [weak self] in
                                        try? await Task.sleep(nanoseconds: 800_000_000)
                                        guard !Task.isCancelled, let self else { return }
                                        if self.connectionHealth.isReady && Minimuxer.shared.hasActiveTunnel && !self.isDDIMounted && !self.isMountingDDI {
                                            LocSPLogger.shared.log(.info, category: "DDI", "Rete tornata attiva con tunnel RSD vivo: avvio montaggio automatico DDI...")
                                            self.mountDDIManually()
                                        }
                                    }
                                }
                            } else {
                                LocSPLogger.shared.log(.warn, category: "Lifecycle", "Tunnel RSD interrotto al cambio rete / modalità aereo: eseguo teardown pulito e ripristino...")
                                await self.teardownStaleTunnelSession(reason: "tunnel interrotto al cambio rete", keepEMProxy: false)
                                if self.tunnelMode == .wireGuardEMProxy {
                                    await self.restartEMProxyAndHandshake(triggerHandshake: Minimuxer.shared.network.isUTunAvailable)
                                }
                                if self.hasAnyPairingFile {
                                    await self.refreshConnectionStatus(autoStartTunnel: false, isAutomaticRetry: true)
                                }
                            }
                        }
                        return
                    }

                    // Case 2: Not connected yet — deduplicate identical Cellular NWPath bursts to stop error-log storms!
                    guard self.hasAnyPairingFile, !self.connectionHealth.isReady, !self.isBusy, !self.isMountingDDI else {
                        return
                    }
                    let recentlyFailedSameNetwork = (fingerprint == self.lastFailedRefreshFingerprint)
                        && (Date().timeIntervalSince(self.lastFailedRefreshAt) < 4.5)
                    if !fingerprintChanged && recentlyFailedSameNetwork {
                        return
                    }

                    if self.isRefreshingConnection {
                        if fingerprintChanged {
                            self.pendingNetworkRefresh = true
                        }
                        return
                    }

                    self.autoReconnectTask?.cancel()
                    let isOfflineTunnelReady = !hasInternet && hasVPN
                    let delayNs: UInt64 = isOfflineTunnelReady ? 300_000_000 : 500_000_000
                    self.autoReconnectTask = Task { [weak self] in
                        try? await Task.sleep(nanoseconds: delayNs)
                        guard !Task.isCancelled, let self else { return }
                        if self.hasAnyPairingFile && !self.connectionHealth.isReady {
                            if self.isRefreshingConnection {
                                self.pendingNetworkRefresh = true
                            } else {
                                await self.refreshConnectionStatus(autoStartTunnel: false, isAutomaticRetry: true)
                            }
                        }
                    }
                }
            }

        statusCancellable = Minimuxer.shared.core.statusPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] result in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.updateNetworkTransportLabel()
                    switch result {
                    case .success:
                        let peer = self.bindingState.resolvedPeerIP() ?? self.detectedPeerIP ?? "connesso"
                        if let resolved = self.bindingState.resolvedPeerIP() {
                            self.detectedPeerIP = resolved
                        }
                        self.activeProtocol = Minimuxer.shared.core.pairingFileType
                        self.activeServicePort = Minimuxer.shared.currentServicePort
                        self.connectionHealth = .ready(protocolName: self.activePairingLabel, peerIP: "\(peer):\(self.activeServicePort)")
                        self.hasActiveError = false
                        self.startTunnelKeepAlive()
                        LocSPLogger.shared.log(.info, category: "Minimuxer", "Stato pronto: protocol=\(self.activePairingLabel), peer=\(peer):\(self.activeServicePort), net=\(self.networkTransportLabel)")
                    case .failure(let err):
                        if self.hasAnyPairingFile {
                            self.stopTunnelKeepAlive()
                            self.connectionHealth = .warning(self.friendlyMinimuxerMessage(err))
                            LocSPLogger.shared.log(.warn, category: "Minimuxer", "Stato non pronto: \(Minimuxer.shared.core.describeError(err))")
                        } else {
                            self.stopTunnelKeepAlive()
                            self.connectionHealth = .noPairing
                        }
                    }
                }
            }
    }

    private func startTunnelKeepAlive() {
        guard keepAliveTask == nil else { return }
        keepAliveTask = Task { [weak self] in
            var consecutiveFailures = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard !Task.isCancelled, let self else { break }
                guard self.connectionHealth.isReady, Minimuxer.shared.hasActiveTunnel else {
                    break
                }
                guard !self.isBusy, !self.isMountingDDI else { continue }
                do {
                    _ = try await Minimuxer.shared.core.fetchUDID()
                    consecutiveFailures = 0
                    LocSPLogger.shared.log(.debug, category: "KeepAlive", "Ping tunnel RSD OK")
                } catch {
                    consecutiveFailures += 1
                    LocSPLogger.shared.log(.warn, category: "KeepAlive", "Ping tunnel RSD fallito (\(consecutiveFailures)/2): \(error.localizedDescription)")
                    if consecutiveFailures < 2 {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        continue
                    }
                    // Controlled teardown after 2 consecutive failures so UI never stays falsely green
                    await self.teardownStaleTunnelSession(reason: "keep-alive fallito 2 volte", keepEMProxy: false)
                    if self.tunnelMode == .wireGuardEMProxy && Minimuxer.shared.network.isUTunAvailable {
                        await self.restartEMProxyAndHandshake(triggerHandshake: true)
                    }
                    if self.hasAnyPairingFile {
                        await self.refreshConnectionStatus(autoStartTunnel: false, isAutomaticRetry: true)
                    }
                    break
                }
            }
            self?.keepAliveTask = nil
        }
    }

    private func stopTunnelKeepAlive() {
        keepAliveTask?.cancel()
        keepAliveTask = nil
    }

    private func updateNetworkTransportLabel() {
        let net = Minimuxer.shared.network
        let hasVPN = net.isUTunAvailable || net.isIKEv2IPSecAvailable
        isCellularOnlyWithoutWifi = net.isCellularSatisfied && !net.isWifiSatisfied

        // Detect older WireGuard config still using /24 (255.255.255.0) instead of P2P /32 (255.255.255.255)
        if tunnelMode == .wireGuardEMProxy {
            let wgIface = net.activeInterfaces.first { $0.type == .vpnUtun && $0.ip == "10.7.0.10" }
            isLegacyWireGuardSubnetDetected = (wgIface?.subnet == "255.255.255.0")
        } else {
            isLegacyWireGuardSubnetDetected = false
        }

        let activeVpnName: String
        let missingVpnHint: String
        switch tunnelMode {
        case .builtInVPN:
            activeVpnName = builtInVPN.status.isConnected ? "Tunnel LocSP" : "VPN"
            missingVpnHint = "Tunnel LocSP off"
        case .wireGuardEMProxy:
            activeVpnName = "WireGuard"
            missingVpnHint = "WireGuard off"
        case .externalLocalVPN:
            activeVpnName = "VPN"
            missingVpnHint = "VPN off"
        case .remoteServer:
            activeVpnName = "Server"
            missingVpnHint = "Server"
        }

        if net.isWifiSatisfied {
            networkTransportLabel = hasVPN ? "Wi-Fi + \(activeVpnName)" : "Wi-Fi (\(missingVpnHint))"
        } else if net.isCellularSatisfied {
            networkTransportLabel = hasVPN ? "Dati Mobili + \(activeVpnName)" : "Dati Mobili (\(missingVpnHint))"
        } else if net.isWiredSatisfied {
            networkTransportLabel = hasVPN ? "Ethernet + \(activeVpnName)" : "Ethernet"
        } else if hasVPN {
            networkTransportLabel = "\(activeVpnName) (Offline/Aereo)"
        } else {
            networkTransportLabel = "Nessuna rete / VPN"
        }
    }

    func refreshDDICacheStatus() {
        let dmgDir = documentsURL.appendingPathComponent("DMG", isDirectory: true)
        let img = dmgDir.appendingPathComponent("Image.dmg")
        let tc = dmgDir.appendingPathComponent("Image.dmg.trustcache")
        let mft = dmgDir.appendingPathComponent("BuildManifest.plist")
        let imgSize = (try? FileManager.default.attributesOfItem(atPath: img.path)[.size] as? Int) ?? 0
        let tcSize = (try? FileManager.default.attributesOfItem(atPath: tc.path)[.size] as? Int) ?? 0
        let mftSize = (try? FileManager.default.attributesOfItem(atPath: mft.path)[.size] as? Int) ?? 0
        isDDICachedOffline = (imgSize >= 1_000_000 && tcSize >= 64 && mftSize >= 1_000)
    }

    func preDownloadDDIFiles() {
        guard !isDownloadingDDI else { return }
        isDownloadingDDI = true
        statusMessage = "Download Developer Disk Image (circa 20 MB, anche su 4G/5G)..."
        LocSPLogger.shared.log(.info, category: "DDI", "Avvio pre-download offline DDI (Image.dmg, trustcache, BuildManifest)...")

        Task {
            defer {
                self.isDownloadingDDI = false
                self.refreshDDICacheStatus()
            }
            do {
                try await Minimuxer.shared.core.preDownloadDDI(docsPath: documentsURL.path)
                self.refreshDDICacheStatus()
                self.hasActiveError = false
                self.statusMessage = "Developer Disk Image scaricato e salvato in cache offline."
                LocSPLogger.shared.log(.info, category: "DDI", "Pre-download offline DDI completato con successo")
            } catch {
                let logURL = self.logErrorReport(context: "preDownloadDDIFiles", error: error)
                self.statusMessage = "Download DDI fallito: \(presentableError(error)) • Log: \(logURL.lastPathComponent)"
            }
        }
    }

    // MARK: - Built-In Tunnel & SideStore EMProxy (WireGuard Local Server)

    func connectBuiltInTunnel() {
        userStoppedBuiltInVPN = false
        Task {
            let ok = await builtInVPN.startTunnel()
            updateNetworkTransportLabel()
            if ok && hasAnyPairingFile {
                try? await Task.sleep(nanoseconds: 350_000_000)
                await refreshConnectionStatus(autoStartTunnel: false)
            } else if !ok, let err = builtInVPN.lastError {
                statusMessage = err
            }
        }
    }

    func disconnectBuiltInTunnel() {
        userStoppedBuiltInVPN = true
        builtInVPN.stopTunnel()
        updateNetworkTransportLabel()
    }

    func toggleBuiltInTunnel() {
        if builtInVPN.status.isConnected || builtInVPN.status.isBusy {
            disconnectBuiltInTunnel()
        } else {
            connectBuiltInTunnel()
        }
    }

    func updateBuiltInTunnelIPs(deviceIP: String, fakeIP: String, subnetMask: String) {
        builtInVPN.updateIPSettings(deviceIP: deviceIP, fakeIP: fakeIP, subnetMask: subnetMask)
        bindingState.updateConfig(
            tunnelMode: tunnelMode,
            overridePeerIp: overridePeerIp,
            builtInFakeIp: builtInVPN.tunnelFakeIP,
            remoteServerIp: remoteServerIp,
            customRemotePairingPort: customRemotePairingPort
        )
        Task {
            await Minimuxer.shared.core.bindConnectionConfig(bindingState.makeBinding())
            if hasAnyPairingFile && builtInVPN.status.isConnected {
                try? await Task.sleep(nanoseconds: 800_000_000)
                await refreshConnectionStatus(autoStartTunnel: false)
            }
        }
    }

    func switchToWireGuardEMProxy() {
        saveConnectionSettings(
            tunnelMode: .wireGuardEMProxy,
            overridePeerIp: overridePeerIp,
            remoteServerIp: remoteServerIp,
            customRemotePairingPort: customRemotePairingPort
        )
    }

    func restartEMProxyAndHandshake(triggerHandshake: Bool) async {
        guard tunnelMode == .wireGuardEMProxy || isEMProxyEnabled else { return }
        let handshakeHost = bindingState.effectivePeerForHandshake()
        let port = customRemotePairingPort > 0
            ? customRemotePairingPort
            : (activeServicePort > 0 ? activeServicePort : MinimuxerConstants.remotePairingPort)

        Minimuxer.shared.emproxy.setHandshakeClient(host: handshakeHost, port: port, enabled: triggerHandshake)
        do {
            try await Minimuxer.shared.emproxy.restart(
                host: MinimuxerConstants.empServerHost,
                port: MinimuxerConstants.empServerPort
            )
            isEMProxyRunning = true
            if triggerHandshake {
                let probe = NetworkUtils.probeTCP(ip: handshakeHost, port: port, timeoutMs: 250, quiet: true)
                isWireGuardEMProxyLoopbackVerified = probe.reachable || probe.errnoCode == ECONNREFUSED
            }
            LocSPLogger.shared.log(
                .info,
                category: "EMProxy",
                "EMProxy WireGuard attivo su \(MinimuxerConstants.empServerHost):\(MinimuxerConstants.empServerPort) (handshake=\(triggerHandshake) -> \(handshakeHost):\(port), loopbackOK=\(isWireGuardEMProxyLoopbackVerified))"
            )
        } catch {
            let desc = error.localizedDescription
            LocSPLogger.shared.log(.warn, category: "EMProxy", "Riavvio EMProxy fallito: \(desc)")
            isEMProxyRunning = desc.lowercased().contains("already")
            if !isEMProxyRunning {
                isWireGuardEMProxyLoopbackVerified = false
            }
        }
    }

    func manualRestartEMProxyAndReconnect() {
        Task {
            statusMessage = "Riavvio EMProxy (127.0.0.1:51820) e handshake WireGuard..."
            await restartEMProxyAndHandshake(triggerHandshake: true)
            if hasAnyPairingFile {
                await refreshConnectionStatus(autoStartTunnel: false)
            } else {
                statusMessage = isEMProxyRunning
                    ? "EMProxy attivo su 127.0.0.1:51820. Importa un file di pairing e attiva WireGuard."
                    : "Impossibile avviare EMProxy su 127.0.0.1:51820."
            }
        }
    }

    func exportWireGuardConfigFile() -> URL {
        // Standard SideStore EMProxy WireGuard config (matches EMProxy.xcframework hardcoded keys)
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
        let url = documentsURL.appendingPathComponent("LocSP_WireGuard.conf")
        try? Data(config.utf8).write(to: url, options: .atomic)
        LocSPLogger.shared.log(.info, category: "EMProxy", "Esportato file configurazione WireGuard: \(url.lastPathComponent)")
        return url
    }

    private func reloadPairingFilePresence() {
        let fm = FileManager.default
        hasRemotePairingFile = fm.fileExists(atPath: remotePairingFileURL.path)
        hasLockdownPairingFile = fm.fileExists(atPath: lockdownPairingFileURL.path)
    }

    private func candidatePairingFiles() -> [(url: URL, protocolType: PairingProtocol)] {
        switch preferredProtocol {
        case .auto:
            // On iOS 17+, when RemotePairing is available in local VPN modes, ALWAYS stay on RemotePairing!
            // Falling back to Lockdown (62078) over utun poisons Minimuxer's active protocol to .lockdown
            // so subsequent Airplane Mode transitions probe 62078 instead of remotepairingd's port.
            if hasRemotePairingFile {
                if connectionMode == .remoteServer && hasLockdownPairingFile {
                    return [(remotePairingFileURL, .rppairing), (lockdownPairingFileURL, .lockdown)]
                }
                return [(remotePairingFileURL, .rppairing)]
            }
            if hasLockdownPairingFile { return [(lockdownPairingFileURL, .lockdown)] }
            return []
        case .rppairing:
            return hasRemotePairingFile ? [(remotePairingFileURL, .rppairing)] : []
        case .lockdown:
            return hasLockdownPairingFile ? [(lockdownPairingFileURL, .lockdown)] : []
        }
    }

    // MARK: - Bonjour Manual Scanner (SideStore Network Discovery equivalent)

    func scanBonjourRemotePairingPorts() {
        guard !isScanningBonjour else { return }
        isScanningBonjour = true
        Task {
            defer { self.isScanningBonjour = false }
            let services = await BonjourPortDiscovery.discover(
                serviceType: MinimuxerConstants.remotePairingDaemonServiceType,
                domain: "local.",
                timeoutSeconds: 2.5
            )
            self.discoveredBonjourServices = services
            self.bindingState.updateDiscoveredBonjourServices(services)
            LocSPLogger.shared.log(.info, category: "Bonjour", "Scansione manuale completata: \(services.count) servizi trovati")
        }
    }

    // MARK: - Diagnostics & Error Logging

    private func runTCPProbeMatrix() async -> [String] {
        var hosts: [String] = []
        func addHost(_ h: String?) {
            guard let h = h?.trimmingCharacters(in: .whitespacesAndNewlines), !h.isEmpty, !hosts.contains(h) else { return }
            hosts.append(h)
        }

        addHost(overridePeerIp)
        addHost(bindingState.effectivePeerForHandshake())
        addHost(builtInVPN.tunnelFakeIP)
        addHost(bindingState.diagnosticState().tunnelPeerIp)
        addHost("10.7.0.1")
        addHost("10.7.0.2")
        for addr in bindingState.currentBonjourAddresses() {
            addHost(addr)
        }
        for svc in discoveredBonjourServices {
            for addr in svc.addresses {
                addHost(addr)
            }
        }
        for iface in Minimuxer.shared.network.activeInterfaces where iface.type == .cellular || iface.type == .wifi {
            if !iface.ip.isEmpty && !iface.ip.contains(":") {
                addHost(iface.ip)
            }
        }
        addHost("127.0.0.1")
        addHost("::1")

        var ports: [UInt16] = []
        func addPort(_ p: UInt16) {
            guard p > 0, !ports.contains(p) else { return }
            ports.append(p)
        }
        if customRemotePairingPort > 0 { addPort(customRemotePairingPort) }
        if let autoPort = bindingState.currentCachedBonjourPort() { addPort(autoPort) }
        for svc in discoveredBonjourServices { addPort(svc.port) }
        addPort(MinimuxerConstants.remotePairingPort)
        addPort(MinimuxerConstants.lockdowndPort)

        let targetHosts = hosts
        let targetPorts = ports

        return await Task.detached(priority: .utility) {
            await withTaskGroup(of: (Int, String).self, returning: [String].self) { group in
                var idx = 0
                for host in targetHosts {
                    for port in targetPorts {
                        let order = idx
                        idx += 1
                        group.addTask {
                            let res = NetworkUtils.probeTCP(ip: host, port: port, timeoutMs: 250, quiet: true)
                            let status = res.reachable ? "CONNECTED" : res.errorName
                            return (order, "  • \(host):\(port) -> \(status) (\(res.elapsedMs)ms)")
                        }
                    }
                }
                var collected: [(Int, String)] = []
                for await item in group {
                    collected.append(item)
                }
                return collected.sorted { $0.0 < $1.0 }.map(\.1)
            }
        }.value
    }

    private func makeDiagnosticSnapshot(
        targetCoordinate: CLLocationCoordinate2D? = nil,
        tcpProbeMatrix: [String] = [],
        extra: [String: String] = [:]
    ) -> LocSPDiagnosticSnapshot {
        let diag = bindingState.diagnosticState()
        let coordText = (targetCoordinate ?? currentSimulatedCoordinate).map {
            String(format: "%.6f, %.6f", $0.latitude, $0.longitude)
        }
        var mergedExtra = extra
        mergedExtra["TunnelMode"] = tunnelMode.rawValue
        mergedExtra["EffectivePeerIp"] = bindingState.effectivePeerForHandshake()
        mergedExtra["BuiltInVPNStatus"] = builtInVPN.status.displayTitle
        mergedExtra["BuiltInExtensionEmbedded"] = "\(builtInVPN.isTunnelExtensionEmbedded) (\(builtInVPN.resolvedExtensionBundleId))"
        mergedExtra["BuiltInSigningAudit"] = builtInVPN.signingAudit.summary
        mergedExtra["BuiltInTunnelIPs"] = "device=\(builtInVPN.tunnelDeviceIP), peer=\(builtInVPN.tunnelFakeIP), mask=\(builtInVPN.tunnelSubnetMask)"
        mergedExtra["WireGuardLoopbackVerified"] = "\(isWireGuardEMProxyLoopbackVerified)"
        mergedExtra["WireGuardLegacySubnet24"] = "\(isLegacyWireGuardSubnetDetected)"
        mergedExtra["CustomRemotePairingPort"] = customRemotePairingPort > 0 ? "\(customRemotePairingPort)" : "auto (Bonjour)"
        mergedExtra["LiveTunnelActive"] = "\(Minimuxer.shared.hasActiveTunnel)"
        mergedExtra["EMProxyEnabled"] = "\(isEMProxyEnabled) (running=\(isEMProxyRunning))"
        mergedExtra["DDICachedOffline"] = "\(isDDICachedOffline)"
        if !discoveredBonjourServices.isEmpty {
            mergedExtra["LastBonjourServices"] = discoveredBonjourServices
                .map { svc in
                    let addrPart = svc.addresses.isEmpty ? "" : " [\(svc.addresses.joined(separator: ", "))]"
                    return "\(svc.name)@\(svc.hostName):\(svc.port)\(addrPart)"
                }
                .joined(separator: "; ")
        }
        return LocSPDiagnosticSnapshot(
            preferredProtocol: preferredProtocol.rawValue,
            activeProtocol: activeProtocol.rawValue,
            activeServicePort: Minimuxer.shared.currentServicePort,
            hasRemotePairing: hasRemotePairingFile,
            hasLockdownPairing: hasLockdownPairingFile,
            connectionMode: connectionMode.rawValue,
            overridePeerIp: overridePeerIp,
            remoteServerIp: remoteServerIp,
            detectedPeerIp: detectedPeerIP ?? bindingState.resolvedPeerIP(),
            tunnelIfaceIp: diag.tunnelIfaceIp,
            tunnelPeerIp: diag.tunnelPeerIp,
            tunnelPeerReachable: diag.tunnelPeerReachable,
            overridePeerReachable: diag.overridePeerReachable,
            remoteReachable: diag.remoteReachable,
            isDDIMounted: isDDIMounted,
            isSimulating: isSimulating,
            isWalkingRoute: isWalkingRoute,
            targetCoordinate: coordText,
            tcpProbeMatrix: tcpProbeMatrix,
            extraContext: mergedExtra
        )
    }

    @discardableResult
    func logErrorReport(
        context: String,
        error: Error,
        targetCoordinate: CLLocationCoordinate2D? = nil,
        tcpProbeMatrix: [String] = [],
        extra: [String: String] = [:]
    ) -> URL {
        let snapshot = makeDiagnosticSnapshot(
            targetCoordinate: targetCoordinate,
            tcpProbeMatrix: tcpProbeMatrix,
            extra: extra
        )
        let reportURL = LocSPLogger.shared.recordError(context: context, error: error, snapshot: snapshot)
        self.lastErrorLogURL = reportURL
        self.lastErrorDate = Date()
        self.hasActiveError = true
        return reportURL
    }

    func exportDiagnosticLogAsync(reason: String = "Richiesta manuale utente") async -> URL {
        updateNetworkTransportLabel()
        refreshDDICacheStatus()
        let matrix = await runTCPProbeMatrix()
        let snapshot = makeDiagnosticSnapshot(tcpProbeMatrix: matrix, extra: ["Trigger": reason])
        return LocSPLogger.shared.exportDiagnosticSnapshot(reason: reason, snapshot: snapshot)
    }

    @discardableResult
    func exportDiagnosticLog(reason: String = "Richiesta manuale utente") -> URL {
        updateNetworkTransportLabel()
        let snapshot = makeDiagnosticSnapshot(extra: ["Trigger": reason])
        return LocSPLogger.shared.exportDiagnosticSnapshot(reason: reason, snapshot: snapshot)
    }

    func clearLogs() {
        LocSPLogger.shared.clearAllLogs()
        lastErrorLogURL = nil
        lastErrorDate = nil
        hasActiveError = false
    }

    // MARK: - SideStore Pairing Import & Management

    func savePairingFile(from sourceURL: URL) {
        let accessing = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessing { sourceURL.stopAccessingSecurityScopedResource() }
        }

        LocSPLogger.shared.log(.info, category: "Pairing", "Importazione file di pairing: \(sourceURL.lastPathComponent)")

        do {
            let rawData = try Data(contentsOf: sourceURL)
            guard let rawPlist = try PropertyListSerialization.propertyList(from: rawData, options: [], format: nil) as? [String: Any] else {
                throw LocSPError.invalidPairingFile("Il file selezionato non è una property list (.plist / .mobiledevicepairing / .rppairing) valida.")
            }

            let xmlData = try PropertyListSerialization.data(fromPropertyList: rawPlist, format: .xml, options: 0)
            guard let xmlContent = String(data: xmlData, encoding: .utf8) else {
                throw LocSPError.invalidPairingFile("Codifica UTF-8 non riuscita.")
            }

            var savedRemote = false
            var savedLockdown = false

            if let rpFile = try? PairingFileParser.parse(content: xmlContent, preferred: .rppairing) {
                try rpFile.rawData.write(to: remotePairingFileURL, options: .atomic)
                savedRemote = true
            }

            if let ldFile = try? PairingFileParser.parse(content: xmlContent, preferred: .lockdown) {
                try ldFile.rawData.write(to: lockdownPairingFileURL, options: .atomic)
                savedLockdown = true
            }

            guard savedRemote || savedLockdown else {
                do {
                    _ = try PairingFileParser.parse(content: xmlContent, preferred: nil)
                } catch {
                    throw LocSPError.invalidPairingFile(error.localizedDescription)
                }
                throw LocSPError.invalidPairingFile("Formato pairing non riconosciuto.")
            }

            reloadPairingFilePresence()
            minimuxerStarted = false
            isDDIMounted = false
            hasActiveError = false

            if savedRemote && savedLockdown {
                statusMessage = "Pairing completo importato (RemotePairing + Lockdown, stile SideStore)."
            } else if savedRemote {
                statusMessage = "Pairing RemotePairing importato correttamente."
            } else {
                statusMessage = "Pairing Lockdown (.mobiledevicepairing) importato correttamente."
            }
            LocSPLogger.shared.log(.info, category: "Pairing", "Importazione riuscita: remote=\(savedRemote), lockdown=\(savedLockdown)")

            Task {
                await self.restartMinimuxerAndRefresh()
            }
        } catch {
            let logURL = logErrorReport(
                context: "savePairingFile",
                error: error,
                extra: ["FileName": sourceURL.lastPathComponent]
            )
            statusMessage = "Importazione pairing fallita: \(error.localizedDescription) (Log: \(logURL.lastPathComponent))"
        }
    }

    func setPreferredProtocol(_ newProtocol: PreferredPairingProtocol) {
        preferredProtocol = newProtocol
        UserDefaults.standard.set(newProtocol.rawValue, forKey: "LocSPPreferredPairingProtocol")
        LocSPLogger.shared.log(.info, category: "Pairing", "Protocollo preferito cambiato in: \(newProtocol.rawValue)")
        minimuxerStarted = false
        Task {
            await self.restartMinimuxerAndRefresh()
        }
    }

    func deletePairingFiles(protocolType: PairingProtocol? = nil) {
        let fm = FileManager.default
        if protocolType == nil || protocolType == .rppairing {
            try? fm.removeItem(at: remotePairingFileURL)
        }
        if protocolType == nil || protocolType == .lockdown {
            try? fm.removeItem(at: lockdownPairingFileURL)
        }
        reloadPairingFilePresence()
        minimuxerStarted = false
        isDDIMounted = false
        LocSPLogger.shared.log(.info, category: "Pairing", "File di pairing rimossi (scope=\(protocolType?.rawValue ?? "all"))")

        Task {
            try? await Minimuxer.shared.core.stop()
            if self.hasAnyPairingFile {
                await self.refreshConnectionStatus()
            } else {
                self.activeProtocol = .unknown
                self.detectedPeerIP = nil
                self.connectionHealth = .noPairing
                self.statusMessage = "File di pairing rimossi."
            }
        }
    }

    func saveConnectionSettings(
        tunnelMode: LocSPTunnelMode,
        overridePeerIp: String,
        remoteServerIp: String,
        customRemotePairingPort: UInt16
    ) {
        let modeChanged = (self.tunnelMode != tunnelMode)
        self.tunnelMode = tunnelMode
        self.connectionMode = tunnelMode.minimuxerMode
        self.isEMProxyEnabled = (tunnelMode == .wireGuardEMProxy)
        self.overridePeerIp = overridePeerIp.trimmingCharacters(in: .whitespacesAndNewlines)
        self.remoteServerIp = remoteServerIp.trimmingCharacters(in: .whitespacesAndNewlines)
        self.customRemotePairingPort = customRemotePairingPort
        if tunnelMode == .builtInVPN {
            self.userStoppedBuiltInVPN = false
        }

        bindingState.updateConfig(
            tunnelMode: tunnelMode,
            overridePeerIp: self.overridePeerIp,
            builtInFakeIp: builtInVPN.tunnelFakeIP,
            remoteServerIp: self.remoteServerIp,
            customRemotePairingPort: customRemotePairingPort
        )

        let targetPort = customRemotePairingPort > 0 ? customRemotePairingPort : MinimuxerConstants.remotePairingPort
        let probeTimeout = (tunnelMode == .wireGuardEMProxy) ? 800 : MinimuxerConstants.defaultTCPProbeTimeoutMs
        Minimuxer.shared.set(MinimuxerParams(remotePairingPort: targetPort, deviceProbeTimeout: probeTimeout))
        self.activeServicePort = Minimuxer.shared.currentServicePort
        updateNetworkTransportLabel()

        LocSPLogger.shared.log(
            .info,
            category: "Connection",
            "Impostazioni salvate: tunnelMode=\(tunnelMode.rawValue), minimuxerMode=\(tunnelMode.minimuxerMode.rawValue), override=\(self.overridePeerIp.isEmpty ? "<auto:\(bindingState.effectivePeerForHandshake())>" : self.overridePeerIp), remote=\(self.remoteServerIp), rpPort=\(customRemotePairingPort), probeTimeout=\(probeTimeout)ms"
        )

        Task {
            if modeChanged && minimuxerStarted {
                try? await Minimuxer.shared.core.stop()
                self.minimuxerStarted = false
            }

            if tunnelMode == .wireGuardEMProxy {
                if self.builtInVPN.status.isConnected || self.builtInVPN.status.isBusy {
                    self.builtInVPN.stopTunnel()
                }
                await self.restartEMProxyAndHandshake(triggerHandshake: Minimuxer.shared.network.isUTunAvailable)
            } else {
                if self.isEMProxyRunning {
                    try? await Minimuxer.shared.emproxy.stop()
                    self.isEMProxyRunning = false
                    self.isWireGuardEMProxyLoopbackVerified = false
                    LocSPLogger.shared.log(.info, category: "EMProxy", "EMProxy fermato (modalità cambiata in \(tunnelMode.rawValue))")
                }
                if tunnelMode != .builtInVPN && (self.builtInVPN.status.isConnected || self.builtInVPN.status.isBusy) {
                    self.builtInVPN.stopTunnel()
                }
            }

            await Minimuxer.shared.core.bindConnectionConfig(bindingState.makeBinding())
            if self.hasAnyPairingFile {
                await self.refreshConnectionStatus(autoStartTunnel: tunnelMode == .builtInVPN)
            } else {
                self.updateNetworkTransportLabel()
            }
        }
    }

    // MARK: - SideStore Wireless Pairing

    private func endWirelessBackgroundTask() {
        if wirelessBgTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(wirelessBgTaskID)
            wirelessBgTaskID = .invalid
        }
    }

    func startWirelessPairing() {
        guard !isWirelessPairingActive else { return }
        isWirelessPairingActive = true
        wirelessPairingPin = nil
        wirelessPairingStatus = "Avvio servizio Bonjour per pairing wireless (stile SideStore)..."
        LocSPLogger.shared.log(.info, category: "WirelessPair", "Avvio wireless pairing Bonjour...")

        endWirelessBackgroundTask()
        wirelessBgTaskID = UIApplication.shared.beginBackgroundTask(withName: "LocSPWirelessPairing") { [weak self] in
            Task { @MainActor [weak self] in
                self?.endWirelessBackgroundTask()
            }
        }

        let wp = Minimuxer.shared.wirelessPair
        wp.onReadyToPair = { [weak self] serviceID, port in
            Task { @MainActor in
                guard let self else { return }
                self.wirelessPairingStatus = "Host 'LocSP' in ascolto su porta \(port) (ID: \(serviceID)). Apri Impostazioni o avvia il pairing da un dispositivo sulla stessa Wi-Fi."
                LocSPLogger.shared.log(.info, category: "WirelessPair", "Pronto su porta \(port) (serviceID=\(serviceID))")
            }
        }
        wp.onPinReceived = { [weak self] pin in
            Task { @MainActor in
                guard let self else { return }
                self.wirelessPairingPin = pin
                self.wirelessPairingStatus = "Inserisci il PIN mostrato qui sotto per completare il pairing."
                LocSPLogger.shared.log(.info, category: "WirelessPair", "PIN ricevuto dal dispositivo")
            }
        }

        wp.start(
            hostName: "LocSP",
            hostModel: MinimuxerConstants.defaultHostModel,
            outPath: documentsURL.path,
            resolveFileName: { @Sendable _, _ in "PairingFile_RemoteRP.plist" }
        ) { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                self.isWirelessPairingActive = false
                self.endWirelessBackgroundTask()
                switch result {
                case .success(let record):
                    self.wirelessPairingPin = nil
                    self.wirelessPairingStatus = "Pairing wireless completato con \(record.name)!"
                    self.reloadPairingFilePresence()
                    self.minimuxerStarted = false
                    self.hasActiveError = false
                    self.statusMessage = "RemotePairing salvato tramite Pairing Wireless."
                    LocSPLogger.shared.log(.info, category: "WirelessPair", "Completato con \(record.name) (\(record.model))")
                    Task {
                        await self.restartMinimuxerAndRefresh()
                    }
                case .failure(let error):
                    self.wirelessPairingPin = nil
                    let logURL = self.logErrorReport(context: "wirelessPairing", error: error)
                    self.wirelessPairingStatus = "Pairing wireless fallito: \(error.localizedDescription) (Log: \(logURL.lastPathComponent))"
                }
            }
        }
    }

    func stopWirelessPairing() {
        Minimuxer.shared.wirelessPair.stop()
        endWirelessBackgroundTask()
        isWirelessPairingActive = false
        wirelessPairingPin = nil
        wirelessPairingStatus = "Pairing wireless annullato."
        LocSPLogger.shared.log(.info, category: "WirelessPair", "Annullato dall'utente")
    }

    // MARK: - Minimuxer Lifecycle & Readiness

    private func restartMinimuxerAndRefresh() async {
        if minimuxerStarted {
            try? await Minimuxer.shared.core.stop()
            minimuxerStarted = false
        }
        bindingState.invalidateBonjourCache()
        await refreshConnectionStatus()
    }

    private func attemptConnect(
        pairingURL: URL,
        protocolType: PairingProtocol,
        maxAttempts: Int
    ) async throws {
        guard let pairingContent = try? String(contentsOf: pairingURL, encoding: .utf8),
              !pairingContent.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).isEmpty else {
            throw LocSPError.invalidPairingFile("Il file di pairing salvato è vuoto o illeggibile.")
        }

        if protocolType == .rppairing && customRemotePairingPort > 0 {
            Minimuxer.shared.set(MinimuxerParams(remotePairingPort: customRemotePairingPort))
        }

        LocSPLogger.shared.log(
            .info,
            category: "Minimuxer",
            "attemptConnect(protocol=\(protocolType.rawValue), port=\(Minimuxer.shared.port(for: protocolType)), net=\(Minimuxer.shared.network.networkSummary))"
        )

        if !hasBoundConfig {
            await Minimuxer.shared.core.bindConnectionConfig(bindingState.makeBinding())
            hasBoundConfig = true
        }

        if !minimuxerStarted || startedPairingProtocol != protocolType {
            if minimuxerStarted {
                try? await Minimuxer.shared.core.stop()
                minimuxerStarted = false
            }
            do {
                try await Minimuxer.shared.core.start(
                    pairingFile: pairingContent,
                    mountPath: documentsURL.path,
                    preferred: protocolType
                )
                minimuxerStarted = true
                startedPairingProtocol = protocolType
                activeProtocol = Minimuxer.shared.core.pairingFileType
                activeServicePort = Minimuxer.shared.currentServicePort
                LocSPLogger.shared.log(.info, category: "Minimuxer", "Minimuxer avviato con protocollo .\(activeProtocol.rawValue) porta \(activeServicePort)")
            } catch let mmError as MinimuxerError {
                throw LocSPError.minimuxerFailed(friendlyMinimuxerMessage(mmError))
            } catch {
                throw LocSPError.minimuxerFailed(error.localizedDescription)
            }
        }

        await Minimuxer.shared.core.bindConnectionConfig(bindingState.makeBinding())

        var lastErrorObj: Error = LocSPError.minimuxerFailed("Minimuxer non risulta pronto.")
        var didMidLoopEMProxyRecovery = false
        for attempt in 0..<maxAttempts {
            // During Airplane Mode transitions WireGuard may rebind its UDP socket (wgBumpSockets),
            // causing 10.7.0.1 probes to shift from ECONNREFUSED(61) to ETIMEDOUT.
            // Detect that stall inside the retry loop and cleanly re-handshake EMProxy once!
            if tunnelMode == .wireGuardEMProxy && attempt > 0 && !didMidLoopEMProxyRecovery && Minimuxer.shared.network.isUTunAvailable {
                let peer = bindingState.effectivePeerForHandshake()
                let probePort = customRemotePairingPort > 0
                    ? customRemotePairingPort
                    : (bindingState.currentCachedBonjourPort() ?? activeServicePort)
                let probe = NetworkUtils.probeTCP(ip: peer, port: probePort, timeoutMs: 250, quiet: true)
                if probe.reachable || probe.errnoCode == ECONNREFUSED {
                    isWireGuardEMProxyLoopbackVerified = true
                } else if probe.errnoCode == ETIMEDOUT || probe.errnoCode == EHOSTUNREACH || probe.errnoCode == ENETDOWN {
                    didMidLoopEMProxyRecovery = true
                    isWireGuardEMProxyLoopbackVerified = false
                    LocSPLogger.shared.log(.warn, category: "EMProxy", "Stallo tunnel WireGuard rilevato durante cambio rete (\(probe.errorName)): riavvio EMProxy e handshake...")
                    await restartEMProxyAndHandshake(triggerHandshake: true)
                }
            }

            await Minimuxer.shared.network.refreshEndpoint()
            updateNetworkTransportLabel()

            switch await Minimuxer.shared.core.isReady(withNetworkCheck: false, withDDIMountCheck: false) {
            case .success(true):
                let peer = bindingState.resolvedPeerIP() ?? "connesso"
                detectedPeerIP = bindingState.resolvedPeerIP()
                activeProtocol = Minimuxer.shared.core.pairingFileType
                activeServicePort = Minimuxer.shared.currentServicePort
                connectionHealth = .ready(protocolName: activePairingLabel, peerIP: "\(peer):\(activeServicePort)")
                hasActiveError = false
                LocSPLogger.shared.log(.info, category: "Minimuxer", "Pronto al tentativo \(attempt + 1): peer=\(peer):\(activeServicePort), protocol=\(activePairingLabel), net=\(networkTransportLabel)")
                return
            case .success(false):
                lastErrorObj = LocSPError.minimuxerFailed("Minimuxer non risulta pronto.")
            case .failure(let error):
                lastErrorObj = error
            }

            if attempt < maxAttempts - 1 {
                let net = Minimuxer.shared.network
                let isAirplaneWindow = !net.isWifiSatisfied && !net.isCellularSatisfied && !net.isWiredSatisfied && (net.isUTunAvailable || net.isIKEv2IPSecAvailable)
                try? await Task.sleep(nanoseconds: isAirplaneWindow ? 350_000_000 : 200_000_000)
            }
        }

        throw lastErrorObj
    }

    private func ensureMinimuxerReady(autoStartTunnel: Bool = false) async throws {
        updateNetworkTransportLabel()

        let candidates = candidatePairingFiles()
        guard !candidates.isEmpty else {
            throw LocSPError.invalidPairingFile("Nessun file di pairing disponibile per il protocollo selezionato (\(preferredProtocol.displayName)).")
        }

        // Auto-start embedded LocSPTunnel when explicitly requested and not manually disconnected
        if tunnelMode == .builtInVPN,
           autoStartTunnel,
           !userStoppedBuiltInVPN,
           builtInVPN.isTunnelExtensionEmbedded,
           !builtInVPN.status.isConnected {
            let started = await builtInVPN.startTunnel()
            if started {
                try? await Task.sleep(nanoseconds: 300_000_000)
                updateNetworkTransportLabel()
            }
        }

        // Ensure SideStore EMProxy is freshly bound and WireGuard handshake is woken up when in WireGuard + EMProxy mode.
        // IMPORTANT: ECONNREFUSED(61) from 10.7.0.1 proves WireGuard <-> EMProxy Noise session is ALREADY LIVE!
        // Do NOT stop/restart EMProxy on ECONNREFUSED, or we tear down the active WireGuard session right before Airplane Mode.
        if tunnelMode == .wireGuardEMProxy && !Minimuxer.shared.hasActiveTunnel {
            let hasUTun = Minimuxer.shared.network.isUTunAvailable
            let peer = bindingState.effectivePeerForHandshake()
            let port = customRemotePairingPort > 0
                ? customRemotePairingPort
                : (bindingState.currentCachedBonjourPort() ?? activeServicePort)
            var wireGuardSessionAlive = false
            if isEMProxyRunning && hasUTun {
                let probe = NetworkUtils.probeTCP(ip: peer, port: port, timeoutMs: 250, quiet: true)
                wireGuardSessionAlive = probe.reachable || probe.errnoCode == ECONNREFUSED
            }
            isWireGuardEMProxyLoopbackVerified = wireGuardSessionAlive
            if !wireGuardSessionAlive {
                await restartEMProxyAndHandshake(triggerHandshake: hasUTun)
            }
        }

        // Fast path if already started & ready
        if minimuxerStarted,
           case .success(true) = await Minimuxer.shared.core.isReady(withNetworkCheck: false, withDDIMountCheck: false) {
            let peer = bindingState.resolvedPeerIP() ?? detectedPeerIP ?? "connesso"
            if let resolved = bindingState.resolvedPeerIP() {
                detectedPeerIP = resolved
            }
            activeProtocol = Minimuxer.shared.core.pairingFileType
            activeServicePort = Minimuxer.shared.currentServicePort
            connectionHealth = .ready(protocolName: activePairingLabel, peerIP: "\(peer):\(activeServicePort)")
            startTunnelKeepAlive()
            return
        }

        let net = Minimuxer.shared.network
        let isAirplaneWindow = !net.isWifiSatisfied && !net.isCellularSatisfied && !net.isWiredSatisfied && (net.isUTunAvailable || net.isIKEv2IPSecAvailable)

        var lastError: Error = LocSPError.minimuxerFailed("Minimuxer non risulta pronto.")
        for (index, candidate) in candidates.enumerated() {
            // During Airplane Mode on 4G/5G, iOS takes ~2-3s to fully drop pdp_ip0 before remotepairingd opens on utun.
            // Poll up to ~5.6s (16 x 350ms) so we never miss the exact moment pdp_ip0 drops!
            let attempts = isAirplaneWindow ? 16 : (candidates.count > 1 ? 2 : 3)
            do {
                try await attemptConnect(
                    pairingURL: candidate.url,
                    protocolType: candidate.protocolType,
                    maxAttempts: attempts
                )
                return
            } catch {
                lastError = error
                if index + 1 < candidates.count {
                    LocSPLogger.shared.log(
                        .warn,
                        category: "Minimuxer",
                        "Connessione .\(candidate.protocolType.rawValue) fallita (\(error.localizedDescription)); tento fallback automatico su .\(candidates[index + 1].protocolType.rawValue)..."
                    )
                }
            }
        }

        connectionHealth = .warning(presentableError(lastError))
        throw lastError
    }

    func refreshConnectionStatus(autoStartTunnel: Bool = false, isAutomaticRetry: Bool = false) async {
        guard !isRefreshingConnection else {
            pendingNetworkRefresh = true
            return
        }
        isRefreshingConnection = true
        pendingNetworkRefresh = false
        defer {
            isRefreshingConnection = false
            if pendingNetworkRefresh && !connectionHealth.isReady && hasAnyPairingFile {
                pendingNetworkRefresh = false
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    await self?.refreshConnectionStatus(autoStartTunnel: false, isAutomaticRetry: true)
                }
            }
        }

        updateNetworkTransportLabel()
        guard hasAnyPairingFile else {
            stopTunnelKeepAlive()
            connectionHealth = .noPairing
            detectedPeerIP = nil
            isDDIMounted = false
            return
        }

        // If a live RSD tunnel is already open, don't flash .checking or tear it down — verify directly!
        if !Minimuxer.shared.hasActiveTunnel {
            connectionHealth = .checking
        }
        do {
            try await ensureMinimuxerReady(autoStartTunnel: autoStartTunnel)
            startTunnelKeepAlive()
            lastFailedRefreshFingerprint = ""
            let mounted = (try? await Minimuxer.shared.core.isDDIMounted()) ?? false
            isDDIMounted = mounted
            hasActiveError = false
            if !isSimulating && !isWalkingRoute {
                let peer = detectedPeerIP ?? "VPN"
                let net = Minimuxer.shared.network
                let isOfflineAirplane = !net.isWifiSatisfied && !net.isCellularSatisfied && !net.isWiredSatisfied
                if mounted {
                    statusMessage = "Pronto (\(activePairingLabel) • \(peer):\(activeServicePort) • \(networkTransportLabel) • DDI montato)"
                } else if isOfflineAirplane {
                    statusMessage = "Tunnel agganciato (\(peer):\(activeServicePort))! Disattiva ora Modalità Aereo per montare il DDI su 4G/5G."
                } else {
                    statusMessage = "Pronto (\(activePairingLabel) • \(peer):\(activeServicePort) • \(networkTransportLabel) • DDI auto)"
                }
            }
        } catch {
            stopTunnelKeepAlive()
            isDDIMounted = false
            let fp = currentNetworkFingerprint()
            let sameFailureBurst = isAutomaticRetry
                && fp == lastFailedRefreshFingerprint
                && Date().timeIntervalSince(lastFailedRefreshAt) < 10.0
            lastFailedRefreshFingerprint = fp
            lastFailedRefreshAt = Date()

            if !sameFailureBurst {
                let matrix = await runTCPProbeMatrix()
                let logURL = logErrorReport(context: "refreshConnectionStatus", error: error, tcpProbeMatrix: matrix)
                if !isSimulating && !isWalkingRoute {
                    statusMessage = "\(presentableError(error)) • Log salvato: \(logURL.lastPathComponent)"
                }
            } else {
                LocSPLogger.shared.log(.debug, category: "Network", "Report duplicato soppresso per stesso stato rete (\(fp))")
                if !isSimulating && !isWalkingRoute {
                    statusMessage = presentableError(error)
                }
            }
        }
    }

    func mountDDIManually() {
        guard hasAnyPairingFile, !isMountingDDI else { return }
        isMountingDDI = true
        statusMessage = "Verifica stato e montaggio Developer Disk Image (DDI)..."
        LocSPLogger.shared.log(.info, category: "DDI", "Avvio montaggio manuale DDI (cached=\(isDDICachedOffline), liveTunnel=\(Minimuxer.shared.hasActiveTunnel), net=\(Minimuxer.shared.network.networkSummary))")

        Task {
            defer {
                self.isMountingDDI = false
                self.refreshDDICacheStatus()
            }
            do {
                let net = Minimuxer.shared.network
                let hasInternet = net.isWifiSatisfied || net.isCellularSatisfied || net.isWiredSatisfied

                if !self.isDDICachedOffline && hasInternet {
                    self.statusMessage = "Download file DDI in cache offline..."
                    try? await Minimuxer.shared.core.preDownloadDDI(docsPath: documentsURL.path)
                    self.refreshDDICacheStatus()
                }

                self.statusMessage = "Verifica tunnel Minimuxer..."
                try await ensureMinimuxerReady(autoStartTunnel: true)
                self.startTunnelKeepAlive()

                if (try? await Minimuxer.shared.core.isDDIMounted()) == true {
                    self.isDDIMounted = true
                    self.hasActiveError = false
                    self.statusMessage = "Developer Disk Image già montato e pronto."
                    LocSPLogger.shared.log(.info, category: "DDI", "DDI già montato")
                    return
                }

                if !hasInternet {
                    // In Airplane Mode Apple TSS (gs.apple.com) cannot be reached to personalize the DDI ticket.
                    // Keep the live tunnel open and let the user turn Airplane Mode OFF so auto-mount finishes on 4G/5G!
                    self.hasActiveError = false
                    self.statusMessage = "Tunnel VPN pronto! Disattiva ora la Modalità Aereo (senza chiudere LocSP): su 4G/5G il tunnel resterà attivo e il DDI verrà montato automaticamente."
                    LocSPLogger.shared.log(.info, category: "DDI", "Montaggio DDI rimandato: nessuna connessione internet per Apple TSS (Modalità Aereo). Tunnel RSD mantenuto attivo.")
                    return
                }

                self.statusMessage = "Firma Apple TSS e montaggio DDI su \(networkTransportLabel)..."
                _ = try await Minimuxer.shared.core.mountDDI(docsPath: documentsURL.path)
                self.isDDIMounted = true
                self.hasActiveError = false
                self.statusMessage = "Developer Disk Image montato correttamente su \(networkTransportLabel)!"
                LocSPLogger.shared.log(.info, category: "DDI", "Montaggio manuale DDI completato")
            } catch {
                let matrix = await runTCPProbeMatrix()
                let logURL = logErrorReport(context: "mountDDIManually", error: error, tcpProbeMatrix: matrix)
                self.statusMessage = "Errore montaggio DDI: \(presentableError(error)) • Log: \(logURL.lastPathComponent)"
            }
        }
    }

    // MARK: - Native Location Simulation (Single Point & Route)

    func startSimulation(lat: Double, lon: Double) {
        guard hasAnyPairingFile else { return }
        stopRouteWalk()
        singlePointTask?.cancel()
        isBusy = true
        statusMessage = isDDIMounted
            ? "Invio posizione GPS..."
            : "Connessione Minimuxer, montaggio DDI e avvio GPS..."
        LocSPLogger.shared.log(.info, category: "GPS", String(format: "startSimulation(%.6f, %.6f)", lat, lon))

        let targetCoord = CLLocationCoordinate2D(latitude: lat, longitude: lon)

        singlePointTask = Task {
            defer { self.isBusy = false }
            do {
                try await ensureMinimuxerReady(autoStartTunnel: true)
                try Task.checkCancellation()
                try await Minimuxer.shared.core.setSimulatedLocation(latitude: lat, longitude: lon)
                self.isDDIMounted = true
                self.refreshDDICacheStatus()
                self.isSimulating = true
                self.hasActiveError = false
                self.currentSimulatedCoordinate = targetCoord
                self.statusMessage = String(format: "GPS attivo: %.5f, %.5f (%@)", lat, lon, self.networkTransportLabel)
                LocSPLogger.shared.log(.info, category: "GPS", String(format: "Posizione impostata con successo: %.6f, %.6f", lat, lon))
            } catch is CancellationError {
                return
            } catch {
                self.isSimulating = false
                let matrix = await runTCPProbeMatrix()
                let logURL = logErrorReport(
                    context: "startSimulation",
                    error: error,
                    targetCoordinate: targetCoord,
                    tcpProbeMatrix: matrix,
                    extra: ["Action": "setSimulatedLocation"]
                )
                self.statusMessage = "Errore GPS: \(presentableError(error)) • Log: \(logURL.lastPathComponent)"
            }
        }
    }

    func updateLocation(lat: Double, lon: Double) {
        guard hasAnyPairingFile else { return }
        stopRouteWalk()
        singlePointTask?.cancel()
        isBusy = true
        LocSPLogger.shared.log(.info, category: "GPS", String(format: "updateLocation(%.6f, %.6f)", lat, lon))

        let targetCoord = CLLocationCoordinate2D(latitude: lat, longitude: lon)

        singlePointTask = Task {
            defer { self.isBusy = false }
            do {
                try await ensureMinimuxerReady(autoStartTunnel: true)
                try Task.checkCancellation()
                try await Minimuxer.shared.core.setSimulatedLocation(latitude: lat, longitude: lon)
                self.isDDIMounted = true
                self.isSimulating = true
                self.hasActiveError = false
                self.currentSimulatedCoordinate = targetCoord
                self.statusMessage = String(format: "GPS attivo: %.5f, %.5f (%@)", lat, lon, self.networkTransportLabel)
            } catch is CancellationError {
                return
            } catch {
                self.isSimulating = false
                let logURL = logErrorReport(
                    context: "updateLocation",
                    error: error,
                    targetCoordinate: targetCoord,
                    extra: ["Action": "updateSimulatedLocation"]
                )
                self.statusMessage = "Errore GPS: \(presentableError(error)) • Log: \(logURL.lastPathComponent)"
            }
        }
    }

    func startRouteWalk(coordinates: [CLLocationCoordinate2D], speedMetersPerSecond: Double) {
        guard hasAnyPairingFile, coordinates.count >= 2 else { return }
        stopRouteWalk()
        singlePointTask?.cancel()
        isBusy = true
        statusMessage = isDDIMounted
            ? "Avvio percorso..."
            : "Preparazione Minimuxer e montaggio DDI..."

        let updateIntervalSeconds = 1.0
        let interpolated = Self.interpolateRoute(
            coordinates: coordinates,
            stepMeters: max(1.0, speedMetersPerSecond * updateIntervalSeconds)
        )
        let totalDistance = Self.totalDistance(of: interpolated)
        LocSPLogger.shared.log(
            .info,
            category: "Route",
            String(format: "Avvio percorso: waypoints=%d, distanza=%.1fm, speed=%.2fm/s", interpolated.count, totalDistance, speedMetersPerSecond)
        )

        walkTask = Task {
            do {
                try await ensureMinimuxerReady(autoStartTunnel: true)
                try Task.checkCancellation()
            } catch is CancellationError {
                self.isBusy = false
                return
            } catch {
                self.isBusy = false
                let logURL = logErrorReport(
                    context: "startRouteWalk.prepare",
                    error: error,
                    targetCoordinate: interpolated.first,
                    extra: ["Waypoints": "\(interpolated.count)"]
                )
                self.statusMessage = "\(presentableError(error)) • Log: \(logURL.lastPathComponent)"
                return
            }

            self.isBusy = false
            self.isSimulating = true
            self.isWalkingRoute = true
            self.hasActiveError = false
            self.routeProgress = 0
            self.remainingDistanceMeters = totalDistance

            var coveredDistance: Double = 0

            for index in 0..<interpolated.count {
                if Task.isCancelled { break }
                let coord = interpolated[index]

                do {
                    try await Minimuxer.shared.core.setSimulatedLocation(
                        latitude: coord.latitude,
                        longitude: coord.longitude
                    )
                    self.isDDIMounted = true
                    self.currentSimulatedCoordinate = coord
                    self.remainingDistanceMeters = max(0, totalDistance - coveredDistance)
                    self.routeProgress = totalDistance > 0 ? min(1.0, coveredDistance / totalDistance) : 1.0
                    self.statusMessage = String(format: "In movimento: %.5f, %.5f", coord.latitude, coord.longitude)
                } catch {
                    let logURL = logErrorReport(
                        context: "startRouteWalk.step",
                        error: error,
                        targetCoordinate: coord,
                        extra: [
                            "StepIndex": "\(index)/\(interpolated.count)",
                            "SpeedMps": String(format: "%.2f", speedMetersPerSecond)
                        ]
                    )
                    self.statusMessage = "Percorso interrotto: \(presentableError(error)) • Log: \(logURL.lastPathComponent)"
                    break
                }

                if index + 1 < interpolated.count {
                    let next = interpolated[index + 1]
                    let segmentDist = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                        .distance(from: CLLocation(latitude: next.latitude, longitude: next.longitude))
                    coveredDistance += segmentDist
                    let delaySeconds = max(0.25, segmentDist / max(speedMetersPerSecond, 0.5))
                    do {
                        try await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
                    } catch {
                        break
                    }
                }
            }

            self.isWalkingRoute = false
            if !Task.isCancelled && self.routeProgress >= 0.99 {
                self.remainingDistanceMeters = 0
                self.statusMessage = "Percorso completato (posizione mantenuta a destinazione)."
                LocSPLogger.shared.log(.info, category: "Route", "Percorso completato")
            }
        }
    }

    func stopRouteWalk() {
        walkTask?.cancel()
        walkTask = nil
        isWalkingRoute = false
    }

    func stopSimulation() {
        stopRouteWalk()
        singlePointTask?.cancel()
        singlePointTask = nil
        isBusy = true
        statusMessage = "Ripristino posizione GPS reale..."
        LocSPLogger.shared.log(.info, category: "GPS", "Richiesta stopSimulation / ripristino GPS reale")

        Task {
            defer { self.isBusy = false }
            do {
                if hasAnyPairingFile {
                    try await ensureMinimuxerReady(autoStartTunnel: true)
                    try await Minimuxer.shared.core.clearSimulatedLocation()
                }
                self.isSimulating = false
                self.hasActiveError = false
                self.currentSimulatedCoordinate = nil
                self.routeProgress = 0
                self.remainingDistanceMeters = 0
                self.statusMessage = "Simulazione GPS fermata. Posizione reale ripristinata."
                LocSPLogger.shared.log(.info, category: "GPS", "GPS reale ripristinato")
            } catch {
                self.isSimulating = false
                self.currentSimulatedCoordinate = nil
                let logURL = logErrorReport(context: "stopSimulation", error: error)
                self.statusMessage = "Simulazione interrotta (avviso reset: \(presentableError(error))) • Log: \(logURL.lastPathComponent)"
            }
        }
    }

    // MARK: - Helpers

    private func presentableError(_ error: Error) -> String {
        if let mmError = error as? MinimuxerError {
            return friendlyMinimuxerMessage(mmError)
        }
        return error.localizedDescription
    }

    private func friendlyMinimuxerMessage(_ error: MinimuxerError) -> String {
        let onCellular = Minimuxer.shared.network.isCellularSatisfied && !Minimuxer.shared.network.isWifiSatisfied
        let airplaneHint = onCellular
            ? " Su soli Dati Mobili (4G/5G): attiva Modalità Aereo per 3s restando su LocSP finché diventa verde, poi disattivala (il tunnel RSD resterà attivo su 4G/5G)."
            : ""

        let modeHint: String
        switch tunnelMode {
        case .builtInVPN:
            if !builtInVPN.isTunnelExtensionEmbedded {
                modeHint = " Questa build (Free Apple ID) non include l'estensione LocSPTunnel: passa a 'WireGuard + EMProxy' in Impostazioni Pairing."
            } else if let vpnErr = builtInVPN.lastError {
                modeHint = " \(vpnErr)"
            } else {
                modeHint = " Attiva 'Tunnel Integrato LocSP' in Impostazioni Pairing (Device \(builtInVPN.tunnelDeviceIP) / Peer \(builtInVPN.tunnelFakeIP)).\(airplaneHint)"
            }
        case .wireGuardEMProxy:
            modeHint = " Verifica che nell'app WireGuard sia attivo il profilo LocSP_WireGuard.conf (Endpoint 127.0.0.1:51820, AllowedIPs 10.7.0.1/32), poi torna in LocSP e premi 'Riavvia EMProxy e Handshake'.\(airplaneHint)"
        case .externalLocalVPN:
            modeHint = " Verifica che la VPN esterna (LocalDevVPN / StosVPN) sia connessa con Tunnel IP 10.7.0.2/30 e Device IP 10.7.0.1/32 (Override Peer IP vuoto qui).\(airplaneHint)"
        case .remoteServer:
            modeHint = " Verifica che l'IP del Server Remoto (\(remoteServerIp)) sia raggiungibile sulla porta \(activeServicePort)."
        }

        switch error {
        case .noVPN:
            switch tunnelMode {
            case .builtInVPN:
                if !builtInVPN.isTunnelExtensionEmbedded {
                    return "Tunnel Integrato non disponibile in questa build senza AppEx. Passa alla modalità 'WireGuard + EMProxy' in Impostazioni Pairing."
                }
                return "Il Tunnel Integrato LocSP non è attivo. Premilo per connetterlo oppure passa a WireGuard + EMProxy."
            case .wireGuardEMProxy:
                return "Profilo WireGuard non attivo. Apri l'app WireGuard, attiva 'LocSP_WireGuard.conf' (Endpoint 127.0.0.1:51820) e torna su LocSP."
            case .externalLocalVPN:
                return "Nessuna VPN locale rilevata. Attiva LocalDevVPN / StosVPN oppure passa al Tunnel Integrato o a WireGuard + EMProxy."
            case .remoteServer:
                return "Connessione al Server Remoto non pronta."
            }
        case .invalidVPN(let reason):
            if tunnelMode == .wireGuardEMProxy && isWireGuardEMProxyLoopbackVerified && onCellular {
                return "WireGuard + EMProxy OK (10.7.0.1 risponde in 1ms)! Su soli Dati Mobili 4G/5G iOS blocca nuove connessioni sul tunnel: attiva Modalità Aereo per 3-5s restando su LocSP finché diventa verde, poi disattivala (il DDI si monterà automaticamente)."
            }
            return "Tunnel VPN non raggiungibile (\(reason)).\(modeHint)"
        case .noDevice(let reason):
            if tunnelMode == .wireGuardEMProxy && isWireGuardEMProxyLoopbackVerified && onCellular {
                return "WireGuard + EMProxy OK (10.7.0.1 risponde in 1ms)! Su soli Dati Mobili 4G/5G iOS blocca nuove connessioni sul tunnel: attiva Modalità Aereo per 3-5s restando su LocSP finché diventa verde, poi disattivala (il DDI si monterà automaticamente)."
            }
            return "Daemon iOS non raggiungibile sul tunnel (\(reason)).\(modeHint)"
        case .invalidPairing(let proto, let reason):
            return "File di pairing \(proto) non accettato dal dispositivo (\(reason)). Rigeneralo come in SideStore."
        case .mount(_, let reason):
            return "Impossibile montare il Developer Disk Image (\(reason)). Verifica connessione (Wi-Fi o Dati Mobili) e Modalità Sviluppatore."
        case .downloadImage(let reason):
            return "Download Developer Disk Image fallito (\(reason)). Verifica la connessione internet (Wi-Fi o Dati Mobili)."
        case .locationSimulation(let reason):
            return "\(reason)"
        default:
            return Minimuxer.shared.core.describeError(error)
        }
    }

    private static func interpolateRoute(
        coordinates: [CLLocationCoordinate2D],
        stepMeters: Double
    ) -> [CLLocationCoordinate2D] {
        guard coordinates.count >= 2 else { return coordinates }
        var result: [CLLocationCoordinate2D] = [coordinates[0]]

        for i in 0..<(coordinates.count - 1) {
            let start = coordinates[i]
            let end = coordinates[i + 1]
            let startLoc = CLLocation(latitude: start.latitude, longitude: start.longitude)
            let endLoc = CLLocation(latitude: end.latitude, longitude: end.longitude)
            let dist = startLoc.distance(from: endLoc)

            if dist <= stepMeters {
                result.append(end)
            } else {
                let steps = max(1, Int(ceil(dist / stepMeters)))
                for s in 1...steps {
                    let t = Double(s) / Double(steps)
                    let lat = start.latitude + (end.latitude - start.latitude) * t
                    let lon = start.longitude + (end.longitude - start.longitude) * t
                    result.append(CLLocationCoordinate2D(latitude: lat, longitude: lon))
                }
            }
        }
        return result
    }

    private static func totalDistance(of coords: [CLLocationCoordinate2D]) -> Double {
        guard coords.count >= 2 else { return 0 }
        var total: Double = 0
        for i in 0..<(coords.count - 1) {
            let a = CLLocation(latitude: coords[i].latitude, longitude: coords[i].longitude)
            let b = CLLocation(latitude: coords[i + 1].latitude, longitude: coords[i + 1].longitude)
            total += a.distance(from: b)
        }
        return total
    }
}
