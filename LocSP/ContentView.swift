import SwiftUI
import UIKit
import MapKit

enum SpoofMode: String, CaseIterable, Identifiable {
    case singlePoint = "Punto Fisso"
    case routeWalk = "Percorso"

    var id: String { rawValue }
}

enum TravelSpeed: String, CaseIterable, Identifiable {
    case walk = "5 km/h"
    case bike = "18 km/h"
    case car = "50 km/h"

    var id: String { rawValue }

    var labelWithIcon: String {
        switch self {
        case .walk: return "Piedi · 5"
        case .bike: return "Bici · 18"
        case .car: return "Auto · 50"
        }
    }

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
                        ZStack {
                            Circle()
                                .fill(Color.red.opacity(0.22))
                                .frame(width: 40, height: 40)
                            Circle()
                                .fill(.regularMaterial)
                                .frame(width: 28, height: 28)
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5))
                                .shadow(color: .black.opacity(0.22), radius: 5, y: 2)
                            Image(systemName: "mappin.circle.fill")
                                .font(.title2)
                                .foregroundStyle(.red)
                        }
                    }

                    if spoofMode == .routeWalk, let dest = destinationCoordinate {
                        Annotation("Destinazione", coordinate: dest) {
                            ZStack {
                                Circle()
                                    .fill(Color.green.opacity(0.22))
                                    .frame(width: 40, height: 40)
                                Circle()
                                    .fill(.regularMaterial)
                                    .frame(width: 28, height: 28)
                                    .overlay(Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5))
                                    .shadow(color: .black.opacity(0.22), radius: 5, y: 2)
                                Image(systemName: "flag.checkered.circle.fill")
                                    .font(.title2)
                                    .foregroundStyle(.green)
                            }
                        }
                    }

                    if let simCoord = locationManager.currentSimulatedCoordinate, locationManager.isWalkingRoute {
                        Annotation("Posizione Attuale", coordinate: simCoord) {
                            ZStack {
                                Circle()
                                    .fill(Color.blue.opacity(0.28))
                                    .frame(width: 28, height: 28)
                                Circle()
                                    .fill(Color.blue)
                                    .frame(width: 15, height: 15)
                                    .overlay(Circle().stroke(Color.white, lineWidth: 2.5))
                                    .shadow(color: .blue.opacity(0.4), radius: 4)
                            }
                        }
                    }

                    if spoofMode == .routeWalk, let polyline = routePolyline {
                        MapPolyline(polyline)
                            .stroke(
                                Gradient(colors: [.cyan, .blue]),
                                style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round)
                            )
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
                if locationManager.isSimulating, let simCoord = locationManager.currentSimulatedCoordinate {
                    liveSimulationBadge(coord: simCoord)
                        .padding(.top, 10)
                }
                Spacer()
                controlPanelView
            }
        }
        .sheet(isPresented: $showingPairingSettings) {
            PairingSettingsView(locationManager: locationManager)
                .presentationBackground(.ultraThinMaterial)
                .presentationCornerRadius(32)
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $activeErrorLogItem) { item in
            LogViewerSheet(fileURL: item.url)
                .presentationBackground(.ultraThinMaterial)
                .presentationCornerRadius(32)
                .presentationDragIndicator(.visible)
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

    // MARK: - Live GPS Pill (iOS 26 Floating Lens)

    private func liveSimulationBadge(coord: CLLocationCoordinate2D) -> some View {
        HStack(spacing: 8) {
            IOSLiquidGlassStatusDot(color: .green, isAnimating: false, size: 8)
            Text(locationManager.isWalkingRoute ? "Percorso" : "GPS Attivo")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
            Text(String(format: "%.5f, %.5f", coord.latitude, coord.longitude))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .iosLiquidGlassCapsule(level: .floating)
    }

    // MARK: - Barra di Ricerca (Apple Maps iOS 26)

    private var searchBarView: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.secondary)
                    TextField(
                        spoofMode == .singlePoint ? "Cerca luogo o indirizzo" : "Cerca destinazione",
                        text: $searchText
                    )
                    .textFieldStyle(.plain)
                    .font(.subheadline)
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
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .frame(height: 46)
                .iosLiquidGlassCapsule(level: .floating)

                Button {
                    showingPairingSettings = true
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 46, height: 46)
                            .iosLiquidGlassCircle(level: .floating)

                        Circle()
                            .fill(connectionAccentColor)
                            .frame(width: 11, height: 11)
                            .overlay(Circle().stroke(Color.white.opacity(0.9), lineWidth: 1.8))
                            .offset(x: -1, y: 1)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Impostazioni Pairing e Tunnel")
            }

            if !searchResults.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(searchResults.enumerated()), id: \.offset) { idx, item in
                            Button(action: {
                                selectSearchResult(item)
                            }) {
                                HStack(spacing: 12) {
                                    IOSLiquidGlassSettingsIcon(
                                        systemImage: "mappin.and.ellipse",
                                        tint: .blue,
                                        size: 28
                                    )
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name ?? "Luogo")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        if let subtitle = item.placemark.title {
                                            Text(subtitle)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                }
                                .padding(.vertical, 10)
                                .padding(.horizontal, 14)
                            }
                            .buttonStyle(.plain)

                            if idx + 1 < searchResults.count {
                                IOSLiquidGlassRowDivider(leadingInset: 54)
                            }
                        }
                    }
                }
                .frame(maxHeight: 210)
                .iosLiquidGlass(cornerRadius: 24, level: .floating)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
    }

    // MARK: - Dock Controlli Inferiore (iOS 26 Floating Liquid Glass Sheet)

    private var controlPanelView: some View {
        VStack(spacing: 12) {
            // Intestazione stato connessione
            HStack(spacing: 10) {
                IOSLiquidGlassStatusDot(
                    color: connectionAccentColor,
                    isAnimating: isCheckingConnection,
                    size: 10
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(pairingSummaryTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(pairingSummarySubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                Button {
                    showingPairingSettings = true
                } label: {
                    Text(locationManager.hasAnyPairingFile ? "Impostazioni" : "Configura")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                }
                .buttonStyle(IOSLiquidGlassSecondaryButtonStyle(tint: locationManager.hasAnyPairingFile ? nil : .orange))
            }

            // Selettore modalità Liquid Glass scorrevole
            IOSLiquidGlassSegmentedControl(
                options: SpoofMode.allCases,
                selection: $spoofMode,
                label: { $0.rawValue }
            )
            .onChange(of: spoofMode) { _, newMode in
                if newMode == .singlePoint {
                    locationManager.stopRouteWalk()
                }
            }

            if spoofMode == .routeWalk {
                IOSLiquidGlassSegmentedControl(
                    options: TravelSpeed.allCases,
                    selection: $travelSpeed,
                    label: { $0.labelWithIcon }
                )

                if locationManager.isWalkingRoute {
                    VStack(spacing: 5) {
                        ProgressView(value: locationManager.routeProgress)
                            .tint(.blue)
                        HStack {
                            Text(String(format: "Avanzamento %d%%", Int(locationManager.routeProgress * 100)))
                            Spacer()
                            Text(formattedDistance(locationManager.remainingDistanceMeters))
                        }
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .iosLiquidGlass(cornerRadius: 14, level: .inset)
                }
            }

            // Riga coordinate + inserimento manuale
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(format: "%.5f, %.5f", selectedCoordinate.latitude, selectedCoordinate.longitude))
                        .font(.caption.monospaced())
                        .foregroundStyle(.primary)
                    if spoofMode == .routeWalk, let dest = destinationCoordinate {
                        Text(String(format: "Arrivo · %.5f, %.5f", dest.latitude, dest.longitude))
                            .font(.caption2.monospaced())
                            .foregroundStyle(.green)
                    }
                }
                Spacer()
                Button {
                    manualLatText = String(format: "%.6f", selectedCoordinate.latitude)
                    manualLonText = String(format: "%.6f", selectedCoordinate.longitude)
                    showingManualCoords = true
                } label: {
                    Image(systemName: "location.viewfinder")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(IOSLiquidGlassSecondaryButtonStyle())
                .accessibilityLabel("Inserisci coordinate manualmente")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .iosLiquidGlass(cornerRadius: 16, level: .inset)

            // Pulsanti principali a capsula iOS 26
            HStack(spacing: 10) {
                Button(action: {
                    if spoofMode == .singlePoint {
                        locationManager.startSimulation(lat: selectedCoordinate.latitude, lon: selectedCoordinate.longitude)
                    } else {
                        locationManager.startRouteWalk(coordinates: routeCoordinates, speedMetersPerSecond: travelSpeed.metersPerSecond)
                    }
                }) {
                    HStack(spacing: 8) {
                        if locationManager.isBusy {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                        } else {
                            Image(systemName: spoofMode == .singlePoint ? "location.fill" : "figure.walk")
                                .font(.subheadline.weight(.semibold))
                        }
                        Text(primaryButtonTitle)
                            .font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                }
                .buttonStyle(IOSLiquidGlassPrimaryButtonStyle(tint: .blue))
                .disabled(!locationManager.hasAnyPairingFile || locationManager.isBusy || (spoofMode == .routeWalk && routeCoordinates.isEmpty))

                if locationManager.isSimulating || locationManager.isWalkingRoute {
                    Button(action: {
                        locationManager.stopSimulation()
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: "stop.fill")
                                .font(.caption.weight(.bold))
                            Text("Stop")
                                .font(.subheadline.weight(.semibold))
                        }
                        .padding(.horizontal, 18)
                        .frame(height: 48)
                    }
                    .buttonStyle(IOSLiquidGlassPrimaryButtonStyle(tint: .red))
                } else if locationManager.hasAnyPairingFile {
                    Button(action: {
                        locationManager.stopSimulation()
                    }) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 48, height: 48)
                    }
                    .buttonStyle(IOSLiquidGlassSecondaryButtonStyle())
                    .disabled(locationManager.isBusy)
                    .accessibilityLabel("Ripristina GPS reale")
                }
            }

            // Messaggio di stato / errore
            if !locationManager.statusMessage.isEmpty {
                VStack(spacing: 8) {
                    Text(locationManager.statusMessage)
                        .font(.caption)
                        .foregroundStyle(locationManager.hasActiveError ? Color.orange : Color.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    if locationManager.hasActiveError, let errURL = locationManager.lastErrorLogURL {
                        HStack(spacing: 8) {
                            Button {
                                activeErrorLogItem = IdentifiableLogURL(url: errURL)
                            } label: {
                                Label("Vedi Log", systemImage: "doc.text.magnifyingglass")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(IOSLiquidGlassSecondaryButtonStyle(tint: .orange))

                            ShareLink(item: errURL) {
                                Label("Condividi", systemImage: "square.and.arrow.up")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(IOSLiquidGlassSecondaryButtonStyle())
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .iosLiquidGlass(
                    cornerRadius: 16,
                    level: .inset,
                    tint: locationManager.hasActiveError ? .orange : nil
                )
            }
        }
        .padding(16)
        .iosLiquidGlass(cornerRadius: 30, level: .floating)
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    // MARK: - Computed Labels & Colors

    private var isCheckingConnection: Bool {
        if case .checking = locationManager.connectionHealth { return true }
        return false
    }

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
            return "\(proto) Connesso"
        case .checking:
            return "Connessione in corso…"
        case .noPairing:
            return "Pairing mancante"
        case .warning:
            return locationManager.hasAnyPairingFile ? "Tunnel non pronto" : "Pairing mancante"
        }
    }

    private var pairingSummarySubtitle: String {
        if let peer = locationManager.detectedPeerIP, locationManager.connectionHealth.isReady {
            let ddiText = locationManager.isDDIMounted ? "DDI attivo" : "DDI auto"
            return "\(locationManager.networkTransportLabel) • \(peer):\(locationManager.activeServicePort) • \(ddiText)"
        }
        if locationManager.hasAnyPairingFile {
            switch locationManager.tunnelMode {
            case .clashMiLoopback, .wireGuardEMProxy:
                let cmState = locationManager.isClashMiLoopbackVerified ? "Loopback 10.7.0.1 OK" : "Attiva Clash Mi"
                return "\(locationManager.networkTransportLabel) • \(cmState)"
            case .externalLocalVPN:
                return "\(locationManager.networkTransportLabel) • Attiva VPN esterna"
            case .remoteServer:
                return "\(locationManager.networkTransportLabel) • Server \(locationManager.remoteServerIp)"
            }
        }
        return "Importa il file di pairing di SideStore"
    }

    private var primaryButtonTitle: String {
        if spoofMode == .singlePoint {
            return locationManager.isSimulating ? "Aggiorna Posizione" : "Simula Posizione"
        } else {
            return locationManager.isWalkingRoute ? "In Cammino…" : "Avvia Percorso"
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
