import Foundation

enum Travel: String, CaseIterable, Codable, Identifiable, Sendable {
    case walk, bike, car
    var id: String { rawValue }

    var title: String {
        switch self {
        case .walk: "مشي"
        case .bike: "دراجة"
        case .car: "سيارة"
        }
    }
    var icon: String {
        switch self {
        case .walk: "figure.walk"
        case .bike: "bicycle"
        case .car: "car.fill"
        }
    }
    /// كم/س
    var defaultSpeed: Double {
        switch self {
        case .walk: 5
        case .bike: 18
        case .car: 60
        }
    }
    var speedRange: ClosedRange<Double> {
        switch self {
        case .walk: 1...15
        case .bike: 5...45
        case .car: 10...160
        }
    }
}

enum Repeat: Int, CaseIterable, Codable, Identifiable, Sendable {
    case once = 0, loop = 1, pingPong = 2
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .once: "مرة وحدة"
        case .loop: "دوران"
        case .pingPong: "ذهاب وعودة"
        }
    }
}

struct Place: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var coordinate: Coordinate
}

struct SavedRoute: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var path: [Coordinate]
    var travel: Travel
}

enum Format {
    static func distance(_ meters: Double) -> String {
        meters < 1000 ? "\(Int(meters.rounded())) م" : String(format: "%.1f كم", meters / 1000)
    }

    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "—" }
        let minutes = Int((seconds / 60).rounded(.up))
        if minutes < 60 { return "\(minutes) د" }
        return minutes % 60 == 0 ? "\(minutes / 60) س" : "\(minutes / 60) س \(minutes % 60) د"
    }
}

/// تخزين بسيط بملفات JSON داخل مجلد التطبيق.
enum Store {
    static var folder: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Masar", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func load<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(name + ".json")) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func save<T: Encodable>(_ value: T, _ name: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: folder.appendingPathComponent(name + ".json"), options: .atomic)
    }
}
