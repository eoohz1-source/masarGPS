import SwiftUI

/// اللوحة السفلية: تتبدل حسب الوضع، وفوقها حالة الموقع لما يكون شغال.
struct ControlPanel: View {
    @Environment(AppModel.self) private var model
    @Binding var sheet: MapScreen.Sheet?
    let mapHeading: Double

    var body: some View {
        VStack(spacing: 10) {
            if let busy = model.busy {
                Card {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(busy).font(.subheadline)
                        Spacer()
                    }
                }
            }
            if model.isActive { StatusCard() }
            Card {
                switch model.panel {
                case .home: HomePanel(sheet: $sheet)
                case .route: RoutePanel()
                case .wander: WanderPanel()
                case .joystick: JoystickPanel(mapHeading: mapHeading)
                }
            }
        }
        .animation(.snappy, value: model.panel)
        .animation(.snappy, value: model.isActive)
    }
}

struct Card<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// حالة حية + تأكيد من iOS نفسه إن الموقع تغيّر.
private struct StatusCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let status = model.status
        Card {
            VStack(spacing: 10) {
                HStack {
                    proof
                    Spacer()
                    if let position = status.position {
                        Text(position.display).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                if status.motion == .route {
                    ProgressView(value: status.progress)
                    HStack {
                        Text(status.finished ? "وصلت" : "\(Format.distance(status.travelled)) من \(Format.distance(status.total))")
                        Spacer()
                        if !status.finished, status.speed > 0.1 {
                            Text("باقي \(Format.duration((status.total - status.travelled) / (status.speed / 3.6)))")
                        }
                        Text("\(Int(status.paused ? 0 : status.speed.rounded())) كم/س")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    if model.isMoving, !status.finished {
                        Button(action: model.togglePause) {
                            Label(status.paused ? "كمّل" : "وقّف مؤقت", systemImage: status.paused ? "play.fill" : "pause.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    Button(role: .destructive, action: model.stop) {
                        Label("رجّع موقعي الحقيقي", systemImage: "location.slash.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .controlSize(.large)
                .font(.subheadline.weight(.semibold))
            }
        }
    }

    @ViewBuilder private var proof: some View {
        if model.status.link != .connected {
            Label("يعيد الاتصال…", systemImage: "arrow.triangle.2.circlepath").foregroundStyle(.orange).font(.footnote.bold())
        } else {
            switch model.proof {
            case .waiting:
                Label("ينتظر تأكيد النظام…", systemImage: "hourglass").foregroundStyle(.secondary).font(.footnote)
            case .noPermission:
                Label("اسمح بالموقع عشان نتأكد", systemImage: "questionmark.circle").foregroundStyle(.orange).font(.footnote)
            case .confirmed:
                Label("مؤكد: الجهاز كله على الموقع الجديد", systemImage: "checkmark.seal.fill").foregroundStyle(.green).font(.footnote.bold())
            case .mismatch(let gap):
                Label("النظام بعيد عن الهدف \(Format.distance(gap))", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.footnote.bold())
            }
        }
    }
}

private struct HomePanel: View {
    @Environment(AppModel.self) private var model
    @Binding var sheet: MapScreen.Sheet?
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        VStack(spacing: 12) {
            if !model.hasPairing {
                Button { sheet = .setup } label: {
                    Label("كمّل التجهيز لأول مرة", systemImage: "wand.and.stars").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            if let c = model.selected {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.selectedName).font(.headline).lineLimit(1)
                        Text(c.display).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        name = model.selectedName == "نقطة مختارة" ? "" : model.selectedName
                        naming = true
                    } label: {
                        Image(systemName: "star").font(.title3)
                    }
                    .accessibilityLabel("احفظ المكان")
                }
                if model.hasPairing {
                    Button { model.teleport(to: c) } label: {
                        Label("انقل الجهاز هنا", systemImage: "location.fill").bold().frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(model.busy != nil)
                }
            } else {
                Text("اضغط على الخريطة عشان تختار نقطة").font(.subheadline).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Tile(title: "مسار", icon: "point.topleft.down.to.point.bottomright.curvepath") { model.panel = .route }
                Tile(title: "عشوائي", icon: "figure.walk.motion") { model.panel = .wander }
                Tile(title: "عصا تحكم", icon: "gamecontroller.fill") { model.panel = .joystick }
                Tile(title: "جدولة", icon: "calendar.badge.clock", active: model.scheduleOn) { sheet = .schedule }
                Tile(title: "محفوظات", icon: "star.fill") { sheet = .places }
            }
        }
        .alert("احفظ المكان", isPresented: $naming) {
            TextField("الاسم", text: $name)
            Button("حفظ") { if let c = model.selected { model.savePlace(name, c) } }
            Button("إلغاء", role: .cancel) {}
        }
    }
}

private struct Tile: View {
    let title: String
    let icon: String
    var active = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.title3).frame(height: 24)
                Text(title).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(active ? Color.brand.opacity(0.25) : Color.primary.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .foregroundStyle(.primary)
    }
}

private struct PanelHeader: View {
    @Environment(AppModel.self) private var model
    let title: String
    var body: some View {
        HStack {
            Text(title).font(.headline)
            Spacer()
            Button {
                model.drawing = false
                model.panel = .home
            } label: {
                Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary)
            }
            .accessibilityLabel("إغلاق")
        }
    }
}

private struct SpeedControl: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        VStack(spacing: 6) {
            Picker("وسيلة التنقل", selection: $model.travel) {
                ForEach(Travel.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
            }
            .pickerStyle(.segmented)
            HStack {
                Image(systemName: "gauge.with.needle").foregroundStyle(.secondary)
                Slider(value: $model.speed, in: model.travel.speedRange, step: 1)
                Text("\(Int(model.speed)) كم/س").font(.footnote.monospacedDigit()).frame(width: 70, alignment: .trailing)
            }
        }
    }
}

private struct RoutePanel: View {
    @Environment(AppModel.self) private var model
    @State private var naming = false
    @State private var name = ""
    @State private var export: URL?

    var body: some View {
        @Bindable var model = model
        let path = model.path
        let length = Coordinate.length(of: path)
        VStack(spacing: 10) {
            PanelHeader(title: "مسار الحركة")
            Text(hint(path: path, length: length))
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Chip(title: "ارسم", icon: "scribble.variable", active: model.drawing) {
                    if !model.drawing { model.clearRoute() }
                    model.drawing.toggle()
                }
                Chip(title: "على الشوارع", icon: "road.lanes", active: model.followRoads) { model.followRoads.toggle() }
                Chip(title: "تراجع", icon: "arrow.uturn.backward") { model.undoWaypoint() }
                Chip(title: "امسح", icon: "trash") { model.clearRoute() }
            }
            SpeedControl()
            Picker("التكرار", selection: $model.repeatMode) {
                ForEach(Repeat.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Toggle("سرعة طبيعية (تزيد وتنقص شوي)", isOn: $model.natural).font(.subheadline)
            HStack(spacing: 10) {
                Button { model.startRoute() } label: {
                    Label("ابدأ المسار", systemImage: "play.fill").bold().frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(path.count < 2 || model.isRouting || model.busy != nil)
                Button { name = ""; naming = true } label: { Image(systemName: "star") }
                    .buttonStyle(.bordered)
                    .disabled(path.count < 2)
                    .accessibilityLabel("احفظ المسار")
                if let export {
                    ShareLink(item: export) { Image(systemName: "square.and.arrow.up") }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("صدّر GPX")
                }
            }
            .controlSize(.large)
        }
        .onChange(of: path, initial: true) { _, new in export = Self.file(for: new) }
        .alert("احفظ المسار", isPresented: $naming) {
            TextField("الاسم", text: $name)
            Button("حفظ") { model.saveRoute(name) }
            Button("إلغاء", role: .cancel) {}
        }
    }

    private func hint(path: [Coordinate], length: Double) -> String {
        if model.drawing { return "ارسم المسار بإصبعك على الخريطة" }
        if model.isRouting { return "يحسب الطريق…" }
        if path.count > 1 { return "\(Format.distance(length)) • حوالي \(Format.duration(length / (model.speed / 3.6)))" }
        return model.waypoints.isEmpty ? "اضغط نقطة البداية على الخريطة" : "اضغط النقطة التالية"
    }

    private static func file(for path: [Coordinate]) -> URL? {
        guard path.count > 1 else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Masar.gpx")
        return (try? GPX.write(path).write(to: url)) == nil ? nil : url
    }
}

private struct Chip: View {
    let title: String
    let icon: String
    var active = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.body).frame(height: 20)
                Text(title).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(active ? Color.brand : Color.primary.opacity(0.07),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .foregroundStyle(active ? Color.white : Color.primary)
        }
    }
}

private struct WanderPanel: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        VStack(spacing: 10) {
            PanelHeader(title: "حركة عشوائية")
            Text(model.selected == nil && model.status.position == nil
                ? "اضغط على الخريطة عشان تحدد مركز الدائرة"
                : "يتحرك داخل الدائرة بمنحنيات ناعمة وما يطلع منها")
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Picker("النطاق", selection: $model.radius) {
                Text("200 م").tag(200.0)
                Text("500 م").tag(500.0)
                Text("1 كم").tag(1000.0)
                Text("2 كم").tag(2000.0)
            }
            .pickerStyle(.segmented)
            SpeedControl()
            Button(action: model.startWander) {
                Label("ابدأ الحركة", systemImage: "play.fill").bold().frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled((model.selected == nil && model.status.position == nil) || model.busy != nil)
        }
    }
}

private struct JoystickPanel: View {
    @Environment(AppModel.self) private var model
    let mapHeading: Double

    var body: some View {
        VStack(spacing: 12) {
            PanelHeader(title: "عصا التحكم")
            SpeedControl()
            if model.status.motion == .joystick {
                Joystick { angle, strength in
                    model.steer(heading: (angle + mapHeading).truncatingRemainder(dividingBy: 360), strength: strength)
                }
            } else {
                Text(model.selected == nil && model.status.position == nil
                    ? "اضغط على الخريطة عشان تحدد نقطة البداية"
                    : "تبدأ من مكانك الحالي أو النقطة المختارة")
                    .font(.footnote).foregroundStyle(.secondary)
                Button(action: model.startJoystick) {
                    Label("شغّل العصا", systemImage: "gamecontroller.fill").bold().frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled((model.selected == nil && model.status.position == nil) || model.busy != nil)
            }
        }
    }
}

/// يرجّع الزاوية (0 = فوق، مع عقارب الساعة) والقوة من 0 إلى 1.
private struct Joystick: View {
    let onMove: (Double, Double) -> Void
    @State private var offset = CGSize.zero
    private let reach = 55.0

    var body: some View {
        ZStack {
            Circle().fill(Color.primary.opacity(0.07)).overlay(Circle().stroke(Color.primary.opacity(0.15)))
            Circle().fill(Color.brand).frame(width: 58, height: 58).shadow(radius: 4).offset(offset)
        }
        .frame(width: 150, height: 150)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    let (x, y) = (Double(drag.translation.width), Double(drag.translation.height))
                    let length = (x * x + y * y).squareRoot()
                    let scale = length > reach ? reach / length : 1
                    offset = CGSize(width: x * scale, height: y * scale)
                    guard length > 6 else { return }
                    let angle = atan2(x, -y) * 180 / .pi
                    onMove(angle < 0 ? angle + 360 : angle, min(1, length / reach))
                }
                .onEnded { _ in
                    withAnimation(.spring) { offset = .zero }
                    onMove(0, 0)
                }
        )
        // عشان يمين العصا يبقى يمين حتى والواجهة عربية
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityLabel("عصا التحكم")
    }
}
