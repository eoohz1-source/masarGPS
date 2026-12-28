import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

enum GPX {
    /// يقرأ مسار GPX: التراك أولاً، ثم الراوت، ثم النقاط المفردة.
    static func read(_ data: Data) -> [Coordinate] {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        _ = parser.parse()
        for name in ["trkpt", "rtept", "wpt"] {
            if let points = reader.points[name], points.count > 1 { return points }
        }
        return []
    }

    static func write(_ path: [Coordinate]) -> Data {
        var xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Masar" xmlns="http://www.topografix.com/GPX/1/1">
        <trk><name>Masar</name><trkseg>

        """
        let posix = Locale(identifier: "en_US_POSIX")
        for p in path {
            xml += String(format: "<trkpt lat=\"%.7f\" lon=\"%.7f\"/>\n", locale: posix, p.latitude, p.longitude)
        }
        xml += "</trkseg></trk></gpx>\n"
        return Data(xml.utf8)
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var points: [String: [Coordinate]] = [:]

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes: [String: String] = [:]) {
            let name = elementName.split(separator: ":").last.map(String.init) ?? elementName
            guard ["trkpt", "rtept", "wpt"].contains(name),
                  let latitude = attributes["lat"].flatMap(Double.init),
                  let longitude = attributes["lon"].flatMap(Double.init) else { return }
            let coordinate = Coordinate(latitude: latitude, longitude: longitude)
            if coordinate.isValid { points[name, default: []].append(coordinate) }
        }
    }
}
