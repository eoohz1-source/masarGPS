import CoreLocation
import MapKit
import Observation
import SwiftUI
import UserNotifications

extension Coordinate {
    var location: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
    init(_ c: CLLocationCoordinate2D) { self.init(latitude: c.latitude, longitude: c.longitude) }
}

@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    enum Panel { case home, route, wander, joystick }
    /// نتيجة مقارنة موقع النظام بالموقع المطلوب
    enum Proof: Equatable { case waiting, noPermission, confirmed(Double), mismatch(Double) }

    var panel = Panel.home
    var selected: Coordinate?
    var selectedName = "نقطة مختارة"
    var problem: Problem?
    var notice: String?
    private(set) var busy: String?
    private(set) var status = CoreStatus()
    private(set) var proof = Proof.waiting
    private(set) var hasPairing = false
    /// يطلب من الخريطة تتحرك لنقطة
    var focus: Coordinate?

    // المسار
    private(set) var waypoints: [Coordinate] = []
    private(set) var legs: [[Coordinate]] = []
    private(set) var isRouting = false
    var travel = Travel.walk { didSet { speed = travel.defaultSpeed; if followRoads { rebuildLegs() } } }
    var speed = Travel.walk.defaultSpeed { didSet { if isMoving { Core.setSpeed(speed) } } }
    var repeatMode = Repeat.once
    var natural = true
    var followRoads = true { didSet { rebuildLegs() } }
    var drawing = false
    /// المسار الشغال حالياً على الخريطة
    private(set) var activePath: [Coordinate] = []

    // عشوائي
    var radius = 500.0
    private(set) var wanderCenter: Coordinate?

    // محفوظات
    private(set) var places: [Place] = []
    private(set) var routes: [SavedRoute] = []
    private(set) var schedule: [ScheduleItem] = []
    var scheduleOn = false {
        didSet {
            guard oldValue != scheduleOn, loaded else { return }
            lastScheduleCheck = Date()
            persistSchedule()
        }
    }

    @ObservationIgnored let keepAlive = KeepAlive()
    @ObservationIgnored let pairer = Pairer()
    @ObservationIgnored private var lastScheduleCheck = Date()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var routing: Task<Void, Never>?
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var movedAt = Date.distantPast
    @ObservationIgnored private var working = false
    @ObservationIgnored private var triedRemount = false

    var path: [Coordinate] {
        legs.reduce(into: [Coordinate]()) { result, leg in
            result.append(contentsOf: result.last == leg.first ? leg.dropFirst() : leg[...])
        }
    }
    var isActive: Bool { status.motion != .none }
    var isMoving: Bool { [.route, .wander, .joystick].contains(status.motion) }

    private init() {
        places = Store.load([Place].self, "places") ?? []
        routes = Store.load([SavedRoute].self, "routes") ?? []
        schedule = Store.load([ScheduleItem].self, "schedule") ?? []
        scheduleOn = UserDefaults.standard.bool(forKey: "scheduleOn")
        // لو كان التطبيق مقفل وقت الموعد، نلحق عليه إذا ما مر أكثر من 15 دقيقة
        let saved = UserDefaults.standard.object(forKey: "scheduleCheck") as? Date ?? Date()
        lastScheduleCheck = max(saved, Date().addingTimeInterval(-15 * 60))
        loaded = true
        refreshPairing()
        keepAlive.onLocation = { [weak self] in self?.verify($0) }
        keepAlive.onAuthorization = { [weak self] _ in self?.refresh() }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.refresh()
                self?.runSchedule()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    // MARK: الحالة

    private func refresh() {
        let new = Core.status()
        if new != status { status = new }
        keepAlive.setRunning(isActive || scheduleOn || busy != nil || pairer.phase == .waiting || isShowingPin)
        if isActive, [.denied, .restricted].contains(keepAlive.authorization) { proof = .noPermission }
        // بعد إعادة تشغيل الجهاز تنمسح ملفات المطور: نعيد التركيب لحالنا
        if status.link == .connected { triedRemount = false }
        if isActive, status.link == .off, [4, 5].contains(status.errorCode), !working, !triedRemount {
            triedRemount = true
            perform { try await self.connect() }
        }
    }

    private var isShowingPin: Bool {
        if case .pin = pairer.phase { true } else { false }
    }

    private func verify(_ location: CLLocation) {
        guard let target = status.position, isActive, status.link == .connected,
              location.timestamp > movedAt else { return }
        let gap = Coordinate(location.coordinate).distance(to: target)
        let allowed = max(60, status.speed / 3.6 * 5)
        if gap <= allowed {
            proof = .confirmed(gap)
        } else if Date().timeIntervalSince(movedAt) > 8 {
            proof = .mismatch(gap)
        }
    }

    func refreshPairing() {
        if !PairingFile.exists { PairingFile.adoptFromDocuments() }
        hasPairing = PairingFile.exists
    }

    // MARK: التنفيذ

    private func perform(_ work: @escaping @MainActor () async throws -> Void) {
        guard !working else { return }
        working = true
        Task {
            defer {
                working = false
                busy = nil
                refresh()
            }
            do {
                try await work()
            } catch let problem as Problem {
                self.problem = problem
            } catch {
                self.problem = Problem(code: 7, detail: error.localizedDescription)
            }
        }
    }

    private func connect() async throws {
        try await Connector.connect { [weak self] in self?.busy = $0 }
    }

    /// كل أنواع الحركة تمر من هنا: نتصل، نبدأ، ونصفّر التأكيد.
    private func begin(path: [Coordinate] = [], center: Coordinate? = nil, _ start: @escaping () throws -> Void) {
        keepAlive.requestPermission()
        perform {
            try await self.connect()
            try start()
            self.activePath = path
            self.wanderCenter = center
            self.proof = .waiting
            self.movedAt = Date()
        }
    }

    func teleport(to c: Coordinate) { begin { try Core.hold(c) } }

    func startRoute(_ path: [Coordinate]? = nil) {
        let path = path ?? self.path
        guard path.count > 1 else {
            problem = Problem(code: 9, detail: "route needs two points")
            return
        }
        let (speed, mode, natural) = (speed, repeatMode, natural)
        drawing = false
        begin(path: path) { try Core.route(path, speed: speed, mode: mode, natural: natural) }
    }

    func startWander() {
        guard let center = selected ?? status.position else { return }
        let (radius, speed) = (radius, speed)
        begin(center: center) { try Core.wander(around: center, radius: radius, speed: speed) }
    }

    func startJoystick() {
        guard let origin = status.position ?? selected else { return }
        begin { try Core.joystick(from: origin, heading: 0, speed: 0) }
    }

    /// `strength` من 0 إلى 1
    func steer(heading: Double, strength: Double) {
        guard status.motion == .joystick, let position = status.position else { return }
        try? Core.joystick(from: position, heading: heading, speed: speed * strength)
    }

    func togglePause() {
        Core.pause(!status.paused)
        refresh()
    }

    func stop() {
        perform {
            self.busy = "ترجيع موقعك الحقيقي…"
            try await Core.stop()
            self.activePath = []
            self.wanderCenter = nil
            self.proof = .waiting
        }
    }

    // MARK: بناء المسار

    func tapped(_ c: Coordinate) {
        if panel == .route {
            addWaypoint(c)
        } else {
            selected = c
            selectedName = "نقطة مختارة"
        }
    }

    func addWaypoint(_ c: Coordinate) {
        guard !waypoints.isEmpty || legs.isEmpty else {
            notice = "عندك مسار جاهز. اضغط «امسح» قبل ما تضيف نقاط جديدة"
            return
        }
        guard waypoints.count < 50 else {
            notice = "الحد 50 نقطة للمسار"
            return
        }
        waypoints.append(c)
        rebuildLegs(from: max(0, waypoints.count - 2))
    }

    func undoWaypoint() {
        guard !waypoints.isEmpty else {
            clearRoute()
            return
        }
        waypoints.removeLast()
        legs = Array(legs.prefix(max(0, waypoints.count - 1)))
    }

    func clearRoute() {
        routing?.cancel()
        isRouting = false
        waypoints = []
        legs = []
        drawing = false
    }

    /// مسار جاهز (رسم باليد أو GPX أو محفوظ) بدون نقاط توقف.
    func setPath(_ path: [Coordinate]) {
        clearRoute()
        guard path.count > 1 else { return }
        legs = [path]
        panel = .route
        focus = path[0]
    }

    private func rebuildLegs(from first: Int = 0) {
        // المسار المرسوم أو المستورد ما له نقاط، فما نلمسه
        guard waypoints.count > 1 else {
            if waypoints.count == 1 { legs = [] }
            return
        }
        routing?.cancel()
        let first = min(first, legs.count)
        let points = waypoints
        legs = Array(legs.prefix(first))
        guard followRoads else {
            legs += (first..<points.count - 1).map { [points[$0], points[$0 + 1]] }
            isRouting = false
            return
        }
        isRouting = true
        let type: MKDirectionsTransportType = travel == .car ? .automobile : .walking
        routing = Task {
            var missing = false
            for i in first..<points.count - 1 {
                let leg = await Self.road(from: points[i], to: points[i + 1], type: type)
                if Task.isCancelled { return }
                missing = missing || leg == nil
                legs.append(leg ?? [points[i], points[i + 1]])
            }
            isRouting = false
            if missing { notice = "ما لقينا طريق لجزء من المسار، فخليناه خط مستقيم" }
        }
    }

    private static func road(from: Coordinate, to: Coordinate, type: MKDirectionsTransportType) async -> [Coordinate]? {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: from.location))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: to.location))
        request.transportType = type
        guard let line = try? await MKDirections(request: request).calculate().routes.first?.polyline else { return nil }
        var points = [CLLocationCoordinate2D](repeating: CLLocationCoordinate2D(), count: line.pointCount)
        line.getCoordinates(&points, range: NSRange(location: 0, length: line.pointCount))
        return points.count > 1 ? points.map { Coordinate($0) } : nil
    }

    // MARK: المحفوظات

    func savePlace(_ name: String, _ c: Coordinate) {
        places.insert(Place(name: name.isEmpty ? c.text : name, coordinate: c), at: 0)
        Store.save(places, "places")
    }

    func deletePlaces(_ offsets: IndexSet) {
        places.remove(atOffsets: offsets)
        Store.save(places, "places")
    }

    func saveRoute(_ name: String) {
        guard path.count > 1 else { return }
        routes.insert(SavedRoute(name: name.isEmpty ? "مسار \(routes.count + 1)" : name, path: path, travel: travel), at: 0)
        Store.save(routes, "routes")
    }

    func deleteRoutes(_ offsets: IndexSet) {
        routes.remove(atOffsets: offsets)
        Store.save(routes, "routes")
    }

    func open(_ route: SavedRoute) {
        travel = route.travel
        setPath(route.path)
    }

    func open(_ url: URL) {
        if url.pathExtension.lowercased() == "gpx" {
            importGPX(url)
        } else {
            importPairing(url)
        }
    }

    func importGPX(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let path = (try? Data(contentsOf: url)).map(GPX.read) ?? []
        if path.isEmpty {
            notice = "الملف ما فيه مسار GPX مقروء"
        } else {
            setPath(path)
        }
    }

    func importPairing(_ url: URL) {
        do {
            try PairingFile.importFile(url)
            hasPairing = true
            notice = "تم حفظ ملف الاقتران ✓"
        } catch let problem as Problem {
            self.problem = problem
        } catch {
            problem = Problem(code: 1, detail: error.localizedDescription)
        }
    }

    // MARK: الجدولة

    func upsert(_ item: ScheduleItem) {
        if let index = schedule.firstIndex(where: { $0.id == item.id }) {
            schedule[index] = item
        } else {
            schedule.append(item)
        }
        schedule.sort { ($0.hour, $0.minute) < ($1.hour, $1.minute) }
        lastScheduleCheck = Date()
        persistSchedule()
    }

    func deleteSchedule(_ offsets: IndexSet) {
        schedule.remove(atOffsets: offsets)
        persistSchedule()
    }

    private func persistSchedule() {
        Store.save(schedule, "schedule")
        UserDefaults.standard.set(scheduleOn, forKey: "scheduleOn")
        UserDefaults.standard.set(lastScheduleCheck, forKey: "scheduleCheck")
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        guard scheduleOn else { return }
        keepAlive.requestPermission()
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        for item in schedule where item.enabled {
            let days: [Int?] = item.weekdays.isEmpty ? [nil] : item.weekdays.map { $0 }
            for day in days {
                var when = DateComponents(hour: item.hour, minute: item.minute)
                when.weekday = day
                let content = UNMutableNotificationContent()
                content.title = "حان موعد «\(item.name)»"
                content.body = "لو كان مسار مقفل، افتحه عشان يتنفذ الموعد."
                center.add(UNNotificationRequest(
                    identifier: "\(item.id)-\(day ?? 0)", content: content,
                    trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: true)
                ))
            }
        }
    }

    private func runSchedule() {
        guard scheduleOn, !working else { return }
        let now = Date()
        // الساعة ترجع لورا لو تغيّرت المنطقة الزمنية يدوياً
        if now < lastScheduleCheck { lastScheduleCheck = now }
        guard now.timeIntervalSince(lastScheduleCheck) >= 1 else { return }
        let item = schedule.due(after: lastScheduleCheck, through: now)
        lastScheduleCheck = now
        guard let item else {
            if Int(now.timeIntervalSince1970) % 30 == 0 { UserDefaults.standard.set(now, forKey: "scheduleCheck") }
            return
        }
        UserDefaults.standard.set(now, forKey: "scheduleCheck")
        if let coordinate = item.coordinate { teleport(to: coordinate) } else { stop() }
    }
}
