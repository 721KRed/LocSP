import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Minimuxer

struct PairingSettingsView: View {
    @ObservedObject var locationManager: LocationManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var showingFileImporter = false
    @State private var draftTunnelMode: LocSPTunnelMode = .wireGuardEMProxy
    @State private var draftOverrideIP = ""
    @State private var draftRemoteIP = "10.7.0.2"
    @State private var draftRemotePairingPort = ""
    @State private var showDeleteConfirm = false
    @State private var showClearLogsConfirm = false
    @State private var selectedLogItem: IdentifiableLogURL?
    @State private var savedLogFiles: [URL] = []
    @State private var isExportingDiag = false
    @State private var wireGuardConfigURL: URL?
    @State private var clashMiConfigURL: URL?

    var body: some View {
        NavigationStack {
            ZStack {
                LiquidGlassBackground()

                ScrollView {
                    VStack(spacing: 16) {
                        statusCard
                        tunnelCard
                        pairingFilesCard
                        wirelessPairingCard
                        ddiCard
                        logsCard
                        guideCard
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                }
            }
            .navigationTitle("Pairing & Tunnel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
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
                locationManager.refreshDDICacheStatus()
                wireGuardConfigURL = locationManager.exportWireGuardConfigFile()
                clashMiConfigURL = locationManager.exportClashMiConfigFile()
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

    private func applyConnectionDraft(mode: LocSPTunnelMode? = nil) {
        let targetMode = mode ?? draftTunnelMode
        let parsedPort = UInt16(draftRemotePairingPort.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        locationManager.saveConnectionSettings(
            tunnelMode: targetMode,
            overridePeerIp: draftOverrideIP,
            remoteServerIp: draftRemoteIP,
            customRemotePairingPort: parsedPort
        )
        clashMiConfigURL = locationManager.exportClashMiConfigFile()
    }

    // MARK: - 1. Stato Connessione

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                LiquidGlassStatusOrb(
                    color: healthAccentColor,
                    isAnimating: isCheckingHealth,
                    size: 12
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(healthTitle)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                    if let subtitle = healthSubtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 6)

                Button {
                    Task {
                        await locationManager.refreshConnectionStatus()
                        reloadLogFiles()
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(LiquidGlassSecondaryButtonStyle(tint: healthAccentColor, cornerRadius: 12))
                .accessibilityLabel("Aggiorna stato connessione")
            }

            LiquidGlassDivider()

            HStack {
                Label("Rete Attiva", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                LiquidGlassBadgePill(
                    text: locationManager.networkTransportLabel,
                    tint: locationManager.connectionHealth.isReady ? .green : .blue
                )
            }

            if locationManager.isCellularOnlyWithoutWifi && !locationManager.connectionHealth.isReady {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Connessione su 4G/5G (Modalità Aereo)", systemImage: "airplane.circle.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.orange)
                    Text("1. Scarica prima il DDI Offline qui sotto (una sola volta).\n2. Con \(locationManager.tunnelMode.shortName) attivo e Wi-Fi spento, attiva Modalità Aereo per 3-5s restando su LocSP finché diventa verde.\n3. Disattiva Modalità Aereo: LocSP verifica il tunnel su 4G/5G e monta automaticamente il DDI.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.orange.opacity(colorScheme == .dark ? 0.14 : 0.10))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.35), lineWidth: 0.9)
                )
            }
        }
        .padding(16)
        .liquidGlassSurface(cornerRadius: 22, tint: healthCardTint, elevation: 14)
    }

    // MARK: - 2. Tunnel Loopback (Zero NetworkExtension)

    private var tunnelCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            LiquidGlassSectionHeader(
                title: "Tunnel VPN & Rete",
                subtitle: "Nessun entitlement NetworkExtension a pagamento richiesto",
                systemImage: "network.badge.shield.half.filled",
                tint: .cyan
            )

            VStack(spacing: 8) {
                ForEach(LocSPTunnelMode.allCases) { mode in
                    tunnelModeOptionRow(mode)
                }
            }

            LiquidGlassDivider()

            if draftTunnelMode == .wireGuardEMProxy {
                wireGuardEMProxyControls
            } else if draftTunnelMode == .clashMiLoopback {
                clashMiLoopbackControls
            } else if draftTunnelMode == .externalLocalVPN {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Override Peer IP (opzionale, vuoto = auto)", text: $draftOverrideIP)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                        .font(.subheadline)
                        .liquidGlassInput()

                    if !draftOverrideIP.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button {
                            draftOverrideIP = ""
                            applyConnectionDraft()
                        } label: {
                            Label("Ripristina Override IP (Auto)", systemImage: "arrow.counterclockwise")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(LiquidGlassSecondaryButtonStyle(cornerRadius: 11))
                    }
                }
            } else {
                TextField("IP Server Remoto (es. 10.7.0.2)", text: $draftRemoteIP)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                    .font(.subheadline)
                    .liquidGlassInput()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Porta RemotePairing (vuoto = auto Bonjour / 49152)")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField("Auto Bonjour / 49152", text: $draftRemotePairingPort)
                    .keyboardType(.numberPad)
                    .autocorrectionDisabled()
                    .font(.subheadline.monospaced())
                    .liquidGlassInput()
            }

            Button {
                applyConnectionDraft()
            } label: {
                Label("Salva e Verifica Connessione", systemImage: "checkmark.shield.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(LiquidGlassProminentButtonStyle(tint: .blue, cornerRadius: 14))

            Button {
                locationManager.scanBonjourRemotePairingPorts()
            } label: {
                HStack(spacing: 8) {
                    Label("Cerca Porta Bonjour (_remotepairing._tcp)", systemImage: "bonjour")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    if locationManager.isScanningBonjour {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .buttonStyle(LiquidGlassSecondaryButtonStyle(cornerRadius: 13))
            .disabled(locationManager.isScanningBonjour)

            if !locationManager.discoveredBonjourServices.isEmpty {
                VStack(spacing: 6) {
                    ForEach(locationManager.discoveredBonjourServices) { svc in
                        Button {
                            draftRemotePairingPort = String(svc.port)
                            applyConnectionDraft()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(svc.name)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    if !svc.hostName.isEmpty {
                                        Text(svc.hostName)
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                    }
                                    if !svc.addresses.isEmpty {
                                        Text(svc.addresses.joined(separator: ", "))
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                Spacer()
                                LiquidGlassBadgePill(text: ":\(svc.port)", tint: .cyan)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                        }
                        .buttonStyle(LiquidGlassSecondaryButtonStyle(cornerRadius: 12))
                    }
                }
            }

            Text(connectionSectionFooter)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .liquidGlassSurface(cornerRadius: 22, elevation: 14)
    }

    private func tunnelModeOptionRow(_ mode: LocSPTunnelMode) -> some View {
        let isSelected = (draftTunnelMode == mode)
        let accent = tunnelModeAccent(mode)

        return Button {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                draftTunnelMode = mode
            }
            if mode != locationManager.tunnelMode {
                applyConnectionDraft(mode: mode)
            }
        } label: {
            HStack(spacing: 11) {
                LiquidGlassIconBadge(
                    systemImage: tunnelModeIcon(mode),
                    tint: isSelected ? accent : Color.secondary,
                    size: 32
                )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(mode.displayName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                        if let badge = tunnelModeBadge(mode) {
                            LiquidGlassBadgePill(text: badge, tint: accent)
                        }
                    }
                    Text(tunnelModeSubtitle(mode))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 4)

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.body)
                    .foregroundStyle(isSelected ? accent : Color.secondary.opacity(0.6))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(
                        isSelected
                            ? accent.opacity(colorScheme == .dark ? 0.18 : 0.11)
                            : (colorScheme == .dark ? Color.white.opacity(0.04) : Color.white.opacity(0.40))
                    )
            }
            .overlay {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? accent.opacity(colorScheme == .dark ? 0.58 : 0.45)
                            : (colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06)),
                        lineWidth: isSelected ? 1.2 : 0.8
                    )
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var wireGuardEMProxyControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                LiquidGlassStatusOrb(
                    color: locationManager.isWireGuardEMProxyLoopbackVerified
                        ? .green
                        : (locationManager.isEMProxyRunning ? .cyan : .orange),
                    size: 10
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text("EMProxy Server (SideStore)")
                        .font(.caption.weight(.bold))
                    Text(
                        locationManager.isWireGuardEMProxyLoopbackVerified
                            ? "Handshake WireGuard OK • 10.7.0.1 attivo"
                            : (locationManager.isEMProxyRunning
                                ? "In ascolto su 127.0.0.1:51820 • Peer 10.7.0.1"
                                : "Avvio EMProxy in corso...")
                    )
                    .font(.caption2.monospaced())
                    .foregroundStyle(locationManager.isWireGuardEMProxyLoopbackVerified ? Color.green : Color.secondary)
                }
                Spacer()
            }

            Button {
                locationManager.manualRestartEMProxyAndReconnect()
            } label: {
                Label("Riavvia EMProxy e Handshake WireGuard", systemImage: "bolt.horizontal.circle.fill")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(LiquidGlassProminentButtonStyle(tint: .cyan, cornerRadius: 13))

            if let wgURL = wireGuardConfigURL {
                ShareLink(item: wgURL) {
                    Label("Esporta LocSP_WireGuard.conf (/32)", systemImage: "square.and.arrow.up")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(LiquidGlassSecondaryButtonStyle(tint: .blue, cornerRadius: 13))
            }

            if locationManager.isLegacyWireGuardSubnetDetected {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Profilo WireGuard /24 obsoleto rilevato", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.orange)
                    Text("Il profilo attuale usa Address 10.7.0.10/24. Riesporta LocSP_WireGuard.conf (aggiornato a 10.7.0.10/32 point-to-point) e reimportalo nell'app WireGuard per massima stabilità in Modalità Aereo.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.orange.opacity(colorScheme == .dark ? 0.14 : 0.10))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.35), lineWidth: 0.8)
                )
            }

            Text("1. Installa WireGuard (gratis su App Store) e importa LocSP_WireGuard.conf.\n2. Attiva il tunnel in WireGuard.\n3. Torna su LocSP: EMProxy esegue l'handshake su 10.7.0.1 e gestisce automaticamente cambi rete e Modalità Aereo.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(colorScheme == .dark ? Color.white.opacity(0.05) : Color.white.opacity(0.45))
        )
    }

    @ViewBuilder
    private var clashMiLoopbackControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                LiquidGlassStatusOrb(
                    color: locationManager.isClashMiLoopbackVerified ? .green : .indigo,
                    size: 10
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text("Clash Mi Loopback (StikDebug)")
                        .font(.caption.weight(.bold))
                    Text(
                        locationManager.isClashMiLoopbackVerified
                            ? "Loopback 10.7.0.1 verificato • Pronto"
                            : "Usa loopback-address: [10.7.0.1] nativo di Clash Mi"
                    )
                    .font(.caption2.monospaced())
                    .foregroundStyle(locationManager.isClashMiLoopbackVerified ? Color.green : Color.secondary)
                }
                Spacer()
            }

            if let cmURL = clashMiConfigURL {
                ShareLink(item: cmURL) {
                    Label("Esporta LocSP_ClashMi_loopback.yaml", systemImage: "square.and.arrow.up")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(LiquidGlassProminentButtonStyle(tint: .indigo, cornerRadius: 13))
            }

            Text("1. Installa Clash Mi (gratis su App Store).\n2. Esporta LocSP_ClashMi_loopback.yaml e importalo in Clash Mi.\n3. Attiva il tunnel in Clash Mi e torna su LocSP: nessun socket UDP in background, zero errori di firma NetworkExtension.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(colorScheme == .dark ? Color.white.opacity(0.05) : Color.white.opacity(0.45))
        )
    }

    // MARK: - 3. File di Pairing

    private var pairingFilesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            LiquidGlassSectionHeader(
                title: "File di Pairing (SideStore)",
                subtitle: "RemotePairing (.rppairing / .plist) o Lockdown (.mobiledevicepairing)",
                systemImage: "doc.text.fill",
                tint: .blue
            )

            VStack(spacing: 8) {
                HStack {
                    Label("RemotePairing (RPPairing)", systemImage: locationManager.hasRemotePairingFile ? "checkmark.circle.fill" : "circle")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(locationManager.hasRemotePairingFile ? Color.green : Color.secondary)
                    Spacer()
                    LiquidGlassBadgePill(
                        text: locationManager.hasRemotePairingFile ? "Presente" : "Assente",
                        tint: locationManager.hasRemotePairingFile ? Color.green : Color.secondary
                    )
                }

                LiquidGlassDivider()

                HStack {
                    Label("Lockdown (.mobiledevicepairing)", systemImage: locationManager.hasLockdownPairingFile ? "checkmark.circle.fill" : "circle")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(locationManager.hasLockdownPairingFile ? Color.green : Color.secondary)
                    Spacer()
                    LiquidGlassBadgePill(
                        text: locationManager.hasLockdownPairingFile ? "Presente" : "Assente",
                        tint: locationManager.hasLockdownPairingFile ? Color.green : Color.secondary
                    )
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.05) : Color.white.opacity(0.45))
            )

            Button {
                showingFileImporter = true
            } label: {
                Label("Importa File di Pairing SideStore", systemImage: "doc.badge.plus")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
            }
            .buttonStyle(LiquidGlassProminentButtonStyle(tint: .blue, cornerRadius: 14))

            VStack(alignment: .leading, spacing: 6) {
                Text("Protocollo Preferito")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                LiquidGlassSegmentedControl(
                    options: PreferredPairingProtocol.allCases,
                    selection: Binding(
                        get: { locationManager.preferredProtocol },
                        set: { locationManager.setPreferredProtocol($0) }
                    ),
                    label: { proto in
                        switch proto {
                        case .auto: return "Auto"
                        case .rppairing: return "RPPairing"
                        case .lockdown: return "Lockdown"
                        }
                    },
                    tint: .blue
                )
            }

            if locationManager.hasAnyPairingFile {
                Button {
                    showDeleteConfirm = true
                } label: {
                    Label("Rimuovi File di Pairing", systemImage: "trash")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(LiquidGlassSecondaryButtonStyle(tint: .red, cornerRadius: 13))
            }
        }
        .padding(16)
        .liquidGlassSurface(cornerRadius: 22, elevation: 14)
    }

    // MARK: - 4. Pairing Wireless

    private var wirelessPairingCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            LiquidGlassSectionHeader(
                title: "Pairing Wireless Senza PC",
                subtitle: "Host Bonjour _remotepairing-pairable-host._tcp (stile SideStore)",
                systemImage: "wifi.circle.fill",
                tint: .teal
            )

            if locationManager.isWirelessPairingActive {
                if let pin = locationManager.wirelessPairingPin {
                    VStack(spacing: 4) {
                        Text("PIN Pairing Wireless")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(pin)
                            .font(.system(.largeTitle, design: .monospaced).weight(.bold))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.teal.opacity(colorScheme == .dark ? 0.16 : 0.11))
                    )
                }

                HStack(spacing: 10) {
                    ProgressView()
                    Text(locationManager.wirelessPairingStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button {
                    locationManager.stopWirelessPairing()
                } label: {
                    Label("Annulla Pairing Wireless", systemImage: "xmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(LiquidGlassSecondaryButtonStyle(tint: .red, cornerRadius: 13))
            } else {
                Button {
                    locationManager.startWirelessPairing()
                } label: {
                    Label("Avvia Pairing Wireless (SideStore)", systemImage: "wifi.circle")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                }
                .buttonStyle(LiquidGlassSecondaryButtonStyle(tint: .teal, cornerRadius: 14))

                if !locationManager.wirelessPairingStatus.isEmpty {
                    Text(locationManager.wirelessPairingStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Text("Richiede Wi-Fi attiva, Modalità Sviluppatore ON e permesso Rete Locale. Se hai già importato il file di pairing sopra, non serve ripeterlo.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .liquidGlassSurface(cornerRadius: 22, elevation: 14)
    }

    // MARK: - 5. Developer Disk Image (iOS 17+)

    private var ddiCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            LiquidGlassSectionHeader(
                title: "Developer Disk Image (iOS 17+)",
                subtitle: "Cache offline e montaggio automatico su Wi-Fi o 4G/5G",
                systemImage: "externaldrive.fill",
                tint: locationManager.isDDIMounted ? .green : .orange
            )

            VStack(spacing: 8) {
                HStack {
                    Label(
                        locationManager.isDDICachedOffline ? "Cache DDI offline pronta (~20 MB)" : "DDI non ancora in cache offline",
                        systemImage: locationManager.isDDICachedOffline ? "checkmark.icloud.fill" : "icloud.and.arrow.down"
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(locationManager.isDDICachedOffline ? Color.green : Color.secondary)
                    Spacer()
                    if locationManager.isDownloadingDDI {
                        ProgressView().controlSize(.small)
                    }
                }

                LiquidGlassDivider()

                HStack {
                    Label(
                        locationManager.isDDIMounted ? "Developer Disk Image montato" : "Developer Disk Image non montato",
                        systemImage: locationManager.isDDIMounted ? "externaldrive.fill.badge.checkmark" : "externaldrive"
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(locationManager.isDDIMounted ? Color.green : Color.orange)
                    Spacer()
                    if locationManager.isMountingDDI {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.05) : Color.white.opacity(0.45))
            )

            HStack(spacing: 10) {
                Button {
                    locationManager.preDownloadDDIFiles()
                } label: {
                    Label(
                        locationManager.isDDICachedOffline ? "Aggiorna Cache" : "Scarica DDI",
                        systemImage: "arrow.down.to.line.circle"
                    )
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                }
                .buttonStyle(LiquidGlassSecondaryButtonStyle(tint: .blue, cornerRadius: 13))
                .disabled(locationManager.isDownloadingDDI)

                Button {
                    locationManager.mountDDIManually()
                } label: {
                    Label("Monta DDI", systemImage: "arrow.down.circle.fill")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(LiquidGlassProminentButtonStyle(tint: locationManager.isDDIMounted ? .green : .orange, cornerRadius: 13))
                .disabled(!locationManager.hasAnyPairingFile || locationManager.isMountingDDI)
            }

            Text("Scarica i file DDI (Image.dmg, trustcache, BuildManifest) prima di passare a 4G/5G: restano in cache offline così il montaggio parte subito dopo la Modalità Aereo.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .liquidGlassSurface(cornerRadius: 22, elevation: 14)
    }

    // MARK: - 6. Log Errori e Diagnostica

    private var logsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            LiquidGlassSectionHeader(
                title: "Log Errori e Diagnostica",
                subtitle: "File → Su iPhone → LocSP → locsp_last_error.log",
                systemImage: "doc.text.magnifyingglass",
                tint: locationManager.hasActiveError ? .orange : .purple
            )

            if let lastErrURL = locationManager.lastErrorLogURL,
               FileManager.default.fileExists(atPath: lastErrURL.path) {
                HStack(spacing: 10) {
                    Button {
                        selectedLogItem = IdentifiableLogURL(url: lastErrURL)
                    } label: {
                        Label("Ultimo Errore", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(LiquidGlassSecondaryButtonStyle(tint: .orange, cornerRadius: 13))

                    ShareLink(item: lastErrURL) {
                        Label("Condividi", systemImage: "square.and.arrow.up")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(LiquidGlassSecondaryButtonStyle(cornerRadius: 13))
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
                    Label("Crea e Apri Snapshot Diagnostico", systemImage: "waveform.path.ecg")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    if isExportingDiag {
                        ProgressView().controlSize(.small)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
            }
            .buttonStyle(LiquidGlassSecondaryButtonStyle(tint: .purple, cornerRadius: 13))
            .disabled(isExportingDiag)

            if !savedLogFiles.isEmpty {
                VStack(spacing: 6) {
                    ForEach(Array(savedLogFiles.prefix(8)), id: \.self) { url in
                        Button {
                            selectedLogItem = IdentifiableLogURL(url: url)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: url.lastPathComponent.hasPrefix("locsp_error_") ? "doc.badge.ellipsis" : "doc.text")
                                    .foregroundStyle(url.lastPathComponent.hasPrefix("locsp_error_") ? Color.red : Color.secondary)
                                Text(url.lastPathComponent)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                        }
                        .buttonStyle(LiquidGlassSecondaryButtonStyle(cornerRadius: 11))
                    }
                }

                Button {
                    showClearLogsConfirm = true
                } label: {
                    Label("Cancella Log Salvati", systemImage: "trash")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                }
                .buttonStyle(LiquidGlassSecondaryButtonStyle(tint: .red, cornerRadius: 12))
            }

            Text("Le chiavi private del file di pairing non vengono mai salvate nei log diagnostici.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .liquidGlassSurface(cornerRadius: 22, elevation: 14)
    }

    // MARK: - 7. Requisiti Rapidi

    private var guideCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            LiquidGlassSectionHeader(
                title: "Requisiti Rapidi",
                subtitle: "Compatibile al 100% con Apple ID gratuito e SideStore",
                systemImage: "sparkles",
                tint: .mint
            )

            guideRow(number: "1", text: "Attiva Modalità Sviluppatore in Impostazioni → Privacy e sicurezza.")
            guideRow(number: "2", text: "Scegli WireGuard + EMProxy (SideStore) oppure Clash Mi Loopback (StikDebug), esporta il profilo e attivalo nella rispettiva app App Store.")
            guideRow(number: "3", text: "Importa lo stesso file di pairing usato da SideStore (1 solo App ID slot, nessun NetworkExtension a pagamento).")
        }
        .padding(16)
        .liquidGlassSurface(cornerRadius: 22, elevation: 14)
    }

    private func guideRow(number: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(number)
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(
                    Circle().fill(
                        LinearGradient(colors: [.cyan, .blue], startPoint: .topLeading, endPoint: .bottomTrailing)
                    )
                )
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Helpers

    private var isCheckingHealth: Bool {
        if case .checking = locationManager.connectionHealth { return true }
        return false
    }

    private var healthAccentColor: Color {
        switch locationManager.connectionHealth {
        case .noPairing: return .orange
        case .checking: return .cyan
        case .ready: return .green
        case .warning: return .red
        }
    }

    private var healthCardTint: Color? {
        switch locationManager.connectionHealth {
        case .ready: return .green
        case .warning: return .red
        case .noPairing: return .orange
        case .checking: return .cyan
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

    private func tunnelModeIcon(_ mode: LocSPTunnelMode) -> String {
        switch mode {
        case .wireGuardEMProxy: return "bolt.shield.fill"
        case .clashMiLoopback: return "arrow.triangle.2.circlepath.circle.fill"
        case .externalLocalVPN: return "lock.shield.fill"
        case .remoteServer: return "server.rack"
        }
    }

    private func tunnelModeAccent(_ mode: LocSPTunnelMode) -> Color {
        switch mode {
        case .wireGuardEMProxy: return .cyan
        case .clashMiLoopback: return .indigo
        case .externalLocalVPN: return .blue
        case .remoteServer: return .purple
        }
    }

    private func tunnelModeBadge(_ mode: LocSPTunnelMode) -> String? {
        switch mode {
        case .wireGuardEMProxy: return "Apple ID Free"
        case .clashMiLoopback: return "Zero Socket"
        case .externalLocalVPN, .remoteServer: return nil
        }
    }

    private func tunnelModeSubtitle(_ mode: LocSPTunnelMode) -> String {
        switch mode {
        case .wireGuardEMProxy:
            return "Server EMProxy locale (127.0.0.1:51820) + app ufficiale WireGuard."
        case .clashMiLoopback:
            return "Profilo Mihomo loopback.yaml nativo (10.7.0.1) sull'app Clash Mi."
        case .externalLocalVPN:
            return "Usa StosVPN o LocalDevVPN già configurato sul dispositivo."
        case .remoteServer:
            return "Connessione diretta via IP verso un server remoto."
        }
    }

    private var connectionSectionFooter: String {
        switch draftTunnelMode {
        case .wireGuardEMProxy:
            return "Architettura SideStore 0.7+: usa il server EMProxy integrato (127.0.0.1:51820) con l'app gratuita WireGuard (App Store). Funziona su Apple ID gratuito con recupero automatico dopo Modalità Aereo e cambi rete."
        case .clashMiLoopback:
            return "Architettura StikDebug: genera LocSP_ClashMi_loopback.yaml con loopback-address 10.7.0.1 gestito direttamente dall'app gratuita Clash Mi (App Store), senza socket UDP in background né NetworkExtension in LocSP."
        case .externalLocalVPN:
            return "Usa una VPN loopback esterna (StosVPN / LocalDevVPN). Imposta Tunnel IP 10.7.0.2/30 e Device IP 10.7.0.1/32 lasciando Override Peer IP vuoto."
        case .remoteServer:
            return "Connette LocSP direttamente all'indirizzo IP remoto specificato sopra."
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
            ZStack {
                LiquidGlassBackground()

                ScrollView([.vertical, .horizontal]) {
                    Text(logContent)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .liquidGlassSurface(cornerRadius: 18, elevation: 10)
                        .padding(14)
                }
            }
            .navigationTitle(fileURL.lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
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
