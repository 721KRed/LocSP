import Foundation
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
    var mode: DeviceConnectionMode
    var overridePeerIp: String
    var remoteServerIp: String
    var customRemotePairingPort: UInt16
    var tunnelIfaceIp: String?
    var tunnelIfaceSubnetMask: String?
    var tunnelPeerIp: String?
    var tunnelPeerSubnetMask: String?
    var tunnelPeerReachable: Bool = false
    var overrideTunnelPeerReachable: Bool = false
    var remoteReachable: Bool = false

    // Short cache for Bonjour _remotepairing._tcp dynamic port lookup
    private var lastBonjourLookupAt: Date = .distantPast
    private var cachedBonjourPort: UInt16?

    init() {
        let savedMode = UserDefaults.standard.string(forKey: "LocSPConnectionMode")
        if savedMode == DeviceConnectionMode.remoteServer.rawValue {
            self.mode = .remoteServer
        } else {
            self.mode = .localVPN
        }
        // Match SideStore: empty override lets Minimuxer auto-discover the VPN peer IP.
        self.overridePeerIp = UserDefaults.standard.string(forKey: "TunnelOverridePeerIp") ?? ""
        self.remoteServerIp = UserDefaults.standard.string(forKey: "RemoteServerIp") ?? "10.7.0.2"
        let savedPort = UserDefaults.standard.integer(forKey: "RemotePairingPort")
        self.customRemotePairingPort = (savedPort > 0 && savedPort <= Int(UInt16.max)) ? UInt16(savedPort) : 0
    }

    func updateConfig(
        mode: DeviceConnectionMode,
        overridePeerIp: String,
        remoteServerIp: String,
        customRemotePairingPort: UInt16
    ) {
        lock.withLock {
            self.mode = mode
            self.overridePeerIp = overridePeerIp.trimmingCharacters(in: .whitespacesAndNewlines)
            self.remoteServerIp = remoteServerIp.trimmingCharacters(in: .whitespacesAndNewlines)
            self.customRemotePairingPort = customRemotePairingPort
            self.lastBonjourLookupAt = .distantPast
            self.cachedBonjourPort = nil
        }
        UserDefaults.standard.set(mode.rawValue, forKey: "LocSPConnectionMode")
        UserDefaults.standard.set(self.overridePeerIp, forKey: "TunnelOverridePeerIp")
        UserDefaults.standard.set(self.remoteServerIp, forKey: "RemoteServerIp")
        UserDefaults.standard.set(Int(customRemotePairingPort), forKey: "RemotePairingPort")
    }

    func invalidateBonjourCache() {
        lock.withLock {
            lastBonjourLookupAt = .distantPast
            cachedBonjourPort = nil
        }
    }

    func currentSettings() -> (mode: DeviceConnectionMode, overridePeerIp: String, remoteServerIp: String, customRemotePairingPort: UInt16) {
        lock.withLock { (mode, overridePeerIp, remoteServerIp, customRemotePairingPort) }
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
                let override = overridePeerIp.trimmingCharacters(in: .whitespacesAndNewlines)
                if !override.isEmpty, overrideTunnelPeerReachable {
                    return override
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
                if !overridePeerIp.isEmpty { hosts.append(overridePeerIp) }
                if let tp = tunnelPeerIp, !tp.isEmpty { hosts.append(tp) }
                hosts.append(contentsOf: ["10.7.0.2", "10.7.0.1"])
            }
            return (
                customRemotePairingPort,
                cachedBonjourPort,
                Date().timeIntervalSince(lastBonjourLookupAt) < 8.0,
                hosts
            )
        }

        if manualPort > 0 {
            return manualPort
        }

        if recentEnough, let cached, cached > 0 {
            return cached
        }

        LocSPLogger.shared.log(.info, category: "Bonjour", "Porta \(currentPort) non raggiungibile: avvio ricerca dinamica _remotepairing._tcp. (come SideStore)...")
        let services = await BonjourPortDiscovery.discover(
            serviceType: MinimuxerConstants.remotePairingDaemonServiceType,
            domain: "local.",
            timeoutSeconds: 1.8
        )

        var chosenPort: UInt16?
        if !services.isEmpty {
            let uniquePorts = Array(Set(services.map(\.port))).sorted()
            LocSPLogger.shared.log(.info, category: "Bonjour", "Porte _remotepairing._tcp. trovate: \(uniquePorts)")

            // Prefer the discovered port that actually accepts TCP on our tunnel peer IP
            outer: for port in uniquePorts {
                for host in candidateHosts {
                    if NetworkUtils.testTCP(ip: host, port: port, timeoutMs: 350) {
                        LocSPLogger.shared.log(.info, category: "Bonjour", "Porta dinamica confermata via TCP: \(host):\(port)")
                        chosenPort = port
                        break outer
                    }
                }
            }

            if chosenPort == nil {
                chosenPort = uniquePorts.first(where: { $0 != currentPort }) ?? uniquePorts.first
            }
        } else {
            LocSPLogger.shared.log(.warn, category: "Bonjour", "Nessun servizio _remotepairing._tcp. trovato in rete locale.")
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
                self?.lock.withLock { self?.overridePeerIp ?? "" } ?? ""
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
    private var startedPairingProtocol: PairingProtocol = .unknown
    private var statusCancellable: AnyCancellable?
    private var pathCancellable: AnyCancellable?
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
        self.connectionMode = settings.mode
        self.overridePeerIp = settings.overridePeerIp
        self.remoteServerIp = settings.remoteServerIp
        self.customRemotePairingPort = settings.customRemotePairingPort

        let initialPort = settings.customRemotePairingPort > 0
            ? settings.customRemotePairingPort
            : MinimuxerConstants.remotePairingPort
        self.activeServicePort = initialPort

        Minimuxer.shared.set(MinimuxerParams(backend: .idevice, remotePairingPort: initialPort))
        reloadPairingFilePresence()
        updateNetworkTransportLabel()

        if FileManager.default.fileExists(atPath: LocSPLogger.shared.latestErrorLogURL.path) {
            lastErrorLogURL = LocSPLogger.shared.latestErrorLogURL
        }

        observeMinimuxerStatus()

        if hasAnyPairingFile {
            Task {
                await self.refreshConnectionStatus()
            }
        } else {
            connectionHealth = .noPairing
            statusMessage = "Importa un file di pairing di SideStore (o usa il Pairing Wireless) e attiva LocalDevVPN."
        }
    }

    private func observeMinimuxerStatus() {
        pathCancellable = Minimuxer.shared.network.pathPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.updateNetworkTransportLabel()
                    LocSPLogger.shared.log(.info, category: "Network", "Cambio rete rilevato: \(Minimuxer.shared.network.networkSummary)")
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
                        let peer = self.bindingState.resolvedPeerIP() ?? "connesso"
                        self.detectedPeerIP = self.bindingState.resolvedPeerIP()
                        self.activeProtocol = Minimuxer.shared.core.pairingFileType
                        self.activeServicePort = Minimuxer.shared.currentServicePort
                        self.connectionHealth = .ready(protocolName: self.activePairingLabel, peerIP: peer)
                        self.hasActiveError = false
                        LocSPLogger.shared.log(.info, category: "Minimuxer", "Stato pronto: protocol=\(self.activePairingLabel), peer=\(peer):\(self.activeServicePort), net=\(self.networkTransportLabel)")
                    case .failure(let err):
                        if self.hasAnyPairingFile {
                            self.connectionHealth = .warning(self.friendlyMinimuxerMessage(err))
                            LocSPLogger.shared.log(.warn, category: "Minimuxer", "Stato non pronto: \(Minimuxer.shared.core.describeError(err))")
                        } else {
                            self.connectionHealth = .noPairing
                        }
                    }
                }
            }
    }

    private func updateNetworkTransportLabel() {
        let net = Minimuxer.shared.network
        let hasVPN = net.isUTunAvailable || net.isIKEv2IPSecAvailable
        if net.isWifiSatisfied {
            networkTransportLabel = hasVPN ? "Wi-Fi + VPN" : "Wi-Fi (VPN off)"
        } else if net.isCellularSatisfied {
            networkTransportLabel = hasVPN ? "Dati Mobili + VPN" : "Dati Mobili (VPN off)"
        } else if net.isWiredSatisfied {
            networkTransportLabel = hasVPN ? "Ethernet + VPN" : "Ethernet"
        } else if hasVPN {
            networkTransportLabel = "VPN Locale"
        } else {
            networkTransportLabel = "Nessuna rete / VPN"
        }
    }

    private func reloadPairingFilePresence() {
        let fm = FileManager.default
        hasRemotePairingFile = fm.fileExists(atPath: remotePairingFileURL.path)
        hasLockdownPairingFile = fm.fileExists(atPath: lockdownPairingFileURL.path)
    }

    private func candidatePairingFiles() -> [(url: URL, protocolType: PairingProtocol)] {
        switch preferredProtocol {
        case .auto:
            // Try RemotePairing first (SideStore default), then automatically fall back to Lockdown if present
            var list: [(URL, PairingProtocol)] = []
            if hasRemotePairingFile { list.append((remotePairingFileURL, .rppairing)) }
            if hasLockdownPairingFile { list.append((lockdownPairingFileURL, .lockdown)) }
            return list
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
            LocSPLogger.shared.log(.info, category: "Bonjour", "Scansione manuale completata: \(services.count) servizi trovati")
        }
    }

    // MARK: - Diagnostics & Error Logging

    private func makeDiagnosticSnapshot(
        targetCoordinate: CLLocationCoordinate2D? = nil,
        extra: [String: String] = [:]
    ) -> LocSPDiagnosticSnapshot {
        let diag = bindingState.diagnosticState()
        let coordText = (targetCoordinate ?? currentSimulatedCoordinate).map {
            String(format: "%.6f, %.6f", $0.latitude, $0.longitude)
        }
        var mergedExtra = extra
        mergedExtra["CustomRemotePairingPort"] = customRemotePairingPort > 0 ? "\(customRemotePairingPort)" : "auto (Bonjour)"
        if !discoveredBonjourServices.isEmpty {
            mergedExtra["LastBonjourServices"] = discoveredBonjourServices
                .map { "\($0.name)@\($0.hostName):\($0.port)" }
                .joined(separator: ", ")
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
            extraContext: mergedExtra
        )
    }

    @discardableResult
    func logErrorReport(
        context: String,
        error: Error,
        targetCoordinate: CLLocationCoordinate2D? = nil,
        extra: [String: String] = [:]
    ) -> URL {
        let snapshot = makeDiagnosticSnapshot(targetCoordinate: targetCoordinate, extra: extra)
        let reportURL = LocSPLogger.shared.recordError(context: context, error: error, snapshot: snapshot)
        self.lastErrorLogURL = reportURL
        self.lastErrorDate = Date()
        self.hasActiveError = true
        return reportURL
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
        mode: DeviceConnectionMode,
        overridePeerIp: String,
        remoteServerIp: String,
        customRemotePairingPort: UInt16
    ) {
        self.connectionMode = mode
        self.overridePeerIp = overridePeerIp.trimmingCharacters(in: .whitespacesAndNewlines)
        self.remoteServerIp = remoteServerIp.trimmingCharacters(in: .whitespacesAndNewlines)
        self.customRemotePairingPort = customRemotePairingPort
        bindingState.updateConfig(
            mode: mode,
            overridePeerIp: self.overridePeerIp,
            remoteServerIp: self.remoteServerIp,
            customRemotePairingPort: customRemotePairingPort
        )

        let targetPort = customRemotePairingPort > 0 ? customRemotePairingPort : MinimuxerConstants.remotePairingPort
        Minimuxer.shared.set(MinimuxerParams(remotePairingPort: targetPort))
        self.activeServicePort = Minimuxer.shared.currentServicePort

        LocSPLogger.shared.log(
            .info,
            category: "Connection",
            "Impostazioni salvate: mode=\(mode.rawValue), override=\(self.overridePeerIp), remote=\(self.remoteServerIp), rpPort=\(customRemotePairingPort)"
        )

        Task {
            await Minimuxer.shared.core.bindConnectionConfig(bindingState.makeBinding())
            await self.refreshConnectionStatus()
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

        await Minimuxer.shared.core.bindConnectionConfig(bindingState.makeBinding())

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

        var lastErrorObj: Error = LocSPError.minimuxerFailed("Minimuxer non risulta pronto.")
        for attempt in 0..<maxAttempts {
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
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }

        throw lastErrorObj
    }

    private func ensureMinimuxerReady() async throws {
        updateNetworkTransportLabel()

        let candidates = candidatePairingFiles()
        guard !candidates.isEmpty else {
            throw LocSPError.invalidPairingFile("Nessun file di pairing disponibile per il protocollo selezionato (\(preferredProtocol.displayName)).")
        }

        // Fast path if already started & ready
        if minimuxerStarted,
           case .success(true) = await Minimuxer.shared.core.isReady(withNetworkCheck: false, withDDIMountCheck: false) {
            let peer = bindingState.resolvedPeerIP() ?? "connesso"
            detectedPeerIP = bindingState.resolvedPeerIP()
            activeProtocol = Minimuxer.shared.core.pairingFileType
            activeServicePort = Minimuxer.shared.currentServicePort
            connectionHealth = .ready(protocolName: activePairingLabel, peerIP: "\(peer):\(activeServicePort)")
            return
        }

        var lastError: Error = LocSPError.minimuxerFailed("Minimuxer non risulta pronto.")
        for (index, candidate) in candidates.enumerated() {
            let attempts = candidates.count > 1 ? 4 : 6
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

    func refreshConnectionStatus() async {
        updateNetworkTransportLabel()
        guard hasAnyPairingFile else {
            connectionHealth = .noPairing
            detectedPeerIP = nil
            isDDIMounted = false
            return
        }

        connectionHealth = .checking
        do {
            try await ensureMinimuxerReady()
            let mounted = (try? await Minimuxer.shared.core.isDDIMounted()) ?? false
            isDDIMounted = mounted
            hasActiveError = false
            if !isSimulating && !isWalkingRoute {
                let peer = detectedPeerIP ?? "VPN"
                statusMessage = mounted
                    ? "Pronto (\(activePairingLabel) • \(peer):\(activeServicePort) • \(networkTransportLabel) • DDI montato)"
                    : "Pronto (\(activePairingLabel) • \(peer):\(activeServicePort) • \(networkTransportLabel) • DDI auto)"
            }
        } catch {
            isDDIMounted = false
            let logURL = logErrorReport(context: "refreshConnectionStatus", error: error)
            if !isSimulating && !isWalkingRoute {
                statusMessage = "\(presentableError(error)) • Log salvato: \(logURL.lastPathComponent)"
            }
        }
    }

    func mountDDIManually() {
        guard hasAnyPairingFile, !isMountingDDI else { return }
        isMountingDDI = true
        statusMessage = "Download e montaggio Developer Disk Image (DDI)..."
        LocSPLogger.shared.log(.info, category: "DDI", "Avvio montaggio manuale DDI...")

        Task {
            defer { self.isMountingDDI = false }
            do {
                try await ensureMinimuxerReady()
                _ = try await Minimuxer.shared.core.mountDDI(docsPath: documentsURL.path)
                self.isDDIMounted = true
                self.hasActiveError = false
                self.statusMessage = "Developer Disk Image montato correttamente."
                LocSPLogger.shared.log(.info, category: "DDI", "Montaggio manuale DDI completato")
            } catch {
                let logURL = logErrorReport(context: "mountDDIManually", error: error)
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
                try await ensureMinimuxerReady()
                try Task.checkCancellation()
                try await Minimuxer.shared.core.setSimulatedLocation(latitude: lat, longitude: lon)
                self.isDDIMounted = true
                self.isSimulating = true
                self.hasActiveError = false
                self.currentSimulatedCoordinate = targetCoord
                self.statusMessage = String(format: "GPS attivo: %.5f, %.5f (%@)", lat, lon, self.networkTransportLabel)
                LocSPLogger.shared.log(.info, category: "GPS", String(format: "Posizione impostata con successo: %.6f, %.6f", lat, lon))
            } catch is CancellationError {
                return
            } catch {
                self.isSimulating = false
                let logURL = logErrorReport(
                    context: "startSimulation",
                    error: error,
                    targetCoordinate: targetCoord,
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
                try await ensureMinimuxerReady()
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
                try await ensureMinimuxerReady()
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
                    try await ensureMinimuxerReady()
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
        let portHint = " Su iOS la porta RemotePairing può cambiare da 49152: usa 'Cerca Porta Bonjour' nelle impostazioni o riavvia l'iPhone."
        let cellularHint = onCellular
            ? " Nota: su solo Dati Mobili iOS può disattivare remotepairingd finché il Wi-Fi non è acceso o usa Protocollo Automatico/Lockdown."
            : ""

        switch error {
        case .noVPN:
            return "LocalDevVPN / StosVPN non è attiva. Attiva la VPN locale e riprova."
        case .invalidVPN(let reason):
            return "Tunnel VPN non raggiungibile (\(reason)).\(portHint)\(cellularHint)"
        case .noDevice(let reason):
            return "Porta daemon iOS non raggiungibile sul tunnel (\(reason)). Usa modalità LocalDevVPN (non Server Remoto).\(portHint)\(cellularHint)"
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
