import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Minimuxer

struct PairingSettingsView: View {
    @ObservedObject var locationManager: LocationManager
    @Environment(\.dismiss) private var dismiss

    @State private var showingFileImporter = false
    @State private var draftTunnelMode: LocSPTunnelMode = .builtInVPN
    @State private var draftOverrideIP = ""
    @State private var draftRemoteIP = "10.7.0.2"
    @State private var draftRemotePairingPort = ""
    @State private var draftBuiltInDeviceIP = "10.7.0.2"
    @State private var draftBuiltInFakeIP = "10.7.0.1"
    @State private var draftBuiltInMask = "255.255.255.255"
    @State private var showBuiltInAdvancedIPs = false
    @State private var showDeleteConfirm = false
    @State private var showClearLogsConfirm = false
    @State private var selectedLogItem: IdentifiableLogURL?
    @State private var savedLogFiles: [URL] = []
    @State private var isExportingDiag = false
    @State private var wireGuardConfigURL: URL?

    var body: some View {
        NavigationStack {
            Form {
                statusSection
                connectionSection
                pairingFilesSection
                wirelessPairingSection
                ddiSection
                logsSection
                guideSection
            }
            .navigationTitle("Pairing & Tunnel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fine") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .onAppear {
                draftTunnelMode = locationManager.tunnelMode
                draftOverrideIP = locationManager.overridePeerIp
                draftRemoteIP = locationManager.remoteServerIp
                draftRemotePairingPort = locationManager.customRemotePairingPort > 0
                    ? String(locationManager.customRemotePairingPort)
                    : ""
                draftBuiltInDeviceIP = locationManager.builtInVPN.tunnelDeviceIP
                draftBuiltInFakeIP = locationManager.builtInVPN.tunnelFakeIP
                draftBuiltInMask = locationManager.builtInVPN.tunnelSubnetMask
                locationManager.refreshDDICacheStatus()
                wireGuardConfigURL = locationManager.exportWireGuardConfigFile()
                reloadLogFiles()
            }
            .sheet(isPresented: $showingFileImporter) {
                PairingDocumentPicker { url in
                    locationManager.savePairingFile(from: url)
                    reloadLogFiles()
                }
            }
            .sheet(item: $selectedLogItem) { item in
                LogViewerSheet(fileURL: item.url)
            }
            .confirmationDialog(
                "Rimuovere tutti i file di pairing salvati?",
                isPresented: $showDeleteConfirm,
                titleVisibility: .visible
            ) {
                Button("Rimuovi Pairing", role: .destructive) {
                    locationManager.deletePairingFiles()
                }
                Button("Annulla", role: .cancel) {}
            }
            .confirmationDialog(
                "Cancellare tutti i file di log salvati?",
                isPresented: $showClearLogsConfirm,
                titleVisibility: .visible
            ) {
                Button("Cancella Log", role: .destructive) {
                    locationManager.clearLogs()
                    reloadLogFiles()
                }
                Button("Annulla", role: .cancel) {}
            }
        }
    }

    private func reloadLogFiles() {
        savedLogFiles = LocSPLogger.shared.listLogFiles()
    }

    // MARK: - Sections

