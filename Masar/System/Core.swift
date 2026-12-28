import Foundation
import MasarCore

/// خطأ مع شرح وحل يفهمه المستخدم.
struct Problem: Error, Identifiable, Equatable {
    let code: Int32
    let detail: String
    var id: String { "\(code)-\(detail)" }

    var needsSetup: Bool { code == 1 || code == 3 }
    var needsVPN: Bool { code == 2 }

    var title: String {
        switch code {
        case 1: "ملف الاقتران ناقص"
        case 2: "LocalDevVPN غير متصل"
        case 3: "ملف الاقتران ما عاد صالح"
        case 4, 5, 10: "ما تركّبت ملفات المطور"
        case 6: "وضع المطور مقفل"
        case 9: "بيانات غير صحيحة"
        default: "صار خطأ في الاتصال"
        }
    }

    var fix: String {
        switch code {
        case 1:
            detail.contains("old format")
                ? "هذا ملف اقتران قديم. سوّ ملف جديد من نوع Remote pairing ثم استورده."
                : "استورد ملف الاقتران من الإعدادات داخل التطبيق."
        case 2: "افتح تطبيق LocalDevVPN واضغط Connect، وتأكد إن الواي فاي شغال أول مرة، ثم حاول مرة ثانية."
        case 3: "يصير هذا إذا تغيّر رمز القفل أو انمسح الجهاز. سوّ ملف اقتران جديد واستورده."
        case 4, 5, 10: "تأكد من الإنترنت وإن الجهاز مفتوح القفل، ثم حاول مرة ثانية."
        case 6: "فعّله من الإعدادات ← الخصوصية والأمن ← وضع المطور، وأعد تشغيل الجهاز."
        case 9: "تأكد من النقاط والإعدادات."
        default: "افصل LocalDevVPN وشغّله من جديد. لو تكرر، أعد تشغيل الجهاز."
        }
    }
}

struct CoreStatus: Equatable {
    enum Link: Int32 { case off, connecting, connected, reconnecting }
    enum Motion: Int32 { case none, hold, route, wander, joystick }

    var link = Link.off
    var motion = Motion.none
    var position: Coordinate?
    var heading = 0.0
    var speed = 0.0
    var travelled = 0.0
    var total = 0.0
    var paused = false
    var finished = false
    var acknowledged: UInt64 = 0
    var errorCode: Int32 = 0

    var progress: Double { total > 0 ? min(1, travelled / total) : 0 }
}

/// غلاف Swift حول نواة Rust.
enum Core {
    private typealias ErrorSlot = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
    private static let queue = DispatchQueue(label: "masar.core", qos: .userInitiated, attributes: .concurrent)

    private static func take(_ pointer: UnsafeMutablePointer<CChar>?) -> String {
        guard let pointer else { return "" }
        defer { masar_string_free(pointer) }
        return String(cString: pointer)
    }

    private static func run(_ body: (ErrorSlot) -> Int32) -> Problem? {
        var message: UnsafeMutablePointer<CChar>?
        let code = body(&message)
        let detail = take(message)
        return code == 0 ? nil : Problem(code: code, detail: detail)
    }

    private static func background(_ work: @escaping @Sendable () -> Problem?) async throws {
        let problem = await withCheckedContinuation { (continuation: CheckedContinuation<Problem?, Never>) in
            queue.async { continuation.resume(returning: work()) }
        }
        if let problem { throw problem }
    }

    private static func check(_ code: Int32) throws {
        if code != 0 { throw Problem(code: code, detail: "") }
    }

    static func checkPairing(_ data: Data) throws {
        let problem = data.withUnsafeBytes { bytes in
            run { masar_pairing_check(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, $0) }
        }
        if let problem { throw problem }
    }

    static func configure(pairingFile: URL, address: String, port: UInt16) throws {
        if let problem = run({ masar_configure(pairingFile.path, address, port, $0) }) { throw problem }
    }

    static func connect() async throws {
        try await background { run { masar_connect($0) } }
    }

    static func mount(kind: Int32, folder: URL) async throws {
        try await background { run { masar_mount(kind, folder.path, $0) } }
    }

    static func stop() async throws {
        try await background { run { masar_stop($0) } }
    }

    static func hold(_ c: Coordinate) throws { try check(masar_hold(c.latitude, c.longitude)) }

    /// السرعات هنا كلها كم/س
    static func route(_ path: [Coordinate], speed: Double, mode: Repeat, natural: Bool) throws {
        let flat = path.flatMap { [$0.latitude, $0.longitude] }
        try check(masar_route(flat, path.count, speed / 3.6, Int32(mode.rawValue), natural))
    }

    static func wander(around c: Coordinate, radius: Double, speed: Double) throws {
        try check(masar_wander(c.latitude, c.longitude, radius, speed / 3.6))
    }

    static func joystick(from c: Coordinate, heading: Double, speed: Double) throws {
        try check(masar_joystick(c.latitude, c.longitude, heading, speed / 3.6))
    }

    static func setSpeed(_ speed: Double) { masar_set_speed(speed / 3.6) }
    static func pause(_ paused: Bool) { masar_pause(paused) }

    static func status() -> CoreStatus {
        var raw = MasarStatus()
        masar_status(&raw)
        var status = CoreStatus()
        status.link = .init(rawValue: raw.link) ?? .off
        status.motion = .init(rawValue: raw.motion) ?? .none
        status.position = raw.has_position ? Coordinate(latitude: raw.latitude, longitude: raw.longitude) : nil
        status.heading = raw.heading
        status.speed = raw.speed * 3.6
        status.travelled = raw.travelled
        status.total = raw.total
        status.paused = raw.paused
        status.finished = raw.finished
        status.acknowledged = raw.acknowledged
        status.errorCode = raw.error_code
        return status
    }

    // MARK: اقتران من الجهاز (iOS 27+)

    static func startPairing(name: String, output: URL) throws -> Data {
        var message: UnsafeMutablePointer<CChar>?
        guard let json = masar_pair_start(name, output.path, &message) else {
            throw Problem(code: 7, detail: take(message))
        }
        return Data(take(json).utf8)
    }

    static func pairingStatus() -> (stage: Int32, text: String) {
        var text: UnsafeMutablePointer<CChar>?
        let stage = masar_pair_status(&text)
        return (stage, take(text))
    }

    static func cancelPairing() { masar_pair_cancel() }

    // MARK: التشخيص

    /// سجل آخر خطوات الاتصال، للإرسال للمطوّر لما يصير خطأ.
    static func log() -> String { take(masar_log_read()) }
    static func clearLog() { masar_log_clear() }
}
