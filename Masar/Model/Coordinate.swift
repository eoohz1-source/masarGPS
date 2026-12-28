import Foundation

struct Coordinate: Codable, Hashable, Sendable {
    var latitude: Double
    var longitude: Double

    var isValid: Bool {
        latitude.isFinite && longitude.isFinite && abs(latitude) <= 90 && abs(longitude) <= 180
    }

    var text: String {
        String(format: "%.5f, %.5f", locale: Locale(identifier: "en_US_POSIX"), latitude, longitude)
    }

    /// للعرض داخل نص عربي بدون ما ينقلب ترتيب خط العرض والطول
    var display: String { "\u{2066}" + text + "\u{2069}" }

    func distance(to other: Coordinate) -> Double {
        let toRadians = Double.pi / 180
        let lat1 = latitude * toRadians, lat2 = other.latitude * toRadians
        let dLat = lat2 - lat1
        let dLon = (other.longitude - longitude) * toRadians
        let h = pow(sin(dLat / 2), 2) + cos(lat1) * cos(lat2) * pow(sin(dLon / 2), 2)
        return 2 * 6_371_008.8 * asin(min(1, sqrt(h)))
    }

    static func length(of path: [Coordinate]) -> Double {
        zip(path, path.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) }
    }

    /// يفهم الإحداثيات الملصوقة: "21.4, 40.5" أو أرقام عربية أو رابط خرائط Google / Apple.
    static func parse(_ raw: String) -> Coordinate? {
        var text = ""
        for scalar in raw.unicodeScalars {
            switch scalar.value {
            case 0x0660...0x0669: text.unicodeScalars.append(Unicode.Scalar(scalar.value - 0x0660 + 0x30)!)
            case 0x06F0...0x06F9: text.unicodeScalars.append(Unicode.Scalar(scalar.value - 0x06F0 + 0x30)!)
            case 0x066B: text += "."
            case 0x060C, 0x061B: text += ","
            case 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: continue
            default: text.unicodeScalars.append(scalar)
            }
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let number = "(-?\\d{1,3}(?:\\.\\d+)?)"
        let isLink = text.lowercased().hasPrefix("http") || text.lowercased().hasPrefix("geo:")
        let patterns = isLink
            ? [
                "!3d\(number)!4d\(number)",
                "[?&](?:q|query|ll|daddr|destination|coordinate|center)=(?:loc:)?\(number)(?:,|%2C)\\+?\(number)",
                "@\(number),\(number)",
                "geo:\(number),\(number)",
                "/\(number),\\+?\(number)",
            ]
            : ["^\\(?\\s*\(number)\\s*[,;\\s]\\s*\(number)\\s*\\)?$"]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let first = Range(match.range(at: 1), in: text),
                  let second = Range(match.range(at: 2), in: text),
                  let latitude = Double(text[first]), let longitude = Double(text[second])
            else { continue }
            let coordinate = Coordinate(latitude: latitude, longitude: longitude)
            if coordinate.isValid { return coordinate }
        }
        return nil
    }
}