    private var statusSection: some View {
        Section("Stato Connessione") {
            HStack(spacing: 10) {
                statusDot
                VStack(alignment: .leading, spacing: 2) {
                    Text(healthTitle)
                        .font(.subheadline)
                        .fontWeight(.semibold)
                    if let subtitle = healthSubtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                Spacer()
                Button {
                    Task {
                        await locationManager.refreshConnectionStatus(autoStartTunnel: locationManager.tunnelMode == .builtInVPN)
                        reloadLogFiles()
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            HStack {
                Label("Rete Attiva", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.caption)
                Spacer()
                Text(locationManager.networkTransportLabel)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(.secondary)
            }

            if locationManager.isCellularOnlyWithoutWifi && !locationManager.connectionHealth.isReady {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Connessione su 4G/5G (stile LocationLab)", systemImage: "airplane.circle.fill")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundColor(.orange)
                    Text("1. Scarica prima il DDI Offline qui sotto (una sola volta).\n2. Con il tunnel (\(locationManager.tunnelMode.shortName)) attivo e Wi-Fi spento, attiva Modalità Aereo per 3 secondi restando su LocSP finché diventa verde.\n3. Disattiva Modalità Aereo: LocSP mantiene vivo il tunnel RSD su 4G/5G e monta automaticamente il DDI non appena torna la rete mobile.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 4)
            }
        }
    }

    private var pairingFilesSection: some View {
        Section {
            HStack {
                Label("RemotePairing (RPPairing)", systemImage: locationManager.hasRemotePairingFile ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(locationManager.hasRemotePairingFile ? .green : .secondary)
                Spacer()
                Text(locationManager.hasRemotePairingFile ? "Presente" : "Assente")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            HStack {
                Label("Lockdown (.mobiledevicepairing)", systemImage: locationManager.hasLockdownPairingFile ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(locationManager.hasLockdownPairingFile ? .green : .secondary)
                Spacer()
                Text(locationManager.hasLockdownPairingFile ? "Presente" : "Assente")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Button {
                showingFileImporter = true
            } label: {
                Label("Importa File di Pairing SideStore", systemImage: "doc.badge.plus")
                    .fontWeight(.semibold)
            }

            Picker("Protocollo Attivo", selection: Binding(
                get: { locationManager.preferredProtocol },
                set: { locationManager.setPreferredProtocol($0) }
            )) {
                ForEach(PreferredPairingProtocol.allCases) { proto in
                    Text(proto.displayName).tag(proto)
                }
            }

            if locationManager.hasAnyPairingFile {
                Button(role: .destructive) {
                    showDeleteConfirm = true
                } label: {
                    Label("Rimuovi File di Pairing", systemImage: "trash")
                }
            }
        } header: {
            Text("File di Pairing (Metodo SideStore)")
        } footer: {
            Text("Supporta sia il file RemotePairing (.rppairing / .plist) sia il file Lockdown (.mobiledevicepairing) generato con idevice_pair, iLoader o JitterbugPair per SideStore.")
        }
    }

    private var wirelessPairingSection: some View {
        Section {
            if locationManager.isWirelessPairingActive {
                if let pin = locationManager.wirelessPairingPin {
                    VStack(spacing: 6) {
                        Text("PIN Pairing Wireless")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text(pin)
                            .font(.system(.largeTitle, design: .monospaced))
                            .fontWeight(.bold)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }

                HStack {
                    ProgressView()
                        .padding(.trailing, 6)
                    Text(locationManager.wirelessPairingStatus)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Button(role: .destructive) {
                    locationManager.stopWirelessPairing()
                } label: {
                    Label("Annulla Pairing Wireless", systemImage: "xmark.circle")
                }
            } else {
                Button {
                    locationManager.startWirelessPairing()
                } label: {
                    Label("Avvia Pairing Wireless (SideStore)", systemImage: "wifi.circle")
                }

                if !locationManager.wirelessPairingStatus.isEmpty {
                    Text(locationManager.wirelessPairingStatus)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        } header: {
            Text("Pairing Wireless Senza PC")
        } footer: {
            Text("Richiede Wi-Fi attiva, Modalità Sviluppatore ON e permesso Rete Locale. Avvia lo stesso host Bonjour (_remotepairing-pairable-host._tcp) di SideStore per generare un file RemotePairing senza PC (se hai già i file di pairing importati sopra, non serve ripeterlo).")
        }
    }

    private var connectionSection: some View {
        Section {
            Picker("Modalità Tunnel", selection: $draftTunnelMode) {
                ForEach(LocSPTunnelMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .onChange(of: draftTunnelMode) { _, newMode in
                guard newMode != locationManager.tunnelMode else { return }
                let parsedPort = UInt16(draftRemotePairingPort.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
                locationManager.saveConnectionSettings(
                    tunnelMode: newMode,
                    overridePeerIp: draftOverrideIP,
                    remoteServerIp: draftRemoteIP,
                    customRemotePairingPort: parsedPort
                )
            }

            if draftTunnelMode == .builtInVPN {
                builtInTunnelControls
            } else if draftTunnelMode == .wireGuardEMProxy {
                wireGuardEMProxyControls
            } else if draftTunnelMode == .externalLocalVPN {
                TextField("Override Peer IP (opzionale, vuoto = auto)", text: $draftOverrideIP)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                if !draftOverrideIP.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        draftOverrideIP = ""
                        let parsedPort = UInt16(draftRemotePairingPort.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
                        locationManager.saveConnectionSettings(
                            tunnelMode: draftTunnelMode,
                            overridePeerIp: "",
                            remoteServerIp: draftRemoteIP,
                            customRemotePairingPort: parsedPort
                        )
                    } label: {
                        Label("Ripristina Override IP (Auto)", systemImage: "arrow.counterclockwise")
                            .font(.caption)
                    }
                }
            } else {
                TextField("IP Server Remoto (es. 10.7.0.2)", text: $draftRemoteIP)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
            }

            TextField("Porta RemotePairing (vuoto = auto Bonjour / 49152)", text: $draftRemotePairingPort)
                .keyboardType(.numberPad)
                .autocorrectionDisabled()

            Button {
                let parsedPort = UInt16(draftRemotePairingPort.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
                locationManager.saveConnectionSettings(
                    tunnelMode: draftTunnelMode,
                    overridePeerIp: draftOverrideIP,
                    remoteServerIp: draftRemoteIP,
                    customRemotePairingPort: parsedPort
                )
            } label: {
                Label("Salva e Verifica Connessione", systemImage: "checkmark.shield")
                    .fontWeight(.semibold)
            }

            Button {
                locationManager.scanBonjourRemotePairingPorts()
            } label: {
                HStack {
                    Label("Cerca Porta Bonjour (_remotepairing._tcp)", systemImage: "bonjour")
                    Spacer()
                    if locationManager.isScanningBonjour {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .disabled(locationManager.isScanningBonjour)

            if !locationManager.discoveredBonjourServices.isEmpty {
                ForEach(locationManager.discoveredBonjourServices) { svc in
                    Button {
                        draftRemotePairingPort = String(svc.port)
                        locationManager.saveConnectionSettings(
                            tunnelMode: draftTunnelMode,
                            overridePeerIp: draftOverrideIP,
                            remoteServerIp: draftRemoteIP,
                            customRemotePairingPort: svc.port
                        )
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(svc.name)
                                    .font(.caption)
                                    .fontWeight(.semibold)
                                    .foregroundColor(.primary)
                                if !svc.hostName.isEmpty {
                                    Text(svc.hostName)
                                        .font(.caption2.monospaced())
                                        .foregroundColor(.secondary)
                                }
                                if !svc.addresses.isEmpty {
                                    Text(svc.addresses.joined(separator: ", "))
                                        .font(.caption2.monospaced())
                                        .foregroundColor(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            Spacer()
                            Text(":\(svc.port)")
                                .font(.caption.monospaced())
                                .fontWeight(.bold)
                                .foregroundColor(.accentColor)
                        }
                    }
                }
            }
        } header: {
            Text("Tunnel VPN / Dati Mobili / Rete")
        } footer: {
            Text(connectionSectionFooter)
        }
    }

    @ViewBuilder
    private var builtInTunnelControls: some View {
        HStack(spacing: 10) {
            if locationManager.builtInVPN.status.isBusy {
                ProgressView()
                    .controlSize(.small)
            } else {
                Circle()
                    .fill(locationManager.builtInVPN.status.accentColor)
                    .frame(width: 10, height: 10)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(locationManager.builtInVPN.status.displayTitle)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                Text("Device \(locationManager.builtInVPN.tunnelDeviceIP) → Peer \(locationManager.builtInVPN.tunnelFakeIP)")
                    .font(.caption2.monospaced())
                    .foregroundColor(.secondary)
            }

            Spacer()

            if locationManager.builtInVPN.isTunnelExtensionEmbedded {
                Button {
                    locationManager.toggleBuiltInTunnel()
                } label: {
                    Text(locationManager.builtInVPN.status.isConnected ? "Disconnetti" : "Connetti")
                        .font(.caption)
                        .fontWeight(.semibold)
                }
                .buttonStyle(.borderedProminent)
                .tint(locationManager.builtInVPN.status.isConnected ? .red : .green)
                .controlSize(.small)
                .disabled(locationManager.builtInVPN.status.isBusy)
            }
        }

        if let warningMessage = builtInVPNWarningMessage {
            VStack(alignment: .leading, spacing: 8) {
                Text(warningMessage)
                    .font(.caption)
                    .foregroundColor(.orange)

                Button {
                    locationManager.switchToWireGuardEMProxy()
                    draftTunnelMode = .wireGuardEMProxy
                } label: {
                    Label("Passa a WireGuard + EMProxy (Apple ID gratuito)", systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption)
                        .fontWeight(.semibold)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(.vertical, 4)
        }

        if locationManager.builtInVPN.isTunnelExtensionEmbedded {
            let audit = locationManager.builtInVPN.signingAudit
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: audit.isAuthorizedForPacketTunnel || !audit.hasAppProfileFile ? "checkmark.seal.fill" : "exclamationmark.shield.fill")
                        .foregroundColor(audit.isAuthorizedForPacketTunnel || !audit.hasAppProfileFile ? .green : .orange)
                        .font(.caption)
                    Text(audit.isAuthorizedForPacketTunnel
                         ? "Profilo firmato con packet-tunnel-provider OK"
                         : (!audit.hasAppProfileFile
                            ? "Build senza profilo mobileprovision (TrollStore)"
                            : "Profilo di firma privo di packet-tunnel-provider"))
                        .font(.caption2)
                        .fontWeight(.semibold)
                }
                Text("App: \(audit.appBundleId)\nAppEx: \(audit.extensionBundleId)\nTeam: \(audit.appTeamId ?? "-") • App NE: \(audit.appProfileNetworkExtensionValues.isEmpty ? "nessuno" : audit.appProfileNetworkExtensionValues.joined(separator: ","))")
                    .font(.caption2.monospaced())
                    .foregroundColor(.secondary)
            }
            .padding(.vertical, 2)

            DisclosureGroup("Impostazioni IP Tunnel Integrato", isExpanded: $showBuiltInAdvancedIPs) {
                TextField("Device IP (default 10.7.0.2)", text: $draftBuiltInDeviceIP)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                TextField("Peer IP (default 10.7.0.1)", text: $draftBuiltInFakeIP)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                TextField("Subnet Mask (default 255.255.255.255)", text: $draftBuiltInMask)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()

                Button {
                    locationManager.updateBuiltInTunnelIPs(
                        deviceIP: draftBuiltInDeviceIP,
                        fakeIP: draftBuiltInFakeIP,
                        subnetMask: draftBuiltInMask
                    )
                } label: {
                    Label("Applica IP Tunnel Integrato", systemImage: "checkmark.circle")
                        .font(.caption)
                        .fontWeight(.semibold)
                }

                Button(role: .destructive) {
                    Task {
                        await locationManager.builtInVPN.resetProfile()
                    }
                } label: {
                    Label("Ripristina Profilo VPN di Sistema", systemImage: "trash")
                        .font(.caption)
                }
            }
            .font(.caption)
        }
    }

    @ViewBuilder
    private var wireGuardEMProxyControls: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(locationManager.isEMProxyRunning ? .green : .orange)
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text("EMProxy Server (WireGuard)")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                Text(locationManager.isWireGuardEMProxyLoopbackVerified
                     ? "Handshake WireGuard OK • 10.7.0.1 attivo"
                     : (locationManager.isEMProxyRunning
                        ? "In ascolto su 127.0.0.1:51820 • Peer 10.7.0.1"
                        : "Avvio EMProxy in corso..."))
                    .font(.caption2.monospaced())
                    .foregroundColor(locationManager.isWireGuardEMProxyLoopbackVerified ? .green : .secondary)
            }
        }

        Button {
            locationManager.manualRestartEMProxyAndReconnect()
        } label: {
            Label("Riavvia EMProxy e Handshake WireGuard", systemImage: "bolt.horizontal.circle.fill")
                .fontWeight(.semibold)
        }

        if let wgURL = wireGuardConfigURL {
            ShareLink(item: wgURL) {
                Label("Esporta Config WireGuard (LocSP_WireGuard.conf)", systemImage: "square.and.arrow.up")
            }
        }

        if locationManager.isLegacyWireGuardSubnetDetected {
            VStack(alignment: .leading, spacing: 4) {
                Label("Profilo WireGuard precedente rilevato (/24)", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(.orange)
                Text("Il tunnel WireGuard usa ancora Address 10.7.0.10/24. Riesporta LocSP_WireGuard.conf (aggiornato a 10.7.0.10/32 point-to-point) e reimportalo nell'app WireGuard per migliorare la stabilità nei cambi rete.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            .padding(.vertical, 2)
        }

        VStack(alignment: .leading, spacing: 4) {
            Text("Configurazione rapida WireGuard (funziona con Apple ID gratuito):")
                .font(.caption)
                .fontWeight(.semibold)
            Text("1. Esporta LocSP_WireGuard.conf e importalo nell'app ufficiale WireGuard (App Store).\n2. Attiva il tunnel nell'app WireGuard.\n3. Torna su LocSP: EMProxy esegue automaticamente l'handshake su 10.7.0.1 (nessun bisogno di LocalDevVPN).")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .padding(.vertical, 4)
    }

    private var builtInVPNWarningMessage: String? {
        switch locationManager.builtInVPN.status {
        case .unavailable(let msg), .error(let msg):
            return msg
        default:
            return locationManager.builtInVPN.lastError
        }
    }

    private var connectionSectionFooter: String {
        switch draftTunnelMode {
        case .builtInVPN:
            return "Crea un tunnel loopback locale integrato identico a LocalDevVPN (nessuna app esterna richiesta). Richiede firma con certificato/Account Developer Apple (o TrollStore). Con Apple ID gratuito su SideStore usa la modalità WireGuard + EMProxy."
        case .wireGuardEMProxy:
            return "Usa il server EMProxy integrato (127.0.0.1:51820) insieme all'app gratuita WireGuard dall'App Store. Funziona al 100% anche con Apple ID gratuito su SideStore e forza automaticamente il peer 10.7.0.1 senza cercare LocalDevVPN."
        case .externalLocalVPN:
            return "Usa una VPN loopback esterna (LocalDevVPN / StosVPN). In LocalDevVPN imposta Tunnel IP 10.7.0.2/30 e Device IP 10.7.0.1/32, lasciando Override Peer IP vuoto."
        case .remoteServer:
            return "Connette LocSP direttamente a un indirizzo IP remoto specificato sopra."
        }
    }

    private var ddiSection: some View {
        Section {
            HStack {
                Label(
                    locationManager.isDDICachedOffline ? "Cache DDI offline pronta (~20 MB)" : "DDI non ancora in cache offline",
                    systemImage: locationManager.isDDICachedOffline ? "checkmark.icloud.fill" : "icloud.and.arrow.down"
                )
                .font(.caption)
                .foregroundColor(locationManager.isDDICachedOffline ? .green : .secondary)
                Spacer()
                if locationManager.isDownloadingDDI {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            Button {
                locationManager.preDownloadDDIFiles()
            } label: {
                Label(
                    locationManager.isDDICachedOffline ? "Verifica / Aggiorna Cache DDI" : "Scarica DDI Offline (Wi-Fi / 4G-5G)",
                    systemImage: "arrow.down.to.line.circle"
                )
            }
            .disabled(locationManager.isDownloadingDDI)

            HStack {
                Label(
                    locationManager.isDDIMounted ? "Developer Disk Image montato" : "Developer Disk Image non montato",
                    systemImage: locationManager.isDDIMounted ? "externaldrive.fill.badge.checkmark" : "externaldrive"
                )
                .foregroundColor(locationManager.isDDIMounted ? .green : .orange)
                Spacer()
                if locationManager.isMountingDDI {
                    ProgressView()
                }
            }

            Button {
                locationManager.mountDDIManually()
            } label: {
                Label("Monta Developer Disk Image ora", systemImage: "arrow.down.circle")
            }
            .disabled(!locationManager.hasAnyPairingFile || locationManager.isMountingDDI)
        } header: {
            Text("Developer Disk Image (iOS 17+)")
        } footer: {
            Text("Puoi scaricare i file DDI (Image.dmg, trustcache, BuildManifest) anche prima di collegare la VPN: restano in cache offline così il montaggio funziona subito anche dopo il passaggio in Modalità Aereo su 4G/5G.")
        }
    }

    private var logsSection: some View {
        Section {
            if let lastErrURL = locationManager.lastErrorLogURL,
               FileManager.default.fileExists(atPath: lastErrURL.path) {
                Button {
                    selectedLogItem = IdentifiableLogURL(url: lastErrURL)
                } label: {
                    Label("Apri Ultimo Log Errore", systemImage: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                        .fontWeight(.semibold)
                }

                ShareLink(item: lastErrURL) {
                    Label("Condividi Ultimo Log Errore", systemImage: "square.and.arrow.up")
                }
            }

            Button {
                guard !isExportingDiag else { return }
                isExportingDiag = true
                Task {
                    let url = await locationManager.exportDiagnosticLogAsync()
                    isExportingDiag = false
                    reloadLogFiles()
                    selectedLogItem = IdentifiableLogURL(url: url)
                }
            } label: {
                HStack {
                    Label("Crea e Apri Snapshot Diagnostico", systemImage: "doc.text.magnifyingglass")
                    Spacer()
                    if isExportingDiag {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .disabled(isExportingDiag)

            if !savedLogFiles.isEmpty {
                ForEach(Array(savedLogFiles.prefix(8)), id: \.self) { url in
                    Button {
                        selectedLogItem = IdentifiableLogURL(url: url)
                    } label: {
                        HStack {
                            Image(systemName: url.lastPathComponent.hasPrefix("locsp_error_") ? "doc.badge.ellipsis" : "doc.text")
                                .foregroundColor(url.lastPathComponent.hasPrefix("locsp_error_") ? .red : .secondary)
                            Text(url.lastPathComponent)
                                .font(.caption.monospaced())
                                .foregroundColor(.primary)
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                }

                Button(role: .destructive) {
                    showClearLogsConfirm = true
                } label: {
                    Label("Cancella Log Salvati", systemImage: "trash")
                }
            }
        } header: {
            Text("Log Errori e Diagnostica")
        } footer: {
            Text("In caso di errore LocSP salva automaticamente un report dettagliato (rete, interfacce VPN, stato pairing, trace Minimuxer e log nativi Rust idevice) in File → Su iPhone → LocSP → locsp_last_error.log (e nella cartella Logs/). Le chiavi private non vengono mai incluse.")
        }
    }

    private var guideSection: some View {
        Section("Requisiti Rapidi") {
            Label("1. Attiva Modalità Sviluppatore in Impostazioni → Privacy e sicurezza.", systemImage: "1.circle")
                .font(.caption)
            Label("2. Attiva il Tunnel Integrato LocSP (certificato/Developer) oppure WireGuard + EMProxy (Apple ID gratuito).", systemImage: "2.circle")
                .font(.caption)
            Label("3. Importa lo stesso file di pairing usato da SideStore.", systemImage: "3.circle")
                .font(.caption)
        }
    }

    // MARK: - Status Helpers

    @ViewBuilder
    private var statusDot: some View {
        switch locationManager.connectionHealth {
        case .noPairing:
            Circle().fill(.orange).frame(width: 10, height: 10)
        case .checking:
            ProgressView().controlSize(.small)
        case .ready:
            Circle().fill(.green).frame(width: 10, height: 10)
        case .warning:
            Circle().fill(.red).frame(width: 10, height: 10)
        }
    }

    private var healthTitle: String {
        switch locationManager.connectionHealth {
        case .noPairing:
            return "Pairing mancante"
        case .checking:
            return "Verifica Minimuxer..."
        case .ready(let proto, let peer):
            return "Connesso (\(proto) • \(peer))"
        case .warning:
            return "Connessione non pronta"
        }
    }

    private var healthSubtitle: String? {
        switch locationManager.connectionHealth {
        case .noPairing:
            return "Importa il pairing file di SideStore."
        case .checking:
            return "Ricerca tunnel \(locationManager.tunnelMode.shortName)..."
        case .ready:
            return locationManager.isDDIMounted ? "DDI montato • Pronto al GPS spoofing" : "DDI verrà montato automaticamente all'avvio"
        case .warning(let detail):
            return detail
        }
    }
}

struct IdentifiableLogURL: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

struct LogViewerSheet: View {
    let fileURL: URL
    @Environment(\.dismiss) private var dismiss
    @State private var logContent = ""
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView([.vertical, .horizontal]) {
                Text(logContent)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle(fileURL.lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Chiudi") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        UIPasteboard.general.string = logContent
                        copied = true
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    }
                    ShareLink(item: fileURL) {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
            }
            .onAppear {
                logContent = LocSPLogger.shared.readLog(at: fileURL)
            }
        }
    }
}

struct PairingDocumentPicker: UIViewControllerRepresentable {
    var onPick: (URL) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // Use .item so .mobiledevicepairing, .rppairing, and .plist are never grayed out in iOS Files
        let types: [UTType] = [.item, .data, .propertyList, .xml, .plainText]
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void

        init(onPick: @escaping (URL) -> Void) {
            self.onPick = onPick
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first {
                onPick(url)
            }
        }
    }
}
