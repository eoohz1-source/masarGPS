import MapKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: البحث

struct SearchSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [MKMapItem] = []
    @State private var searching = false
    @State private var empty = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            List {
                if let c = Coordinate.parse(query) {
                    Button { choose("نقطة مختارة", c) } label: {
                        Label(c.display, systemImage: "mappin.and.ellipse")
                    }
                }
                ForEach(results, id: \.self) { item in
                    Button { choose(item.name ?? "مكان", Coordinate(item.placemark.coordinate)) } label: {
                        VStack(alignment: .leading) {
                            Text(item.name ?? "مكان").foregroundStyle(.primary)
                            Text(item.placemark.title ?? "").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if searching { ProgressView().frame(maxWidth: .infinity) }
                if empty { Text("ما لقينا نتائج").foregroundStyle(.secondary) }
            }
            .safeAreaInset(edge: .top) {
                HStack {
                    TextField("اسم مكان، إحداثيات، أو رابط خرائط", text: $query)
                        .focused($focused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .onSubmit(search)
                    PasteButton(payloadType: String.self) { strings in
                        guard let text = strings.first else { return }
                        Task { @MainActor in
                            query = text
                            search()
                        }
                    }
                    .labelStyle(.iconOnly)
                    .buttonBorderShape(.capsule)
                }
                .padding(12)
                .background(.regularMaterial)
            }
            .navigationTitle("بحث")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { CloseButton() }
            .onAppear { focused = true }
        }
    }

    private func choose(_ name: String, _ c: Coordinate) {
        if model.panel == .route {
            model.addWaypoint(c)
        } else {
            model.selected = c
            model.selectedName = name
        }
        model.focus = c
        dismiss()
    }

    private func search() {
        guard Coordinate.parse(query) == nil, !query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        searching = true
        empty = false
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        Task {
            results = (try? await MKLocalSearch(request: request).start().mapItems) ?? []
            empty = results.isEmpty
            searching = false
        }
    }
}

struct CloseButton: ToolbarContent {
    @Environment(\.dismiss) private var dismiss
    var body: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) { Button("إغلاق") { dismiss() } }
    }
}

// MARK: المحفوظات

struct PlacesSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false

    var body: some View {
        NavigationStack {
            List {
                Section("أماكن") {
                    if model.places.isEmpty { Text("اختر نقطة واضغط النجمة عشان تحفظها").foregroundStyle(.secondary) }
                    ForEach(model.places) { place in
                        Button {
                            model.panel = .home
                            model.selected = place.coordinate
                            model.selectedName = place.name
                            model.focus = place.coordinate
                            dismiss()
                        } label: {
                            VStack(alignment: .leading) {
                                Text(place.name).foregroundStyle(.primary)
                                Text(place.coordinate.display).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete(perform: model.deletePlaces)
                }
                Section("مسارات") {
                    ForEach(model.routes) { route in
                        Button {
                            model.open(route)
                            dismiss()
                        } label: {
                            HStack {
                                Image(systemName: route.travel.icon)
                                Text(route.name).foregroundStyle(.primary)
                                Spacer()
                                Text(Format.distance(Coordinate.length(of: route.path))).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete(perform: model.deleteRoutes)
                    Button { importing = true } label: { Label("استورد مسار GPX", systemImage: "square.and.arrow.down") }
                }
            }
            .navigationTitle("المحفوظات")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { CloseButton() }
            .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "gpx") ?? .xml, .xml]) { result in
                if case .success(let url) = result {
                    dismiss()
                    model.importGPX(url)
                }
            }
        }
    }
}

// MARK: الجدولة

struct ScheduleSheet: View {
    @Environment(AppModel.self) private var model
    @State private var editing: ScheduleItem?

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            List {
                Section {
                    Toggle("تفعيل الجدولة", isOn: $model.scheduleOn)
                } footer: {
                    Text("خلّ مسار مفتوح بالخلفية (لا تسحبه من التطبيقات المفتوحة) عشان المواعيد تتنفذ لحالها. استهلاك البطارية يزيد شوي.")
                }
                Section("المواعيد") {
                    if model.schedule.isEmpty { Text("لا توجد مواعيد").foregroundStyle(.secondary) }
                    ForEach(model.schedule) { item in
                        Button { editing = item } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(item.name).foregroundStyle(.primary)
                                    Text(item.daysText).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(item.timeText).font(.title3.monospacedDigit()).foregroundStyle(item.enabled ? .primary : .tertiary)
                            }
                        }
                    }
                    .onDelete(perform: model.deleteSchedule)
                    Button {
                        editing = ScheduleItem(name: model.selected == nil ? "" : model.selectedName, coordinate: model.selected)
                    } label: {
                        Label("إضافة موعد", systemImage: "plus.circle.fill")
                    }
                }
            }
            .navigationTitle("الجدولة")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { CloseButton() }
            .sheet(item: $editing) { ScheduleEditor(item: $0) }
        }
    }
}

