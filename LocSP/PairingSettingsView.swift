import SwiftUI
import UniformTypeIdentifiers
import Minimuxer

struct PairingSettingsView: View {
    @ObservedObject var locationManager: LocationManager
    @Environment(\.dismiss) private var dismiss

    @State private var showingFileImporter = false
    @State private var draftMode: DeviceConnectionMode = .localVPN
    @State private var draftOverrideIP = ""
    @State private var draftRemoteIP = "10.7.0.1"
    @State private var showDeleteConfirm = false

    var body: some View {
        NavigationStack {
            Form {
                statusSection
                pairingFilesSection
                wirelessPairingSection
                connectionSection
                ddiSection
                guideSection
            }
            .navigationTitle("Pairing SideStore")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fine") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .onAppear {
                draftMode = locationManager.connectionMode
                draftOverrideIP = locationManager.overridePeerIp
                draftRemoteIP = locationManager.remoteServerIp
            }
            .sheet(isPresented: $showingFileImporter) {
                PairingDocumentPicker { url in
                    locationManager.savePairingFile(from: url)
                }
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
        }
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
                    Task { await locationManager.refreshConnectionStatus() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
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
            Text("Usa lo stesso servizio Bonjour (_remotepairing-pairable-host._tcp) di SideStore per generare un file RemotePairing direttamente sul dispositivo (ove supportato da iOS).")
        }
    }

    private var connectionSection: some View {
        Section {
            Picker("Modalità", selection: $draftMode) {
                Text("LocalDevVPN / StosVPN").tag(DeviceConnectionMode.localVPN)
                Text("Server Remoto").tag(DeviceConnectionMode.remoteServer)
            }
            .pickerStyle(.segmented)

            if draftMode == .localVPN {
                TextField("Override Peer IP (opzionale, vuoto = auto)", text: $draftOverrideIP)
                    .keyboardType(.decimalPad)
                    .autocorrectionDisabled()
            } else {
                TextField("IP Server Remoto (es. 10.7.0.1)", text: $draftRemoteIP)
                    .keyboardType(.decimalPad)
                    .autocorrectionDisabled()
            }

            Button {
                locationManager.saveConnectionSettings(
                    mode: draftMode,
                    overridePeerIp: draftOverrideIP,
                    remoteServerIp: draftRemoteIP
                )
            } label: {
                Label("Salva e Verifica Connessione", systemImage: "checkmark.shield")
                    .fontWeight(.semibold)
            }
        } header: {
            Text("Tunnel VPN / Rete")
        } footer: {
            Text("Lascia 'Override Peer IP' vuoto per il rilevamento automatico di LocalDevVPN/StosVPN (come in SideStore). Se usi una VPN personalizzata inserisci qui l'IP peer (es. 10.7.0.1).")
        }
    }

    private var ddiSection: some View {
        Section {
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
            Text("Il Developer Disk Image viene scaricato e montato automaticamente alla prima simulazione GPS (richiede connessione internet solo al primo download).")
        }
    }

    private var guideSection: some View {
        Section("Requisiti Rapidi") {
            Label("1. Attiva Modalità Sviluppatore in Impostazioni → Privacy e sicurezza.", systemImage: "1.circle")
                .font(.caption)
            Label("2. Attiva LocalDevVPN (o StosVPN) prima di simulare la posizione.", systemImage: "2.circle")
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
            return "Ricerca tunnel LocalDevVPN..."
        case .ready:
            return locationManager.isDDIMounted ? "DDI montato • Pronto al GPS spoofing" : "DDI verrà montato automaticamente all'avvio"
        case .warning(let detail):
            return detail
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
