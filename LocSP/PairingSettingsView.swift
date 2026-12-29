import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Minimuxer

struct PairingSettingsView: View {
    @ObservedObject var locationManager: LocationManager
    @Environment(\.dismiss) private var dismiss

    @State private var showingFileImporter = false
    @State private var draftTunnelMode: LocSPTunnelMode = .clashMiLoopback
    @State private var draftOverrideIP = ""
    @State private var draftRemoteIP = "10.7.0.2"
    @State private var draftRemotePairingPort = ""
    @State private var showDeleteConfirm = false
    @State private var showClearLogsConfirm = false
    @State private var selectedLogItem: IdentifiableLogURL?
    @State private var savedLogFiles: [URL] = []
    @State private var isExportingDiag = false
    @State private var clashMiConfigURL: URL?

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 22) {
                    statusSection
                    tunnelSection
                    pairingFilesSection
                    wirelessPairingSection
                    ddiSection
                    logsSection
                    guideSection
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .scrollContentBackground(.hidden)
            .background { IOSLiquidGlassSheetVeil() }
            .navigationTitle("Impostazioni")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.primary)
                            .frame(width: 30, height: 30)
                            .iosLiquidGlassCircle(level: .groupedCard)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Chiudi impostazioni")
                }
            }
            .onAppear {
                let current = locationManager.tunnelMode
                draftTunnelMode = LocSPTunnelMode.visibleCases.contains(current) ? current : .clashMiLoopback
                draftOverrideIP = locationManager.overridePeerIp
                draftRemoteIP = locationManager.remoteServerIp
                draftRemotePairingPort = locationManager.customRemotePairingPort > 0
                    ? String(locationManager.customRemotePairingPort)
                    : ""
                locationManager.refreshDDICacheStatus()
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
                    .presentationBackground(.ultraThinMaterial)
                    .presentationCornerRadius(32)
                    .presentationDragIndicator(.visible)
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

    private var statusSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            IOSLiquidGlassSectionLabel(title: "Stato Connessione")

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    IOSLiquidGlassStatusDot(
                        color: healthAccentColor,
                        isAnimating: isCheckingHealth,
                        size: 11
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(healthTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        if let subtitle = healthSubtitle {
                            Text(subtitle)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    Spacer(minLength: 8)

                    Button {
                        Task {
                            await locationManager.refreshConnectionStatus()
                            reloadLogFiles()
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 34, height: 34)
                    }
                    .buttonStyle(IOSLiquidGlassSecondaryButtonStyle(tint: .blue))
                    .accessibilityLabel("Aggiorna stato connessione")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)

                IOSLiquidGlassRowDivider(leadingInset: 16)

                HStack(spacing: 12) {
                    IOSLiquidGlassSettingsIcon(
                        systemImage: "antenna.radiowaves.left.and.right",
                        tint: .blue
                    )
                    Text("Rete Attiva")
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                    Spacer()
                    IOSLiquidGlassPillBadge(
                        text: locationManager.networkTransportLabel,
                        tint: locationManager.connectionHealth.isReady ? .green : .blue
                    )
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                if locationManager.isCellularOnlyWithoutWifi && !locationManager.connectionHealth.isReady {
                    IOSLiquidGlassRowDivider(leadingInset: 16)

                    VStack(alignment: .leading, spacing: 6) {
                        Label("Connessione su 4G/5G (Modalità Aereo)", systemImage: "airplane.circle.fill")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.orange)
                        Text("1. Scarica prima il DDI Offline qui sotto (una sola volta).\n2. Con \(locationManager.tunnelMode.shortName) attivo e Wi-Fi spento, attiva Modalità Aereo per 3–5 s restando su LocSP finché diventa verde.\n3. Disattiva Modalità Aereo: LocSP mantiene il tunnel su 4G/5G e monta automaticamente il DDI.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity)
            .iosLiquidGlass(cornerRadius: 26, level: .groupedCard)
        }
    }

    // MARK: - 2. Tunnel Loopback (Clash Mi predefinito, WireGuard nascosto)

    private var tunnelSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            IOSLiquidGlassSectionLabel(title: "Tunnel Loopback")

            VStack(spacing: 0) {
                ForEach(Array(LocSPTunnelMode.visibleCases.enumerated()), id: \.element.id) { idx, mode in
                    tunnelModeRow(mode)
                    if idx + 1 < LocSPTunnelMode.visibleCases.count {
                        IOSLiquidGlassRowDivider(leadingInset: 58)
                    }
                }

                IOSLiquidGlassRowDivider(leadingInset: 16)

                VStack(alignment: .leading, spacing: 12) {
                    if draftTunnelMode == .clashMiLoopback {
                        clashMiLoopbackControls
                    } else if draftTunnelMode == .externalLocalVPN {
                        VStack(alignment: .leading, spacing: 8) {
                            TextField("Override Peer IP (opzionale, vuoto = auto)", text: $draftOverrideIP)
                                .keyboardType(.numbersAndPunctuation)
                                .autocorrectionDisabled()
                                .font(.subheadline)
                                .iosLiquidGlassInput()

                            if !draftOverrideIP.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Button {
                                    draftOverrideIP = ""
                                    applyConnectionDraft()
                                } label: {
                                    Label("Ripristina Override IP (Auto)", systemImage: "arrow.counterclockwise")
                                        .font(.footnote.weight(.semibold))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                }
                                .buttonStyle(IOSLiquidGlassSecondaryButtonStyle())
                            }
                        }
                    } else {
                        TextField("IP Server Remoto (es. 10.7.0.2)", text: $draftRemoteIP)
                            .keyboardType(.numbersAndPunctuation)
                            .autocorrectionDisabled()
                            .font(.subheadline)
                            .iosLiquidGlassInput()
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Porta RemotePairing (vuoto = auto Bonjour / 49152)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Auto Bonjour / 49152", text: $draftRemotePairingPort)
                            .keyboardType(.numberPad)
                            .autocorrectionDisabled()
                            .font(.subheadline.monospaced())
                            .iosLiquidGlassInput()
                    }

                    Button {
                        applyConnectionDraft()
                    } label: {
                        Label("Salva e Verifica Connessione", systemImage: "checkmark.shield.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                    }
                    .buttonStyle(IOSLiquidGlassPrimaryButtonStyle(tint: .blue))

                    Button {
                        locationManager.scanBonjourRemotePairingPorts()
                    } label: {
                        HStack(spacing: 8) {
                            Label("Cerca Porta Bonjour (_remotepairing._tcp)", systemImage: "bonjour")
                                .font(.footnote.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            Spacer(minLength: 4)
                            if locationManager.isScanningBonjour {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                        .padding(.horizontal, 16)
                        .frame(height: 42)
                    }
                    .buttonStyle(IOSLiquidGlassSecondaryButtonStyle())
                    .disabled(locationManager.isScanningBonjour)

                    if !locationManager.discoveredBonjourServices.isEmpty {
                        VStack(spacing: 8) {
                            ForEach(locationManager.discoveredBonjourServices) { svc in
                                Button {
                                    draftRemotePairingPort = String(svc.port)
                                    applyConnectionDraft()
                                } label: {
                                    HStack(spacing: 10) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(svc.name)
                                                .font(.footnote.weight(.semibold))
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
                                        IOSLiquidGlassPillBadge(text: ":\(svc.port)", tint: .blue)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 10)
                                    .iosLiquidGlass(cornerRadius: 14, level: .inset)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(16)
            }
            .frame(maxWidth: .infinity)
            .iosLiquidGlass(cornerRadius: 26, level: .groupedCard)

            IOSLiquidGlassSectionFooter(text: connectionSectionFooter)
        }
    }

    private func tunnelModeRow(_ mode: LocSPTunnelMode) -> some View {
        let isSelected = (draftTunnelMode == mode)
        let accent = tunnelModeAccent(mode)

        return Button {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                draftTunnelMode = mode
            }
            if mode != locationManager.tunnelMode {
                applyConnectionDraft(mode: mode)
            }
        } label: {
            HStack(spacing: 12) {
                IOSLiquidGlassSettingsIcon(
                    systemImage: tunnelModeIcon(mode),
                    tint: accent
                )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(mode.displayName)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.9)
                        if mode == .clashMiLoopback {
                            IOSLiquidGlassPillBadge(text: "Consigliato", tint: .indigo)
                        }
                    }
                    Text(tunnelModeSubtitle(mode))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 6)

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? accent : Color.secondary.opacity(0.45))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var clashMiLoopbackControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                IOSLiquidGlassStatusDot(
                    color: locationManager.isClashMiLoopbackVerified ? .green : .indigo,
                    size: 9
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text("Loopback Clash Mi (10.7.0.1)")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(
                        locationManager.isClashMiLoopbackVerified
                            ? "Loopback verificato • Pronto"
                            : "Profilo loopback-address nativo di Clash Mi"
                    )
                    .font(.caption)
                    .foregroundStyle(locationManager.isClashMiLoopbackVerified ? Color.green : Color.secondary)
                }
                Spacer()
            }

            if let cmURL = clashMiConfigURL {
                ShareLink(item: cmURL) {
                    Label("Esporta LocSP_ClashMi_loopback.yaml", systemImage: "square.and.arrow.up")
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                }
                .buttonStyle(IOSLiquidGlassPrimaryButtonStyle(tint: .indigo))
            }

            Text("1. Installa Clash Mi (gratis su App Store).\n2. Esporta LocSP_ClashMi_loopback.yaml e importalo in Clash Mi.\n3. Attiva il tunnel in Clash Mi e torna su LocSP.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .iosLiquidGlass(cornerRadius: 18, level: .inset)
    }

    // MARK: - 3. File di Pairing (SideStore)

    private var pairingFilesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            IOSLiquidGlassSectionLabel(title: "Pairing SideStore")

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    IOSLiquidGlassSettingsIcon(
                        systemImage: "doc.text.fill",
                        tint: locationManager.hasRemotePairingFile ? .green : .gray
                    )
                    Text("RemotePairing (.rppairing)")
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                    Spacer()
                    IOSLiquidGlassPillBadge(
                        text: locationManager.hasRemotePairingFile ? "Presente" : "Assente",
                        tint: locationManager.hasRemotePairingFile ? .green : .secondary
                    )
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                IOSLiquidGlassRowDivider(leadingInset: 58)

                HStack(spacing: 12) {
                    IOSLiquidGlassSettingsIcon(
                        systemImage: "key.fill",
                        tint: locationManager.hasLockdownPairingFile ? .green : .gray
                    )
                    Text("Lockdown (.mobiledevicepairing)")
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer()
                    IOSLiquidGlassPillBadge(
                        text: locationManager.hasLockdownPairingFile ? "Presente" : "Assente",
                        tint: locationManager.hasLockdownPairingFile ? .green : .secondary
                    )
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                IOSLiquidGlassRowDivider(leadingInset: 16)

                VStack(alignment: .leading, spacing: 12) {
                    Button {
                        showingFileImporter = true
                    } label: {
                        Label("Importa File di Pairing", systemImage: "doc.badge.plus")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                    }
                    .buttonStyle(IOSLiquidGlassPrimaryButtonStyle(tint: .blue))

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Protocollo Preferito")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        IOSLiquidGlassSegmentedControl(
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
                            }
                        )
                    }

                    if locationManager.hasAnyPairingFile {
                        Button {
                            showDeleteConfirm = true
                        } label: {
                            Label("Rimuovi File di Pairing", systemImage: "trash")
                                .font(.footnote.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .frame(height: 40)
                        }
                        .buttonStyle(IOSLiquidGlassSecondaryButtonStyle(tint: .red))
                    }
                }
                .padding(16)
            }
            .frame(maxWidth: .infinity)
            .iosLiquidGlass(cornerRadius: 26, level: .groupedCard)

            IOSLiquidGlassSectionFooter(
                text: "Supporta sia file RemotePairing (.rppairing / .plist) sia file Lockdown (.mobiledevicepairing) generati con idevice_pair, iLoader o JitterbugPair per SideStore."
            )
        }
    }

    // MARK: - 4. Pairing Wireless Senza PC

    private var wirelessPairingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            IOSLiquidGlassSectionLabel(title: "Pairing Wireless")

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    IOSLiquidGlassSettingsIcon(systemImage: "wifi", tint: .teal)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Pairing Senza PC")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        Text("Host Bonjour stile SideStore")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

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
                        .iosLiquidGlass(cornerRadius: 16, level: .inset, tint: .teal)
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
                            .font(.footnote.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 42)
                    }
                    .buttonStyle(IOSLiquidGlassSecondaryButtonStyle(tint: .red))
                } else {
                    Button {
                        locationManager.startWirelessPairing()
                    } label: {
                        Label("Avvia Pairing Wireless", systemImage: "wifi.circle")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                    }
                    .buttonStyle(IOSLiquidGlassSecondaryButtonStyle(tint: .teal))

                    if !locationManager.wirelessPairingStatus.isEmpty {
                        Text(locationManager.wirelessPairingStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .iosLiquidGlass(cornerRadius: 26, level: .groupedCard)

            IOSLiquidGlassSectionFooter(
                text: "Richiede Wi-Fi attiva, Modalità Sviluppatore ON e permesso Rete Locale. Se hai già importato il file di pairing sopra, non serve ripeterlo."
            )
        }
    }

    // MARK: - 5. Developer Disk Image (iOS 17+)

    private var ddiSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            IOSLiquidGlassSectionLabel(title: "Developer Disk Image")

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    IOSLiquidGlassSettingsIcon(
                        systemImage: locationManager.isDDICachedOffline ? "checkmark.icloud.fill" : "icloud.and.arrow.down.fill",
                        tint: locationManager.isDDICachedOffline ? .green : .blue
                    )
                    Text(locationManager.isDDICachedOffline ? "Cache offline pronta (~20 MB)" : "Cache offline assente")
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                    Spacer()
                    if locationManager.isDownloadingDDI {
                        ProgressView().controlSize(.small)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                IOSLiquidGlassRowDivider(leadingInset: 58)

                HStack(spacing: 12) {
                    IOSLiquidGlassSettingsIcon(
                        systemImage: locationManager.isDDIMounted ? "externaldrive.fill.badge.checkmark" : "externaldrive.fill",
                        tint: locationManager.isDDIMounted ? .green : .orange
                    )
                    Text(locationManager.isDDIMounted ? "DDI montato" : "DDI non montato")
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                    Spacer()
                    if locationManager.isMountingDDI {
                        ProgressView().controlSize(.small)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                IOSLiquidGlassRowDivider(leadingInset: 16)

                HStack(spacing: 10) {
                    Button {
                        locationManager.preDownloadDDIFiles()
                    } label: {
                        Label(
                            locationManager.isDDICachedOffline ? "Aggiorna" : "Scarica DDI",
                            systemImage: "arrow.down.to.line"
                        )
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                    }
                    .buttonStyle(IOSLiquidGlassSecondaryButtonStyle(tint: .blue))
                    .disabled(locationManager.isDownloadingDDI)

                    Button {
                        locationManager.mountDDIManually()
                    } label: {
                        Label("Monta DDI", systemImage: "arrow.down.circle.fill")
                            .font(.footnote.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 42)
                    }
                    .buttonStyle(IOSLiquidGlassPrimaryButtonStyle(tint: locationManager.isDDIMounted ? .green : .orange))
                    .disabled(!locationManager.hasAnyPairingFile || locationManager.isMountingDDI)
                }
                .padding(16)
            }
            .frame(maxWidth: .infinity)
            .iosLiquidGlass(cornerRadius: 26, level: .groupedCard)

            IOSLiquidGlassSectionFooter(
                text: "Scarica i file DDI prima di usare i dati mobili 4G/5G: restano in cache offline così il montaggio parte subito dopo la Modalità Aereo."
            )
        }
    }

    // MARK: - 6. Diagnostica e Log

    private var logsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            IOSLiquidGlassSectionLabel(title: "Diagnostica e Log")

            VStack(spacing: 0) {
                VStack(spacing: 10) {
                    if let lastErrURL = locationManager.lastErrorLogURL,
                       FileManager.default.fileExists(atPath: lastErrURL.path) {
                        HStack(spacing: 10) {
                            Button {
                                selectedLogItem = IdentifiableLogURL(url: lastErrURL)
                            } label: {
                                Label("Ultimo Errore", systemImage: "exclamationmark.triangle.fill")
                                    .font(.footnote.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 40)
                            }
                            .buttonStyle(IOSLiquidGlassSecondaryButtonStyle(tint: .orange))

                            ShareLink(item: lastErrURL) {
                                Label("Condividi", systemImage: "square.and.arrow.up")
                                    .font(.footnote.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 40)
                            }
                            .buttonStyle(IOSLiquidGlassSecondaryButtonStyle())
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
                            Label("Crea Snapshot Diagnostico", systemImage: "waveform.path.ecg")
                                .font(.footnote.weight(.semibold))
                            Spacer()
                            if isExportingDiag {
                                ProgressView().controlSize(.small)
                            }
                        }
                        .padding(.horizontal, 16)
                        .frame(height: 42)
                    }
                    .buttonStyle(IOSLiquidGlassSecondaryButtonStyle(tint: .purple))
                    .disabled(isExportingDiag)
                }
                .padding(16)

                if !savedLogFiles.isEmpty {
                    IOSLiquidGlassRowDivider(leadingInset: 16)

                    ForEach(Array(savedLogFiles.prefix(8).enumerated()), id: \.element) { idx, url in
                        Button {
                            selectedLogItem = IdentifiableLogURL(url: url)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: url.lastPathComponent.hasPrefix("locsp_error_") ? "doc.badge.ellipsis" : "doc.text")
                                    .font(.subheadline)
                                    .foregroundStyle(url.lastPathComponent.hasPrefix("locsp_error_") ? Color.red : Color.secondary)
                                Text(url.lastPathComponent)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if idx + 1 < min(savedLogFiles.count, 8) {
                            IOSLiquidGlassRowDivider(leadingInset: 42)
                        }
                    }

                    IOSLiquidGlassRowDivider(leadingInset: 16)

                    Button {
                        showClearLogsConfirm = true
                    } label: {
                        Label("Cancella Log Salvati", systemImage: "trash")
                            .font(.footnote.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                    }
                    .buttonStyle(IOSLiquidGlassSecondaryButtonStyle(tint: .red))
                    .padding(16)
                }
            }
            .frame(maxWidth: .infinity)
            .iosLiquidGlass(cornerRadius: 26, level: .groupedCard)

            IOSLiquidGlassSectionFooter(
                text: "I report vengono salvati in File → Su iPhone → LocSP → locsp_last_error.log senza includere mai chiavi private."
            )
        }
    }

    // MARK: - 7. Guida Rapida

    private var guideSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            IOSLiquidGlassSectionLabel(title: "Guida Rapida")

            VStack(alignment: .leading, spacing: 12) {
                guideStep(number: "1", text: "Attiva Modalità Sviluppatore in Impostazioni → Privacy e sicurezza.")
                IOSLiquidGlassRowDivider(leadingInset: 34)
                guideStep(number: "2", text: "Esporta LocSP_ClashMi_loopback.yaml, importalo nell'app gratuita Clash Mi (App Store) e attiva il tunnel.")
                IOSLiquidGlassRowDivider(leadingInset: 34)
                guideStep(number: "3", text: "Importa lo stesso file di pairing usato da SideStore (compatibile al 100% con Apple ID gratuito).")
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .iosLiquidGlass(cornerRadius: 26, level: .groupedCard)
        }
    }

    private func guideStep(number: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number)
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.blue))
            Text(text)
                .font(.footnote)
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
        case .checking: return .blue
        case .ready: return .green
        case .warning: return .red
        }
    }

    private var healthTitle: String {
        switch locationManager.connectionHealth {
        case .noPairing:
            return "Pairing mancante"
        case .checking:
            return "Verifica Minimuxer…"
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
            return "Ricerca tunnel \(locationManager.tunnelMode.shortName)…"
        case .ready:
            return locationManager.isDDIMounted ? "DDI montato • Pronto al GPS spoofing" : "DDI verrà montato automaticamente all'avvio"
        case .warning(let detail):
            return detail
        }
    }

    private func tunnelModeIcon(_ mode: LocSPTunnelMode) -> String {
        switch mode {
        case .clashMiLoopback: return "arrow.triangle.2.circlepath"
        case .externalLocalVPN: return "lock.shield.fill"
        case .remoteServer: return "server.rack"
        case .wireGuardEMProxy: return "bolt.shield.fill"
        }
    }

    private func tunnelModeAccent(_ mode: LocSPTunnelMode) -> Color {
        switch mode {
        case .clashMiLoopback: return .indigo
        case .externalLocalVPN: return .blue
        case .remoteServer: return .purple
        case .wireGuardEMProxy: return .cyan
        }
    }

    private func tunnelModeSubtitle(_ mode: LocSPTunnelMode) -> String {
        switch mode {
        case .clashMiLoopback:
            return "Loopback nativo 10.7.0.1 tramite app gratuita Clash Mi."
        case .externalLocalVPN:
            return "Usa StosVPN o LocalDevVPN già configurato sul dispositivo."
        case .remoteServer:
            return "Connessione diretta via IP verso un server remoto."
        case .wireGuardEMProxy:
            return "Server EMProxy locale + WireGuard."
        }
    }

    private var connectionSectionFooter: String {
        switch draftTunnelMode {
        case .clashMiLoopback:
            return "Usa LocSP_ClashMi_loopback.yaml con loopback-address 10.7.0.1 nell'app gratuita Clash Mi (App Store): stabile in background, compatibile con Apple ID gratuito."
        case .externalLocalVPN:
            return "Usa una VPN loopback esterna (StosVPN / LocalDevVPN). Imposta Tunnel IP 10.7.0.2/30 e Device IP 10.7.0.1/32 lasciando Override Peer IP vuoto."
        case .remoteServer:
            return "Connette LocSP direttamente all'indirizzo IP remoto specificato sopra."
        case .wireGuardEMProxy:
            return "Modalità WireGuard + EMProxy."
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
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .iosLiquidGlass(cornerRadius: 20, level: .groupedCard)
                    .padding(14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .scrollContentBackground(.hidden)
            .background { IOSLiquidGlassSheetVeil() }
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
