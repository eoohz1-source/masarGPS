import CoreLocation
import MapKit
import SwiftUI

struct MapScreen: View {
    enum Sheet: String, Identifiable {
        case search, places, schedule, settings, setup
        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var model
    @State private var camera = MapCameraPosition.region(MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 23.9, longitude: 44.6),
        span: MKCoordinateSpan(latitudeDelta: 14, longitudeDelta: 14)
    ))
    @State private var mapHeading = 0.0
    @State private var sketch: [Coordinate] = []
    @State private var sheet: Sheet?
    @AppStorage("satellite") private var satellite = false
    @AppStorage("welcomed") private var welcomed = false

    var body: some View {
        @Bindable var model = model
        MapReader { proxy in
            map
                .onTapGesture(coordinateSpace: .global) { point in
                    guard !model.drawing, let c = proxy.convert(point, from: .global) else { return }
                    model.tapped(Coordinate(c))
                }
                .overlay {
                    if model.drawing { sketchLayer(proxy) }
                }
        }
        .safeAreaInset(edge: .top) { TopBar(sheet: $sheet, satellite: $satellite, follow: followMe) }
        .safeAreaInset(edge: .bottom) {
            ControlPanel(sheet: $sheet, mapHeading: mapHeading)
                .padding(.horizontal, 12)
                .padding(.bottom, 4)
        }
        .sheet(item: $sheet) { item in
            Group {
                switch item {
                case .search: SearchSheet()
                case .places: PlacesSheet()
                case .schedule: ScheduleSheet()
                case .settings: SettingsSheet()
                case .setup: SetupSheet()
                }
            }
            .environment(model)
            .environment(\.locale, Locale(identifier: "ar_SA"))
            .environment(\.layoutDirection, .rightToLeft)
            .tint(Color.brand)
        }
        .alert(item: sheet == nil ? $model.problem : .constant(nil))
        .alert("تنبيه", isPresented: Binding(get: { model.notice != nil && sheet == nil }, set: { if !$0 { model.notice = nil } })) {
            Button("تمام", role: .cancel) {}
        } message: {
            Text(model.notice ?? "")
        }
        .onChange(of: model.focus) { _, target in
            guard let target else { return }
            show(target)
            model.focus = nil
        }
        .onAppear {
            model.keepAlive.requestPermission()
            if !welcomed {
                welcomed = true
                if !model.hasPairing { sheet = .setup }
            }
        }
    }

    private var map: some View {
        Map(position: $camera, interactionModes: model.drawing ? [] : .all) {
            // النقطة الزرقاء = الموقع اللي يشوفه النظام كله
            UserAnnotation()
            if let c = model.selected, model.panel != .route {
                Marker(model.selectedName, systemImage: "mappin", coordinate: c.location).tint(Color.brand)
            }
            if model.panel == .route {
                MapPolyline(coordinates: model.path.map(\.location))
                    .stroke(Color.brand, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                ForEach(Array(model.waypoints.enumerated()), id: \.offset) { index, point in
                    Annotation("", coordinate: point.location) { WaypointDot(number: index + 1) }
                }
                if sketch.count > 1 {
                    MapPolyline(coordinates: sketch.map(\.location)).stroke(.orange, lineWidth: 4)
                }
            }
            if model.isActive, model.activePath.count > 1 {
                MapPolyline(coordinates: model.activePath.map(\.location)).stroke(.blue.opacity(0.7), lineWidth: 4)
            }
            if let center = circleCenter {
                MapCircle(center: center.location, radius: model.radius)
                    .foregroundStyle(Color.purple.opacity(0.15))
                    .stroke(.purple, lineWidth: 2)
            }
            if model.isActive, let c = model.status.position {
                Annotation("", coordinate: c.location) {
                    TargetDot(heading: model.isMoving ? model.status.heading - mapHeading : nil)
                }
            }
        }
        .mapStyle(satellite ? .hybrid(elevation: .flat) : .standard(elevation: .flat))
        .mapControls {
            MapCompass()
            MapScaleView()
        }
        .onMapCameraChange(frequency: .onEnd) { mapHeading = $0.camera.heading }
    }

    private var circleCenter: Coordinate? {
        if model.status.motion == .wander { return model.wanderCenter }
        return model.panel == .wander ? (model.selected ?? model.status.position) : nil
    }

    private func sketchLayer(_ proxy: MapProxy) -> some View {
        Color.white.opacity(0.001)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { drag in
                        guard let c = proxy.convert(drag.location, from: .global) else { return }
                        let point = Coordinate(c)
                        if let last = sketch.last, last.distance(to: point) < 2 { return }
                        sketch.append(point)
                    }
                    .onEnded { _ in
                        if sketch.count > 1 { model.setPath(sketch) }
                        sketch = []
                        model.drawing = false
                    }
            )
    }

    private func followMe() {
        if let c = model.status.position {
            show(c)
        } else {
            withAnimation { camera = .userLocation(fallback: .automatic) }
        }
    }

    private func show(_ c: Coordinate) {
        withAnimation {
            camera = .region(MKCoordinateRegion(center: c.location, latitudinalMeters: 1500, longitudinalMeters: 1500))
        }
    }
}

private struct WaypointDot: View {
    let number: Int
    var body: some View {
        Text("\(number)")
            .font(.caption.bold())
            .foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .background(Color.brand, in: Circle())
            .overlay(Circle().stroke(.white, lineWidth: 2))
    }
}

private struct TargetDot: View {
    let heading: Double?
    var body: some View {
        Image(systemName: heading == nil ? "scope" : "location.north.fill")
            .font(.system(size: 18, weight: .bold))
            .foregroundStyle(.white)
            .rotationEffect(.degrees(heading ?? 0))
            .frame(width: 36, height: 36)
            .background(Color.blue, in: Circle())
            .overlay(Circle().stroke(.white, lineWidth: 3))
            .shadow(radius: 3)
    }
}

private struct TopBar: View {
    @Binding var sheet: MapScreen.Sheet?
    @Binding var satellite: Bool
    let follow: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button { sheet = .search } label: {
                HStack {
                    Image(systemName: "magnifyingglass")
                    Text("ابحث أو الصق إحداثيات أو رابط")
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .frame(height: 46)
                .background(.regularMaterial, in: Capsule())
            }
            .foregroundStyle(.secondary)
            RoundButton(icon: "location.fill", label: "موقعي على الخريطة", action: follow)
            RoundButton(icon: satellite ? "map" : "globe.asia.australia.fill", label: "شكل الخريطة") { satellite.toggle() }
            RoundButton(icon: "gearshape.fill", label: "الإعدادات") { sheet = .settings }
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }
}

struct RoundButton: View {
    let icon: String
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 46, height: 46)
                .background(.regularMaterial, in: Circle())
        }
        .foregroundStyle(.primary)
        .accessibilityLabel(label)
    }
}

extension View {
    /// تنبيه موحّد: العنوان، الحل، وزر يفتح LocalDevVPN لما يكون هو السبب.
    func alert(item: Binding<Problem?>) -> some View {
        modifier(ProblemAlert(problem: item))
    }
}

private struct ProblemAlert: ViewModifier {
    @Binding var problem: Problem?
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content.alert(
            problem?.title ?? "",
            isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } }),
            presenting: problem
        ) { item in
            if item.needsVPN {
                Button("حمّل LocalDevVPN") {
                    if let url = URL(string: "https://apps.apple.com/app/id6755608044") { openURL(url) }
                }
            }
            Button("تمام", role: .cancel) {}
        } message: { item in
            Text(item.fix + (item.detail.isEmpty ? "" : "\n\n\(item.detail)"))
        }
    }
}