private struct ScheduleEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var item: ScheduleItem
    @State private var typed = ""

    private var time: Binding<Date> {
        Binding {
            Calendar.current.date(bySettingHour: item.hour, minute: item.minute, second: 0, of: Date()) ?? Date()
        } set: { date in
            item.hour = Calendar.current.component(.hour, from: date)
            item.minute = Calendar.current.component(.minute, from: date)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("الاسم", text: $item.name)
                DatePicker("الوقت", selection: time, displayedComponents: .hourAndMinute)
                Toggle("مفعّل", isOn: $item.enabled)
                Section("وش يسوي؟") {
                    HStack {
                        Text(item.coordinate == nil ? "يرجّع الموقع الحقيقي" : "ينقل الجهاز إلى")
                        Spacer()
                        Text(item.coordinate?.display ?? "").foregroundStyle(.secondary).font(.footnote.monospacedDigit())
                    }
                    Menu("اختر من المحفوظات") {
                        ForEach(model.places) { place in
                            Button(place.name) {
                                item.coordinate = place.coordinate
                                if item.name.isEmpty { item.name = place.name }
                            }
                        }
                        if let c = model.selected { Button("النقطة المختارة على الخريطة") { item.coordinate = c } }
                        Button("الموقع الحقيقي") { item.coordinate = nil }
                    }
                    TextField("أو الصق إحداثيات / رابط", text: $typed)
                        .autocorrectionDisabled()
                        .onChange(of: typed) { _, text in
                            if let c = Coordinate.parse(text) { item.coordinate = c }
                        }
                }
                Section("الأيام (بدون اختيار = كل يوم)") {
                    ForEach(1...7, id: \.self) { day in
                        Button {
                            if item.weekdays.remove(day) == nil { item.weekdays.insert(day) }
                        } label: {
                            HStack {
                                Text(ScheduleItem.dayNames[day - 1]).foregroundStyle(.primary)
                                Spacer()
                                if item.weekdays.contains(day) { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
            }
            .navigationTitle("موعد")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("إلغاء") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("حفظ") {
                        if item.name.isEmpty { item.name = item.coordinate == nil ? "الموقع الحقيقي" : "موعد" }
                        model.upsert(item)
                        dismiss()
                    }
                }
            }
        }
        .tint(Color.brand)
    }
}

// MARK: التجهيز

struct SetupSheet: View {
    var body: some View {
        NavigationStack { SetupList().toolbar { CloseButton() } }
    }
}

struct SetupList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var importing = false

    var body: some View {
        @Bindable var model = model
        List {
            Section("1. LocalDevVPN") {
                Text("تطبيق مجاني يخلي الآيفون يكلّم نفسه. ما يرسل بياناتك لأي مكان. ثبّته واضغط Connect.")
                link("افتحه في App Store", "https://apps.apple.com/app/id6755608044")
            }
            Section("2. وضع المطور") {
                Text("الإعدادات ← الخصوصية والأمن ← وضع المطور ← تشغيل، ثم أعد تشغيل الجهاز.")
            }
            Section("3. ملف الاقتران") {
                if model.hasPairing {
                    Label("موجود وجاهز", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
                if Pairer.supported { onDevice }
                Text("من الكمبيوتر: شغّل idevice_pair، وصّل الآيفون بالسلك، اختر Remote pairing ثم Create ثم Save to file، وأرسل الملف للآيفون.")
                link("حمّل idevice_pair", "https://github.com/jkcoxson/idevice_pair/releases")
                Button { importing = true } label: { Label("استورد ملف الاقتران", systemImage: "square.and.arrow.down") }
                Text("الملف مثل مفتاح جهازك، لا ترسله لأحد.").font(.footnote).foregroundStyle(.orange)
            }
            Section("4. جرّب") {
                Text("ارجع للخريطة، اختر نقطة، واضغط «انقل الجهاز هنا». أول مرة تنزل ملفات المطور (حوالي 20 م.ب). إذا طلعت لك علامة «مؤكد» الخضراء فالموقع تغيّر بالجهاز كامل.")
            }
        }
        .navigationTitle("التجهيز لأول مرة")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result { model.importPairing(url) }
        }
        .alert(item: $model.problem)
        .onChange(of: model.pairer.phase) { _, phase in
            if phase == .done { model.refreshPairing() }
        }
        .onDisappear {
            if !model.hasPairing { model.pairer.cancel() }
        }
    }

    @ViewBuilder private var onDevice: some View {
        switch model.pairer.phase {
        case .idle, .done:
            Button { model.pairer.start() } label: { Label("اقتران من هذا الجهاز بدون كمبيوتر", systemImage: "iphone.radiowaves.left.and.right") }
        case .waiting:
            VStack(alignment: .leading, spacing: 6) {
                HStack { ProgressView(); Text("ينتظر الاقتران…").bold() }
                Text("روح الإعدادات ← الخصوصية والأمن ← وضع المطور، واختر Pair with \(Pairer.hostName). بيوصلك الرمز بإشعار.")
            }
        case .pin(let pin):
            VStack(alignment: .leading) {
                Text("اكتب هذا الرمز في الإعدادات:")
                Text(pin).font(.largeTitle.monospacedDigit().bold())
            }
        case .failed(let reason):
            VStack(alignment: .leading, spacing: 6) {
                Text("ما تم الاقتران").bold().foregroundStyle(.red)
                Text(reason).font(.footnote).foregroundStyle(.secondary)
                Button("حاول مرة ثانية") { model.pairer.start() }
            }
        }
    }

    private func link(_ title: String, _ address: String) -> some View {
        Button {
            if let url = URL(string: address) { openURL(url) }
        } label: {
            Label(title, systemImage: "arrow.up.forward.app")
        }
    }
}

// MARK: الإعدادات

struct SettingsSheet: View {
    @Environment(AppModel.self) private var model
    @AppStorage("address") private var address = ""
    @AppStorage("port") private var port = 0
    @State private var confirming = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink("التجهيز وملف الاقتران") { SetupList() }
                }
                Section("الاتصال") {
                    row("الحالة", linkText)
                    row("مرات أكدها iOS", "\(model.status.acknowledged)")
                    HStack {
                        Text("عنوان LocalDevVPN")
                        TextField(Connector.defaultAddress, text: $address)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.numbersAndPunctuation)
                            .autocorrectionDisabled()
                    }
                    if port != 0 { Button("رجّع المنفذ الافتراضي (الحالي \(String(port)))") { port = 0 } }
                }
                Section("مهم تعرف") {
                    Text("بعض التطبيقات تقدر تكتشف إن الموقع محاكى، لأن iOS نفسه يعلّم عليه، ومسار ما يخفي هذا الشي.")
                    Text("موقعك المشترك مع العائلة وتطبيقات التوصيل والملاحة والطوارئ بتشوف الموقع المحاكى، فرجّع موقعك الحقيقي بعد ما تخلص.")
                }
                Section("التشخيص") {
                    NavigationLink { DiagnosticsView() } label: {
                        Label("سجل التشخيص", systemImage: "stethoscope")
                    }
                    Text("لو وقف الاتصال عند خطوة، افتح السجل وأرسله للمطوّر عشان نعرف السبب بالضبط.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if model.hasPairing {
                    Section {
                        Button("احذف ملف الاقتران", role: .destructive) { confirming = true }
                    }
                }
            }
            .navigationTitle("الإعدادات")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { CloseButton() }
            .confirmationDialog("تحذف ملف الاقتران؟", isPresented: $confirming, titleVisibility: .visible) {
                Button("احذف", role: .destructive) {
                    PairingFile.remove()
                    model.refreshPairing()
                }
            }
        }
    }

    private var linkText: String {
        switch model.status.link {
        case .off: "غير متصل"
        case .connecting: "يتصل…"
        case .connected: "متصل"
        case .reconnecting: "يعيد الاتصال…"
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary)
        }
    }
}


// MARK: سجل التشخيص

struct DiagnosticsView: View {
    @State private var text = Core.log()

    var body: some View {
        List {
            Section {
                Button {
                    UIPasteboard.general.string = text.isEmpty ? "(السجل فاضي)" : text
                } label: {
                    Label("انسخ السجل", systemImage: "doc.on.doc")
                }
                ShareLink(item: text.isEmpty ? "(السجل فاضي)" : text) {
                    Label("أرسل السجل", systemImage: "square.and.arrow.up")
                }
                Button("امسح السجل", role: .destructive) {
                    Core.clearLog()
                    text = Core.log()
                }
            }
            Section("آخر خطوات الاتصال") {
                if text.isEmpty {
                    Text("فاضي حالياً. جرّب تتصل ثم ارجع هنا واضغط «حدّث».")
                        .foregroundStyle(.secondary)
                } else {
                    Text(text)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                }
            }
        }
        .navigationTitle("سجل التشخيص")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("حدّث") { text = Core.log() }
            }
        }
    }
}
