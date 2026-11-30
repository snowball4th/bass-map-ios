import SwiftUI
import MapKit

struct ContentView: View {
    @StateObject private var library = PhotoLibraryService()
    @StateObject private var store = BassOutingStore()
    @State private var selectedCluster: PhotoCluster?

    @State private var cameraPosition: MapCameraPosition = .automatic
    @State private var selectedPhoto: FishingPhoto?
    @State private var satelliteMode = true
    @State private var visibleRegion: MKCoordinateRegion?
    @State private var detailLevel: MapDetailLevel = .country

    // These are initial UX thresholds, not fixed MapKit zoom levels.
    private enum MapDetailLevel: Int {
        case country = 1
        case reservoir = 2
        case shoreline = 3
        case point = 4

        var title: String {
            switch self {
            case .country: return "광역"
            case .reservoir: return "지역"
            case .shoreline: return "연안"
            case .point: return "포인트"
            }
        }

        static func forVisibleWidth(_ widthKilometers: Double) -> Self {
            if widthKilometers >= 50 { return .country }
            if widthKilometers >= 5 { return .reservoir }
            if widthKilometers >= 0.5 { return .shoreline }
            return .point
        }
    }

    private struct PhotoCluster: Identifiable {
        let id: String
        let coordinate: CLLocationCoordinate2D
        let photos: [FishingPhoto]
    }

    // Screen-relative grouping keeps marker density predictable as the map changes.
    // This is spatial clustering, not a verified reservoir boundary classification.
    private var clusters: [PhotoCluster] {
        // Cull off-screen assets before creating annotations. Keep a small edge margin.
        let photos = library.photos.filter { photo in
            guard let region = visibleRegion else { return true }
            let lat = abs(photo.coordinate.latitude - region.center.latitude)
            let rawLon = abs(photo.coordinate.longitude - region.center.longitude)
            let lon = min(rawLon, 360 - rawLon)
            return lat <= abs(region.span.latitudeDelta) * 0.65 &&
                   lon <= abs(region.span.longitudeDelta) * 0.65
        }
        guard !photos.isEmpty else { return [] }
        guard detailLevel != .point else {
            let grouped = Dictionary(grouping: photos) { photo in
                String(format: "%.5f:%.5f", photo.coordinate.latitude, photo.coordinate.longitude)
            }
            return grouped.map { key, members in
                PhotoCluster(id: key, coordinate: members[0].coordinate, photos: members)
            }.sorted { $0.id < $1.id }
        }

        let region = visibleRegion ?? MKCoordinateRegion(
            center: photos[0].coordinate,
            span: MKCoordinateSpan(latitudeDelta: 1, longitudeDelta: 1)
        )
        let cellsAcross: Double
        switch detailLevel {
        case .country: cellsAcross = 4
        case .reservoir: cellsAcross = 7
        case .shoreline: cellsAcross = 11
        case .point: cellsAcross = 1
        }

        let latitudeStep = max(0.00001, abs(region.span.latitudeDelta) / cellsAcross)
        let longitudeStep = max(0.00001, abs(region.span.longitudeDelta) / cellsAcross)
        let grouped = Dictionary(grouping: photos) { photo in
            let latCell = Int(floor(photo.coordinate.latitude / latitudeStep))
            let lonCell = Int(floor(photo.coordinate.longitude / longitudeStep))
            return "\(latCell):\(lonCell)"
        }

        return grouped.map { key, members in
            let latitude = members.map(\.coordinate.latitude).reduce(0, +) / Double(members.count)
            let longitude = members.map(\.coordinate.longitude).reduce(0, +) / Double(members.count)
            return PhotoCluster(
                id: key,
                coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                photos: members
            )
        }
        .sorted { $0.id < $1.id }
    }

