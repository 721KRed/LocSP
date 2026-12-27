import Foundation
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
    var tunnelIfaceIp: String?
    var tunnelIfaceSubnetMask: String?
    var tunnelPeerIp: String?
    var tunnelPeerSubnetMask: String?
    var tunnelPeerReachable: Bool = false
    var overrideTunnelPeerReachable: Bool = false
    var remoteReachable: Bool = false

    init() {
        let savedMode = UserDefaults.standard.string(forKey: "LocSPConnectionMode")
        if savedMode == DeviceConnectionMode.remoteServer.rawValue {
            self.mode = .remoteServer
        } else {
            self.mode = .localVPN
        }
        // Match SideStore: empty override lets Minimuxer auto-discover the VPN peer IP.
        self.overridePeerIp = UserDefaults.standard.string(forKey: "TunnelOverridePeerIp") ?? ""
        self.remoteServerIp = UserDefaults.standard.string(forKey: "RemoteServerIp") ?? "10.7.0.1"
    }

    func updateConfig(mode: DeviceConnectionMode, overridePeerIp: String, remoteServerIp: String) {
        lock.withLock {
            self.mode = mode
            self.overridePeerIp = overridePeerIp.trimmingCharacters(in: .whitespacesAndNewlines)
            self.remoteServerIp = remoteServerIp.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        UserDefaults.standard.set(mode.rawValue, forKey: "LocSPConnectionMode")
        UserDefaults.standard.set(self.overridePeerIp, forKey: "TunnelOverridePeerIp")
        UserDefaults.standard.set(self.remoteServerIp, forKey: "RemoteServerIp")
    }

    func currentSettings() -> (mode: DeviceConnectionMode, overridePeerIp: String, remoteServerIp: String) {
        lock.withLock { (mode, overridePeerIp, remoteServerIp) }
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
            resolveServicePort: { servicePort in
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

    // Connection, Cellular & DDI status
    @Published var connectionHealth: ConnectionHealth = .noPairing
    @Published var connectionMode: DeviceConnectionMode
    @Published var overridePeerIp: String
    @Published var remoteServerIp: String
    @Published var detectedPeerIP: String?
    @Published var networkTransportLabel: String = "Rilevamento rete..."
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

        Minimuxer.shared.set(MinimuxerParams(backend: .idevice))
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
                        self.connectionHealth = .ready(protocolName: self.activePairingLabel, peerIP: peer)
                        self.hasActiveError = false
                        LocSPLogger.shared.log(.info, category: "Minimuxer", "Stato pronto: protocol=\(self.activePairingLabel), peer=\(peer), net=\(self.networkTransportLabel)")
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

    private func resolveSelectedPairingFile() -> (url: URL, protocolType: PairingProtocol)? {
        switch preferredProtocol {
        case .auto:
            // SideStore default on iOS 17+: prefer RemotePairing when available, fallback to Lockdown
            if hasRemotePairingFile {
                return (remotePairingFileURL, .rppairing)
            }
            if hasLockdownPairingFile {
                return (lockdownPairingFileURL, .lockdown)
            }
            return nil
        case .rppairing:
            return hasRemotePairingFile ? (remotePairingFileURL, .rppairing) : nil
        case .lockdown:
            return hasLockdownPairingFile ? (lockdownPairingFileURL, .lockdown) : nil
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
        return LocSPDiagnosticSnapshot(
            preferredProtocol: preferredProtocol.rawValue,
            activeProtocol: activeProtocol.rawValue,
            activeServicePort: Minimuxer.shared.gateway.servicePort,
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
            extraContext: extra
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

            // Normalize binary or XML plist into UTF-8 XML for SideStore's PairingFileParser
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

    func saveConnectionSettings(mode: DeviceConnectionMode, overridePeerIp: String, remoteServerIp: String) {
        self.connectionMode = mode
        self.overridePeerIp = overridePeerIp.trimmingCharacters(in: .whitespacesAndNewlines)
        self.remoteServerIp = remoteServerIp.trimmingCharacters(in: .whitespacesAndNewlines)
        bindingState.updateConfig(mode: mode, overridePeerIp: self.overridePeerIp, remoteServerIp: self.remoteServerIp)
        LocSPLogger.shared.log(
            .info,
            category: "Connection",
            "Impostazioni salvate: mode=\(mode.rawValue), override=\(self.overridePeerIp), remote=\(self.remoteServerIp)"
        )

        Task {
            await Minimuxer.shared.core.bindConnectionConfig(bindingState.makeBinding())
            await self.refreshConnectionStatus()
        }
    }

    // MARK: - SideStore Wireless Pairing

    func startWirelessPairing() {
        guard !isWirelessPairingActive else { return }
        isWirelessPairingActive = true
        wirelessPairingPin = nil
        wirelessPairingStatus = "Avvio servizio Bonjour per pairing wireless (stile SideStore)..."
        LocSPLogger.shared.log(.info, category: "WirelessPair", "Avvio wireless pairing Bonjour...")

        let wp = Minimuxer.shared.wirelessPair
        wp.onReadyToPair = { [weak self] serviceID, port in
            Task { @MainActor in
                guard let self else { return }
                self.wirelessPairingStatus = "In ascolto su porta \(port) (\(serviceID)). Avvia l'abbinamento dalle impostazioni di sistema."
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
        await refreshConnectionStatus()
    }

    private func ensureMinimuxerReady() async throws {
        updateNetworkTransportLabel()

        guard let selected = resolveSelectedPairingFile() else {
            throw LocSPError.invalidPairingFile("Nessun file di pairing disponibile per il protocollo selezionato (\(preferredProtocol.displayName)).")
        }

        guard let pairingContent = try? String(contentsOf: selected.url, encoding: .utf8),
              !pairingContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LocSPError.invalidPairingFile("Il file di pairing salvato è vuoto o illeggibile.")
        }

        LocSPLogger.shared.log(
            .info,
            category: "Minimuxer",
            "ensureMinimuxerReady(protocol=\(selected.protocolType.rawValue), net=\(Minimuxer.shared.network.networkSummary))"
        )

        await Minimuxer.shared.core.bindConnectionConfig(bindingState.makeBinding())

        if !minimuxerStarted || startedPairingProtocol != selected.protocolType {
            if minimuxerStarted {
                try? await Minimuxer.shared.core.stop()
                minimuxerStarted = false
            }
            do {
                try await Minimuxer.shared.core.start(
                    pairingFile: pairingContent,
                    mountPath: documentsURL.path,
                    preferred: selected.protocolType
                )
                minimuxerStarted = true
                startedPairingProtocol = selected.protocolType
                activeProtocol = Minimuxer.shared.core.pairingFileType
                LocSPLogger.shared.log(.info, category: "Minimuxer", "Minimuxer avviato con protocollo .\(activeProtocol.rawValue) porta \(Minimuxer.shared.gateway.servicePort)")
            } catch let mmError as MinimuxerError {
                throw LocSPError.minimuxerFailed(friendlyMinimuxerMessage(mmError))
            } catch {
                throw LocSPError.minimuxerFailed(error.localizedDescription)
            }
        }

        // Wait briefly for LocalDevVPN / StosVPN (on Wi-Fi or Cellular) to expose routes and answer TCP probes.
        var lastErrorObj: Error = LocSPError.minimuxerFailed("Minimuxer non risulta pronto.")
        var lastFailure = "Minimuxer non risulta pronto."
        for attempt in 0..<8 {
            await Minimuxer.shared.network.refreshEndpoint()
            updateNetworkTransportLabel()

            switch await Minimuxer.shared.core.isReady(withNetworkCheck: false, withDDIMountCheck: false) {
            case .success(true):
                let peer = bindingState.resolvedPeerIP() ?? "connesso"
                detectedPeerIP = bindingState.resolvedPeerIP()
                activeProtocol = Minimuxer.shared.core.pairingFileType
                connectionHealth = .ready(protocolName: activePairingLabel, peerIP: peer)
                hasActiveError = false
                LocSPLogger.shared.log(.info, category: "Minimuxer", "Pronto al tentativo \(attempt + 1): peer=\(peer), protocol=\(activePairingLabel), net=\(networkTransportLabel)")
                return
            case .success(false):
                lastFailure = "Minimuxer non risulta pronto."
                lastErrorObj = LocSPError.minimuxerFailed(lastFailure)
            case .failure(let error):
                lastFailure = friendlyMinimuxerMessage(error)
                lastErrorObj = error
            }

            if attempt < 7 {
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }

        connectionHealth = .warning(lastFailure)
        throw lastErrorObj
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
                    ? "Pronto (\(activePairingLabel) • \(peer) • \(networkTransportLabel) • DDI montato)"
                    : "Pronto (\(activePairingLabel) • \(peer) • \(networkTransportLabel) • DDI auto)"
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
        let cellularHint = onCellular
            ? " (Su dati mobili verifica che LocalDevVPN/StosVPN sia attiva; se serve imposta Override Peer IP = 10.7.0.1 nelle impostazioni)."
            : ""

        switch error {
        case .noVPN:
            return "LocalDevVPN / StosVPN non è attiva. Attiva la VPN locale e riprova.\(cellularHint)"
        case .invalidVPN(let reason):
            return "Tunnel VPN non raggiungibile (\(reason)). Riavvia LocalDevVPN.\(cellularHint)"
        case .noDevice(let reason):
            return "Dispositivo non raggiungibile sul tunnel locale (\(reason)).\(cellularHint)"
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
