import SwiftUI
import UIKit
import MapKit

enum SpoofMode: String, CaseIterable {
    case singlePoint = "Punto Fisso"
    case routeWalk = "Percorso"
}

enum TravelSpeed: String, CaseIterable {
    case walk = "Camminata (5 km/h)"
    case bike = "Bici (18 km/h)"
    case car = "Auto (50 km/h)"

    var metersPerSecond: Double {
        switch self {
        case .walk: return 1.4
        case .bike: return 5.0
        case .car: return 13.9
        }
    }
}

struct ContentView: View {
    @StateObject private var locationManager = LocationManager()
    @State private var cameraPosition: MapCameraPosition = .region(
        MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 41.9028, longitude: 12.4964),
            span: MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.05)
        )
    )

    // Modalità e coordinate
    @State private var spoofMode: SpoofMode = .singlePoint
    @State private var travelSpeed: TravelSpeed = .walk
    @State private var selectedCoordinate = CLLocationCoordinate2D(latitude: 41.9028, longitude: 12.4964)
    @State private var destinationCoordinate: CLLocationCoordinate2D?
    @State private var routePolyline: MKPolyline?
    @State private var routeCoordinates: [CLLocationCoordinate2D] = []

    // Ricerca luoghi
    @State private var searchText = ""
    @State private var searchResults: [MKMapItem] = []
    @State private var isSearching = false

    // Fogli & inserimento manuale coordinate
    @State private var showingPairingSettings = false
    @State private var showingManualCoords = false
    @State private var activeErrorLogItem: IdentifiableLogURL?
    @State private var manualLatText = ""
    @State private var manualLonText = ""

    var body: some View {
        ZStack(alignment: .bottom) {
            MapReader { proxy in
                Map(position: $cameraPosition) {
                    Annotation("Partenza / Posizione", coordinate: selectedCoordinate) {
                        Image(systemName: "mappin.circle.fill")
                            .font(.title)
                            .foregroundColor(.red)
                            .background(Circle().fill(.white))
                    }

                    if spoofMode == .routeWalk, let dest = destinationCoordinate {
                        Annotation("Destinazione", coordinate: dest) {
                            Image(systemName: "flag.checkered.circle.fill")
                                .font(.title)
                                .foregroundColor(.green)
                                .background(Circle().fill(.white))
                        }
                    }

                    if let simCoord = locationManager.currentSimulatedCoordinate, locationManager.isWalkingRoute {
                        Annotation("Posizione Attuale", coordinate: simCoord) {
                            Circle()
                                .fill(.blue)
                                .frame(width: 16, height: 16)
                                .overlay(Circle().stroke(.white, lineWidth: 2))
                                .shadow(radius: 3)
                        }
                    }

                    if spoofMode == .routeWalk, let polyline = routePolyline {
                        MapPolyline(polyline)
                            .stroke(.blue, lineWidth: 5)
                    }
                }
                .onTapGesture { position in
                    hideKeyboard()
                    if let coord = proxy.convert(position, from: .local) {
                        if spoofMode == .singlePoint {
                            selectedCoordinate = coord
                            if locationManager.isSimulating {
                                locationManager.updateLocation(lat: coord.latitude, lon: coord.longitude)
                            }
                        } else {
                            destinationCoordinate = coord
                            calculateRoute()
                        }
                    }
                }
            }
            .ignoresSafeArea()

            VStack(spacing: 0) {
                searchBarView
                Spacer()
                controlPanelView
            }
        }
        .sheet(isPresented: $showingPairingSettings) {
            PairingSettingsView(locationManager: locationManager)
        }
        .sheet(item: $activeErrorLogItem) { item in
            LogViewerSheet(fileURL: item.url)
        }
        .alert("Inserisci Coordinate", isPresented: $showingManualCoords) {
            TextField("Latitudine (es. 41.9028)", text: $manualLatText)
                .keyboardType(.numbersAndPunctuation)
            TextField("Longitudine (es. 12.4964)", text: $manualLonText)
                .keyboardType(.numbersAndPunctuation)
            Button("Imposta") {
                applyManualCoordinates()
            }
            Button("Annulla", role: .cancel) {}
        } message: {
            Text("Inserisci latitudine e longitudine in gradi decimali.")
        }
    }

    // MARK: - Barra di Ricerca
    private var searchBarView: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.secondary)
                    TextField(
                        spoofMode == .singlePoint ? "Cerca luogo o indirizzo..." : "Cerca destinazione percorso...",
                        text: $searchText
                    )
                    .textFieldStyle(.plain)
                    .submitLabel(.search)
                    .onSubmit {
                        performSearch()
                    }

                    if isSearching {
                        ProgressView()
                            .controlSize(.small)
                    } else if !searchText.isEmpty {
                        Button(action: {
                            searchText = ""
                            searchResults = []
                        }) {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .padding(12)
                .background(.ultraThinMaterial)
                .cornerRadius(14)
                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)

                Button {
                    showingPairingSettings = true
                } label: {
                    Image(systemName: locationManager.connectionHealth.isReady ? "link.circle.fill" : "gearshape.fill")
                        .font(.title3)
                        .foregroundColor(connectionAccentColor)
                        .frame(width: 44, height: 44)
                        .background(.ultraThinMaterial)
                        .cornerRadius(14)
                        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                }
                .accessibilityLabel("Impostazioni Pairing SideStore")
            }

            if !searchResults.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(searchResults.enumerated()), id: \.offset) { _, item in
                            Button(action: {
                                selectSearchResult(item)
                            }) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name ?? "Luogo")
                                        .font(.subheadline)
                                        .fontWeight(.semibold)
                                        .foregroundColor(.primary)
                                    if let subtitle = item.placemark.title {
                                        Text(subtitle)
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 10)
                                .padding(.horizontal, 12)
                            }
                            Divider()
                        }
                    }
                }
                .frame(maxHeight: 180)
                .background(.ultraThinMaterial)
                .cornerRadius(12)
                .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
            }
        }
        .padding(.horizontal)
        .padding(.top, 8)
    }

    // MARK: - Pannello Controlli Inferiore
    private var controlPanelView: some View {
        VStack(spacing: 12) {
            HStack {
                HStack(spacing: 8) {
                    Circle()
                        .fill(connectionAccentColor)
                        .frame(width: 10, height: 10)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pairingSummaryTitle)
                            .font(.caption)
                            .fontWeight(.semibold)
                        Text(pairingSummarySubtitle)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer()

                if locationManager.tunnelMode == .builtInVPN && locationManager.builtInVPN.isTunnelExtensionEmbedded {
                    Button {
                        locationManager.toggleBuiltInTunnel()
                    } label: {
                        Label(
                            locationManager.builtInVPN.status.isConnected ? "VPN On" : "VPN",
                            systemImage: locationManager.builtInVPN.status.isConnected ? "lock.shield.fill" : "lock.shield"
                        )
                        .font(.caption)
                        .fontWeight(.semibold)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(locationManager.builtInVPN.status.isConnected ? .green : .blue)
                    .controlSize(.small)
                    .disabled(locationManager.builtInVPN.status.isBusy)
                }

                Button {
                    showingPairingSettings = true
                } label: {
                    Label(
                        locationManager.hasAnyPairingFile ? "Pairing" : "Configura",
                        systemImage: locationManager.hasAnyPairingFile ? "slider.horizontal.3" : "doc.badge.plus"
                    )
                    .font(.caption)
                    .fontWeight(.semibold)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Picker("Modalità", selection: $spoofMode) {
                ForEach(SpoofMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: spoofMode) { _, newMode in
                if newMode == .singlePoint {
                    locationManager.stopRouteWalk()
                }
            }

            if spoofMode == .routeWalk {
                Picker("Velocità", selection: $travelSpeed) {
                    ForEach(TravelSpeed.allCases, id: \.self) { speed in
                        Text(speed.rawValue).tag(speed)
                    }
                }
                .pickerStyle(.segmented)

                if locationManager.isWalkingRoute {
                    VStack(spacing: 4) {
                        ProgressView(value: locationManager.routeProgress)
                            .tint(.blue)
                        HStack {
                            Text(String(format: "Avanzamento: %d%%", Int(locationManager.routeProgress * 100)))
                            Spacer()
                            Text(formattedDistance(locationManager.remainingDistanceMeters))
                        }
                        .font(.caption2.monospaced())
                        .foregroundColor(.secondary)
                    }
                }
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(format: "Partenza: %.5f, %.5f", selectedCoordinate.latitude, selectedCoordinate.longitude))
                        .font(.caption2.monospaced())
                        .foregroundColor(.secondary)
                    if spoofMode == .routeWalk, let dest = destinationCoordinate {
                        Text(String(format: "Destinazione: %.5f, %.5f", dest.latitude, dest.longitude))
                            .font(.caption2.monospaced())
                            .foregroundColor(.green)
                    }
                }
                Spacer()
                Button {
                    manualLatText = String(format: "%.6f", selectedCoordinate.latitude)
                    manualLonText = String(format: "%.6f", selectedCoordinate.longitude)
                    showingManualCoords = true
                } label: {
                    Image(systemName: "location.viewfinder")
                        .font(.subheadline)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .accessibilityLabel("Inserisci coordinate manualmente")
            }

            HStack(spacing: 10) {
                Button(action: {
                    if spoofMode == .singlePoint {
                        locationManager.startSimulation(lat: selectedCoordinate.latitude, lon: selectedCoordinate.longitude)
                    } else {
                        locationManager.startRouteWalk(coordinates: routeCoordinates, speedMetersPerSecond: travelSpeed.metersPerSecond)
                    }
                }) {
                    HStack(spacing: 6) {
                        if locationManager.isBusy {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                        }
                        Text(primaryButtonTitle)
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!locationManager.hasAnyPairingFile || locationManager.isBusy || (spoofMode == .routeWalk && routeCoordinates.isEmpty))

                if locationManager.isSimulating || locationManager.isWalkingRoute {
                    Button(action: {
                        locationManager.stopSimulation()
                    }) {
                        Text("Stop")
                            .fontWeight(.semibold)
                            .padding(.vertical, 12)
                            .padding(.horizontal, 16)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                } else if locationManager.hasAnyPairingFile {
                    Button(action: {
                        locationManager.stopSimulation()
                    }) {
                        Image(systemName: "arrow.uturn.backward")
                            .fontWeight(.semibold)
                            .padding(.vertical, 12)
                            .padding(.horizontal, 12)
                    }
                    .buttonStyle(.bordered)
                    .disabled(locationManager.isBusy)
                    .accessibilityLabel("Ripristina GPS reale")
                }
            }

            if !locationManager.statusMessage.isEmpty {
                VStack(spacing: 6) {
                    Text(locationManager.statusMessage)
                        .font(.caption)
                        .foregroundColor(locationManager.hasActiveError ? .orange : .secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    if locationManager.hasActiveError, let errURL = locationManager.lastErrorLogURL {
                        HStack(spacing: 8) {
                            Button {
                                activeErrorLogItem = IdentifiableLogURL(url: errURL)
                            } label: {
                                Label("Vedi Log Errore", systemImage: "doc.text.magnifyingglass")
                                    .font(.caption2)
                                    .fontWeight(.semibold)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .tint(.orange)

                            ShareLink(item: errURL) {
                                Label("Condividi Log", systemImage: "square.and.arrow.up")
                                    .font(.caption2)
                                    .fontWeight(.semibold)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                }
            }
        }
        .padding()
        .background(.ultraThinMaterial)
        .cornerRadius(20)
        .padding(.horizontal)
        .padding(.bottom, 10)
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }

    // MARK: - Computed Labels

    private var connectionAccentColor: Color {
        switch locationManager.connectionHealth {
        case .ready: return .green
        case .checking: return .blue
        case .noPairing: return .orange
        case .warning: return .red
        }
    }

    private var pairingSummaryTitle: String {
        switch locationManager.connectionHealth {
        case .ready(let proto, _):
            return "SideStore \(proto) OK"
        case .checking:
            return "Connessione Minimuxer..."
        case .noPairing:
            return "Pairing SideStore mancante"
        case .warning:
            return locationManager.hasAnyPairingFile ? "VPN / Minimuxer non pronto" : "Pairing mancante"
        }
    }

    private var pairingSummarySubtitle: String {
        if let peer = locationManager.detectedPeerIP, locationManager.connectionHealth.isReady {
            let ddiText = locationManager.isDDIMounted ? "DDI attivo" : "DDI auto"
            return "\(locationManager.networkTransportLabel) • \(peer):\(locationManager.activeServicePort) • \(ddiText)"
        }
        if locationManager.hasAnyPairingFile {
            switch locationManager.tunnelMode {
            case .builtInVPN:
                if !locationManager.builtInVPN.isTunnelExtensionEmbedded {
                    return "Tunnel integrato assente • Usa WireGuard + EMProxy"
                }
                return "\(locationManager.networkTransportLabel) • \(locationManager.builtInVPN.status.displayTitle)"
            case .wireGuardEMProxy:
                let empState = locationManager.isEMProxyRunning ? "EMProxy OK" : "EMProxy avvio"
                return "\(locationManager.networkTransportLabel) • \(empState)"
            case .externalLocalVPN:
                return "\(locationManager.networkTransportLabel) • Attiva VPN esterna"
            case .remoteServer:
                return "\(locationManager.networkTransportLabel) • Server \(locationManager.remoteServerIp)"
            }
        }
        return "Importa .mobiledevicepairing / .rppairing o usa Wireless"
    }

    private var primaryButtonTitle: String {
        if spoofMode == .singlePoint {
            return locationManager.isSimulating ? "Aggiorna Posizione" : "Simula Posizione"
        } else {
            return locationManager.isWalkingRoute ? "In Cammino..." : "Avvia Percorso"
        }
    }

    // MARK: - Funzioni Ricerca, Coordinate e Percorso

    private func applyManualCoordinates() {
        let cleanLat = manualLatText.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        let cleanLon = manualLonText.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        guard let lat = Double(cleanLat), let lon = Double(cleanLon),
              (-90.0...90.0).contains(lat), (-180.0...180.0).contains(lon) else {
            locationManager.statusMessage = "Coordinate non valide. Usa valori tra -90/90 e -180/180."
            return
        }
        let coord = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        selectedCoordinate = coord
        cameraPosition = .region(MKCoordinateRegion(center: coord, span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)))
        if locationManager.isSimulating && spoofMode == .singlePoint {
            locationManager.updateLocation(lat: coord.latitude, lon: coord.longitude)
        }
    }

    private func performSearch() {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return }
        isSearching = true
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        let search = MKLocalSearch(request: request)
        Task { @MainActor in
            defer { self.isSearching = false }
            do {
                let response = try await search.start()
                self.searchResults = response.mapItems
            } catch {
                let logURL = self.locationManager.logErrorReport(
                    context: "performSearch",
                    error: error,
                    extra: ["Query": query]
                )
                self.locationManager.statusMessage = "Ricerca fallita: \(error.localizedDescription) • Log: \(logURL.lastPathComponent)"
                self.searchResults = []
            }
        }
    }

    private func selectSearchResult(_ item: MKMapItem) {
        let coord = item.placemark.coordinate
        searchResults = []
        searchText = item.name ?? ""
        hideKeyboard()

        if spoofMode == .singlePoint {
            selectedCoordinate = coord
            cameraPosition = .region(MKCoordinateRegion(center: coord, span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)))
            if locationManager.isSimulating {
                locationManager.updateLocation(lat: coord.latitude, lon: coord.longitude)
            }
        } else {
            destinationCoordinate = coord
            calculateRoute()
        }
    }

    private func calculateRoute() {
        guard let dest = destinationCoordinate else { return }
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: selectedCoordinate))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: dest))
        request.transportType = .walking

        let directions = MKDirections(request: request)
        Task { @MainActor in
            do {
                let response = try await directions.calculate()
                guard let route = response.routes.first else { return }
                self.routePolyline = route.polyline
                self.routeCoordinates = route.polyline.coordinates
                self.cameraPosition = .rect(route.polyline.boundingMapRect.insetBy(dx: -500, dy: -500))
            } catch {
                let logURL = self.locationManager.logErrorReport(
                    context: "calculateRoute",
                    error: error,
                    targetCoordinate: dest
                )
                self.locationManager.statusMessage = "Calcolo percorso fallito: \(error.localizedDescription) • Log: \(logURL.lastPathComponent)"
            }
        }
    }

    private func formattedDistance(_ meters: Double) -> String {
        if meters >= 1000 {
            return String(format: "%.2f km rimasti", meters / 1000.0)
        }
        return String(format: "%.0f m rimasti", meters)
    }

    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

extension MKPolyline {
    var coordinates: [CLLocationCoordinate2D] {
        var coords = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: pointCount)
        getCoordinates(&coords, range: NSRange(location: 0, length: pointCount))
        return coords
    }
}
