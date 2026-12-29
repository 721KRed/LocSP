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
        case .walk: return "Piedi · 5 km/h"
        case .bike: return "Bici · 18 km/h"
        case .car: return "Auto · 50 km/h"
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
    @Environment(\.colorScheme) private var colorScheme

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
                                .fill(Color.red.opacity(0.24))
                                .frame(width: 40, height: 40)
                            Circle()
                                .fill(.ultraThinMaterial)
                                .frame(width: 28, height: 28)
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.8), lineWidth: 1.5))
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
                                    .fill(.ultraThinMaterial)
                                    .frame(width: 28, height: 28)
                                    .overlay(Circle().strokeBorder(Color.white.opacity(0.8), lineWidth: 1.5))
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
                                    .fill(Color.cyan.opacity(0.32))
                                    .frame(width: 28, height: 28)
                                Circle()
                                    .fill(
                                        LinearGradient(
                                            colors: [.cyan, .blue],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                    .frame(width: 15, height: 15)
                                    .overlay(Circle().stroke(.white, lineWidth: 2))
                                    .shadow(color: .blue.opacity(0.45), radius: 4)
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
                        .padding(.top, 8)
                }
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

    // MARK: - Live GPS Pill

    private func liveSimulationBadge(coord: CLLocationCoordinate2D) -> some View {
        HStack(spacing: 8) {
            LiquidGlassStatusOrb(color: .green, isAnimating: false, size: 8)
            Text(locationManager.isWalkingRoute ? "GPS PERCORSO" : "GPS ATTIVO")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.green)
            Text(String(format: "%.5f, %.5f", coord.latitude, coord.longitude))
                .font(.caption2.monospaced())
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .liquidGlassCapsule(tint: .green, elevation: 10)
    }

    // MARK: - Barra di Ricerca Liquid Glass

    private var searchBarView: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    TextField(
                        spoofMode == .singlePoint ? "Cerca luogo o indirizzo..." : "Cerca destinazione percorso...",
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
                .padding(.vertical, 12)
                .liquidGlassCapsule(elevation: 12)

                Button {
                    showingPairingSettings = true
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: locationManager.connectionHealth.isReady ? "link" : "slider.horizontal.3")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(connectionAccentColor)
                            .frame(width: 46, height: 46)
                            .liquidGlassCapsule(tint: connectionAccentColor, elevation: 12)

                        Circle()
                            .fill(connectionAccentColor)
                            .frame(width: 10, height: 10)
                            .overlay(Circle().stroke(Color.white.opacity(0.9), lineWidth: 1.5))
                            .offset(x: -3, y: 3)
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
                                HStack(spacing: 10) {
                                    LiquidGlassIconBadge(systemImage: "mappin.and.ellipse", tint: .blue, size: 28)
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
                                .padding(.horizontal, 12)
                            }
                            .buttonStyle(.plain)

                            if idx + 1 < searchResults.count {
                                LiquidGlassDivider()
                                    .padding(.horizontal, 12)
                            }
                        }
                    }
                }
                .frame(maxHeight: 200)
                .liquidGlassSurface(cornerRadius: 20, elevation: 14)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
    }

    // MARK: - Pannello Controlli Liquid Glass

    private var controlPanelView: some View {
        VStack(spacing: 12) {
            // Connection header row
            HStack(spacing: 10) {
                LiquidGlassStatusOrb(
                    color: connectionAccentColor,
                    isAnimating: isCheckingConnection,
                    size: 10
                )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(pairingSummaryTitle)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.primary)
                        LiquidGlassBadgePill(
                            text: locationManager.tunnelMode.shortName,
                            tint: connectionAccentColor
                        )
                    }
                    Text(pairingSummarySubtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                Button {
                    showingPairingSettings = true
                } label: {
                    Label(
                        locationManager.hasAnyPairingFile ? "Tunnel" : "Configura",
                        systemImage: locationManager.hasAnyPairingFile ? "slider.horizontal.3" : "doc.badge.plus"
                    )
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                }
                .buttonStyle(LiquidGlassSecondaryButtonStyle(tint: locationManager.hasAnyPairingFile ? nil : .orange, cornerRadius: 12))
            }

            // Mode switcher
            LiquidGlassSegmentedControl(
                options: SpoofMode.allCases,
                selection: $spoofMode,
                label: { $0.rawValue },
                tint: .blue
            )
            .onChange(of: spoofMode) { _, newMode in
                if newMode == .singlePoint {
                    locationManager.stopRouteWalk()
                }
            }

            if spoofMode == .routeWalk {
                LiquidGlassSegmentedControl(
                    options: TravelSpeed.allCases,
                    selection: $travelSpeed,
                    label: { $0.labelWithIcon },
                    tint: .cyan
                )

                if locationManager.isWalkingRoute {
                    VStack(spacing: 5) {
                        ProgressView(value: locationManager.routeProgress)
                            .tint(.cyan)
                        HStack {
                            Text(String(format: "Avanzamento: %d%%", Int(locationManager.routeProgress * 100)))
                            Spacer()
                            Text(formattedDistance(locationManager.remainingDistanceMeters))
                        }
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(colorScheme == .dark ? Color.white.opacity(0.06) : Color.white.opacity(0.45))
                    )
                }
            }

            // Coordinates bar
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(format: "Partenza · %.5f, %.5f", selectedCoordinate.latitude, selectedCoordinate.longitude))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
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
                        .font(.subheadline.weight(.medium))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(LiquidGlassSecondaryButtonStyle(cornerRadius: 10))
                .accessibilityLabel("Inserisci coordinate manualmente")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.04))
            )

            // Primary action buttons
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
                    .padding(.vertical, 13)
                }
                .buttonStyle(LiquidGlassProminentButtonStyle(tint: locationManager.isSimulating ? .cyan : .blue, cornerRadius: 16))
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
                        .padding(.vertical, 13)
                        .padding(.horizontal, 16)
                    }
                    .buttonStyle(LiquidGlassProminentButtonStyle(tint: .red, cornerRadius: 16))
                } else if locationManager.hasAnyPairingFile {
                    Button(action: {
                        locationManager.stopSimulation()
                    }) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 46, height: 46)
                    }
                    .buttonStyle(LiquidGlassSecondaryButtonStyle(cornerRadius: 16))
                    .disabled(locationManager.isBusy)
                    .accessibilityLabel("Ripristina GPS reale")
                }
            }

            // Status / error callout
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
                                Label("Vedi Log Errore", systemImage: "doc.text.magnifyingglass")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(LiquidGlassSecondaryButtonStyle(tint: .orange, cornerRadius: 10))

                            ShareLink(item: errURL) {
                                Label("Condividi Log", systemImage: "square.and.arrow.up")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(LiquidGlassSecondaryButtonStyle(cornerRadius: 10))
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(
                            locationManager.hasActiveError
                                ? Color.orange.opacity(colorScheme == .dark ? 0.14 : 0.11)
                                : (colorScheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.035))
                        )
                }
                .overlay {
                    if locationManager.hasActiveError {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.orange.opacity(0.38), lineWidth: 0.9)
                    }
                }
            }
        }
        .padding(16)
        .liquidGlassSurface(cornerRadius: 26, tint: dockTintColor, elevation: 18)
        .padding(.horizontal, 14)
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
        case .checking: return .cyan
        case .noPairing: return .orange
        case .warning: return .red
        }
    }

    private var dockTintColor: Color? {
        if locationManager.hasActiveError { return .orange }
        if locationManager.isSimulating { return .green }
        return nil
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
            case .wireGuardEMProxy:
                let empState = locationManager.isWireGuardEMProxyLoopbackVerified
                    ? "Handshake OK"
                    : (locationManager.isEMProxyRunning ? "EMProxy 51820" : "EMProxy avvio")
                return "\(locationManager.networkTransportLabel) • \(empState)"
            case .clashMiLoopback:
                let cmState = locationManager.isClashMiLoopbackVerified ? "Loopback 10.7.0.1 OK" : "Attiva Clash Mi"
                return "\(locationManager.networkTransportLabel) • \(cmState)"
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
