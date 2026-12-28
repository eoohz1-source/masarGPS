// اختبارات المنطق: swiftc Masar/Model/*.swift Tests/main.swift -o t && ./t
import Foundation

var failures = 0
func check(_ ok: Bool, _ name: String) {
    print(ok ? "✓" : "✗", name)
    if !ok { failures += 1 }
}
func near(_ c: Coordinate?, _ lat: Double, _ lon: Double) -> Bool {
    guard let c else { return false }
    return abs(c.latitude - lat) < 1e-6 && abs(c.longitude - lon) < 1e-6
}

check(near(.parse("21.46263, 40.46100"), 21.46263, 40.461), "إحداثيات عادية")
check(near(.parse("(21.4 40.5)"), 21.4, 40.5), "بدون فاصلة")
check(near(.parse("٢١٫٤٦٢٦٣، ٤٠٫٤٦١"), 21.46263, 40.461), "أرقام عربية")
check(near(.parse("-33.9, 18.4"), -33.9, 18.4), "سالب")
check(near(.parse("https://www.google.com/maps/place/X/@24.7,46.6,17z/data=!3m1!4b1!3d24.7136!4d46.6753"), 24.7136, 46.6753), "رابط Google لمكان")
check(near(.parse("https://www.google.com/maps/@24.7,46.6,17z"), 24.7, 46.6), "رابط Google للخريطة")
check(near(.parse("https://maps.google.com/?q=21.4225,39.8262"), 21.4225, 39.8262), "رابط q=")
check(near(.parse("https://maps.google.com/?q=21.4225%2C39.8262"), 21.4225, 39.8262), "رابط بترميز")
check(near(.parse("https://maps.apple.com/?ll=21.4225,39.8262&z=12"), 21.4225, 39.8262), "رابط Apple")
check(near(.parse("geo:21.4,39.8"), 21.4, 39.8), "geo:")
for bad in ["", "الرياض", "95, 10", "10, 200", "12345", "شارع 21, حي 40", "https://google.com"] {
    check(Coordinate.parse(bad) == nil, "يرفض «\(bad)»")
}

let path = [Coordinate(latitude: 21.46263, longitude: 40.461), Coordinate(latitude: 21.47, longitude: 40.47), Coordinate(latitude: 21.48, longitude: 40.46)]
let back = GPX.read(GPX.write(path))
check(back.count == 3 && near(back[2], 21.48, 40.46), "GPX كتابة ثم قراءة")
let wpt = Data("<gpx><wpt lat=\"1\" lon=\"2\"/><wpt lat=\"3\" lon=\"4\"/><trk><trkseg><trkpt lat=\"5\" lon=\"6\"/></trkseg></trk></gpx>".utf8)
check(GPX.read(wpt).count == 2, "GPX بنقاط مفردة")
check(GPX.read(Data("oops".utf8)).isEmpty, "GPX تالف")

var cal = Calendar(identifier: .gregorian)
cal.timeZone = TimeZone(identifier: "Asia/Riyadh")!
func at(_ d: Int, _ h: Int, _ m: Int, _ s: Int = 0) -> Date {
    cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: m, second: s))!
}
// 27 ديسمبر 2026 = أحد
let morning = ScheduleItem(name: "صباح", hour: 8, minute: 0, weekdays: [1, 2])
let evening = ScheduleItem(name: "مساء", hour: 17, minute: 30)
let items = [morning, evening]
check(items.due(after: at(27, 7, 59, 50), through: at(27, 8, 0, 5), calendar: cal)?.name == "صباح", "ينفذ في وقته")
check(items.due(after: at(27, 8, 0, 0), through: at(27, 8, 0, 15), calendar: cal) == nil, "ما يتكرر")
check(items.due(after: at(29, 7, 0), through: at(29, 9, 0), calendar: cal) == nil, "الثلاثاء مو من أيامه")
check(items.due(after: at(27, 7, 0), through: at(27, 18, 0), calendar: cal)?.name == "مساء", "المتراكم: الأخير فقط")
check(items.due(after: at(26, 23, 59), through: at(27, 0, 1), calendar: cal) == nil, "نص الليل")
let midnight = ScheduleItem(name: "ليل", hour: 0, minute: 0)
check([midnight].due(after: at(26, 23, 59, 50), through: at(27, 0, 0, 5), calendar: cal)?.name == "ليل", "موعد 00:00")
check(morning.nextOccurrence(after: at(28, 9, 0), calendar: cal) == cal.date(from: DateComponents(year: 2027, month: 1, day: 3, hour: 8)), "الموعد القادم")
var off = evening; off.enabled = false
check([off].due(after: at(27, 17, 0), through: at(27, 18, 0), calendar: cal) == nil, "المطفي ما ينفذ")
check(Format.duration(5400) == "1 س 30 د" && Format.duration(3600) == "1 س" && Format.duration(61) == "2 د", "مدة")
print(failures == 0 ? "كل الاختبارات نجحت" : "\(failures) فشل")
exit(failures == 0 ? 0 : 1)