    var body: some View {
        TabView {
            mapScreen.tabItem { Label("지도", systemImage: "map") }
            BassJournalView(library: library, store: store).tabItem { Label("조행", systemImage: "book.closed") }
            BassAnalysisView(library: library, store: store).tabItem { Label("분석", systemImage: "chart.bar.xaxis") }
            BassSettingsView(library: library, satelliteMode: $satelliteMode).tabItem { Label("설정", systemImage: "gearshape") }
        }
        .tint(Color(red: 0.29, green: 0.43, blue: 0.28))
        .task { await library.loadBassAlbum(); fitAll() }
    }

    private var mapScreen: some View {
        ZStack {
            map

            VStack {
                header
                Spacer()

                if library.photos.isEmpty {
                    statusCard
                }
            }
            .padding()
        }
        .sheet(item: $selectedPhoto) { photo in
            PhotoDetailView(photo: photo)
                .presentationDetents([.medium, .large])
        }
        .sheet(item: $selectedCluster) { cluster in
            BassClusterSheet(photos: cluster.photos)
                .presentationDetents([.medium, .large])
        }
    }

    private func fitAll() {
        visibleRegion = nil
        let photos = library.photos
        guard let first = photos.first else {
            cameraPosition = .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 36.3, longitude: 127.8), span: MKCoordinateSpan(latitudeDelta: 5, longitudeDelta: 5)))
            return
        }
        let bounds = photos.reduce(MKMapRect.null) { rect, photo in
            let p = MKMapPoint(photo.coordinate)
            return rect.union(MKMapRect(x: p.x, y: p.y, width: 1, height: 1))
        }
        if bounds.width < 1000 && bounds.height < 1000 {
            cameraPosition = .region(MKCoordinateRegion(center: first.coordinate, latitudinalMeters: 700, longitudinalMeters: 700))
        } else {
            cameraPosition = .rect(bounds.insetBy(dx: -max(bounds.width * 0.15, 1000), dy: -max(bounds.height * 0.15, 1000)))
        }
    }

    private var map: some View {
        Map(position: $cameraPosition) {
            ForEach(clusters) { cluster in
                Annotation("", coordinate: cluster.coordinate) {
                    if detailLevel == .point && cluster.photos.count == 1,
                       let photo = cluster.photos.first {
                        Button {
                            selectedPhoto = photo
                        } label: {
                            PhotoPinView(asset: photo.asset)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            if detailLevel == .point { selectedCluster = cluster }
                            else { zoomToCluster(cluster) }
                        } label: {
                            Text("\(cluster.photos.count)")
                                .font(.subheadline.bold())
                                .foregroundStyle(.primary)
                                .frame(minWidth: 38, minHeight: 38)
                                .padding(4)
                                .background(.regularMaterial, in: Circle())
                                .overlay(Circle().strokeBorder(Color(red: 0.55, green: 0.67, blue: 0.44), lineWidth: 2))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("사진 \(cluster.photos.count)장, \(detailLevel == .point ? "목록 보기" : "확대하기")")
                    }
                }
            }
        }
        .mapStyle(
            satelliteMode
            ? .imagery(elevation: .realistic)
            : .standard(elevation: .realistic)
        )
        .mapControls {
            MapCompass()
            MapScaleView()
        }
        .onMapCameraChange(frequency: .onEnd) { context in
            visibleRegion = context.region
            let latitudeRadians = context.region.center.latitude * .pi / 180
            let width = abs(context.region.span.longitudeDelta) * 111.32 * max(0.1, abs(cos(latitudeRadians)))
            // Small hysteresis band reduces flicker near the semantic boundaries.
            let candidate = MapDetailLevel.forVisibleWidth(width)
            let thresholds: [Double] = [50, 5, 0.5]
            if candidate.rawValue > detailLevel.rawValue {
                if width < thresholds[detailLevel.rawValue - 1] * 0.92 { detailLevel = candidate }
            } else if candidate.rawValue < detailLevel.rawValue {
                if width > thresholds[detailLevel.rawValue - 2] * 1.08 { detailLevel = candidate }
            }
        }
        .ignoresSafeArea(edges: .top)
    }

    private func zoomToCluster(_ cluster: PhotoCluster) {
        // A group tap zooms one level closer without adding animation.
        let currentSpan = visibleRegion?.span ?? MKCoordinateSpan(
            latitudeDelta: 1, longitudeDelta: 1
        )
        let targetKm: Double = detailLevel == .country ? 20 : detailLevel == .reservoir ? 2 : 0.25
        let currentWidth = abs(currentSpan.longitudeDelta) * 111.32 * max(0.1, abs(cos(cluster.coordinate.latitude * .pi / 180)))
        let ratio = min(0.85, targetKm / max(currentWidth, 0.001))
        let nextSpan = MKCoordinateSpan(latitudeDelta: max(0.0005, currentSpan.latitudeDelta * ratio),
                                        longitudeDelta: max(0.0005, currentSpan.longitudeDelta * ratio))
        cameraPosition = .region(MKCoordinateRegion(
            center: cluster.coordinate,
            span: nextSpan
        ))
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("BassMap")
                    .font(.headline)
                Text("GPS 사진 \(library.photos.count)장 · \(detailLevel.title)")
                    if detailLevel == .reservoir || detailLevel == .shoreline {
                        Text("공간 격자 추정").font(.caption2).foregroundStyle(.secondary)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()
            Button { fitAll() } label: {
                Image(systemName: "scope").frame(width: 44, height: 44)
            }.accessibilityLabel("전체 기록 보기")

            Button {
                satelliteMode.toggle()
            } label: {
                Image(systemName: satelliteMode ? "map" : "globe.asia.australia.fill")
                    .font(.headline)
                    .frame(width: 44, height: 44)
            }.accessibilityLabel(satelliteMode ? "일반지도 전환" : "위성지도 전환")

            Button {
                Task {
                    await library.loadBassAlbum()
                    fitAll()
                }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.headline)
                    .frame(width: 44, height: 44)
            }.accessibilityLabel("사진 새로고침")
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private var statusCard: some View {
        switch library.state {
        case .idle, .loading:
            messageCard(icon: "photo.on.rectangle", title: "Bass 앨범 불러오는 중", message: "GPS가 저장된 사진을 찾고 있어.")
        case .permissionDenied:
            messageCard(icon: "lock.fill", title: "사진 접근 권한이 필요해", message: "설정에서 BassMap의 사진 접근을 허용해줘.")
        case .albumNotFound:
            messageCard(icon: "rectangle.stack.badge.plus", title: "Bass 앨범을 찾지 못했어", message: "앨범 이름과 사진 접근 범위를 확인해줘.")
        case .emptyAlbum:
            messageCard(icon: "photo", title: "Bass 앨범이 비어 있어", message: "위치정보가 포함된 사진을 Bass 앨범에 넣어줘.")
        case .ready:
            if library.photos.isEmpty {
                messageCard(icon: "location.slash", title: "GPS 사진이 없어", message: "앨범에는 사진이 있지만 촬영 위치가 저장된 사진을 찾지 못했어.")
            }
        case .failed(let message):
            messageCard(icon: "exclamationmark.triangle.fill", title: "불러오지 못했어", message: message)
        }
    }

    private func messageCard(icon: String, title: String, message: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.title2)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(20)
        .frame(maxWidth: 330)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
    }
}

private struct BassClusterSheet: View {
    let photos: [FishingPhoto]
    @State private var selected: FishingPhoto?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List(photos) { photo in
                Button { selected = photo } label: {
                    HStack {
                        PhotoPinView(asset: photo.asset)
                        Text(photo.creationDate?.formatted(date: .abbreviated, time: .shortened) ?? "날짜 미확인")
                            .foregroundStyle(.primary)
                    }.frame(minHeight: 44)
                }.buttonStyle(.plain)
            }
            .navigationTitle("인접 위치 사진")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("닫기") { dismiss() } } }
            .sheet(item: $selected) { PhotoDetailView(photo: $0) }
        }
    }
}
