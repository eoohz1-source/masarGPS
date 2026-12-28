import Foundation
import Observation
import UserNotifications

/// اقتران بدون كمبيوتر على iOS 27 وفوق: مسار يظهر كمضيف داخل صفحة وضع المطور.
@MainActor
@Observable
final class Pairer {
    enum Phase: Equatable { case idle, waiting, pin(String), done, failed(String) }

    static let hostName = "Masar"
    static var supported: Bool { ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 }

    private(set) var phase = Phase.idle
    @ObservationIgnored private var service: NetService?
    @ObservationIgnored private var polling: Task<Void, Never>?

    private struct Advertisement: Decodable {
        let name: String
        let port: Int32
        let txt: [String: String]
    }

    func start() {
        cancel()
        do {
            let output = Store.folder.appendingPathComponent("pairing-new.plist")
            let json = try Core.startPairing(name: Self.hostName, output: output)
            let info = try JSONDecoder().decode(Advertisement.self, from: json)
            let service = NetService(domain: "", type: "_remotepairing-pairable-host._tcp.", name: info.name, port: info.port)
            _ = service.setTXTRecord(NetService.data(fromTXTRecord: info.txt.mapValues { Data($0.utf8) }))
            service.publish()
            self.service = service
            phase = .waiting
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
            polling = Task { [weak self] in
                while !Task.isCancelled {
                    self?.poll(output: output)
                    try? await Task.sleep(for: .milliseconds(400))
                }
            }
        } catch {
            phase = .failed((error as? Problem)?.detail ?? error.localizedDescription)
        }
    }

    func cancel() {
        polling?.cancel()
        polling = nil
        service?.stop()
        service = nil
        Core.cancelPairing()
        phase = .idle
    }

    private func poll(output: URL) {
        let (stage, text) = Core.pairingStatus()
        switch stage {
        case 2 where phase != .pin(text):
            phase = .pin(text)
            notify(title: "رمز الاقتران: \(text)", body: "اكتبه في صفحة الإعدادات المفتوحة قدامك.")
        case 3:
            do {
                try PairingFile.save(Data(contentsOf: output))
                try? FileManager.default.removeItem(at: output)
                cancel()
                phase = .done
                notify(title: "تم الاقتران ✓", body: "ارجع لتطبيق مسار، كل شي جاهز.")
            } catch {
                cancel()
                phase = .failed(error.localizedDescription)
            }
        case 4 where phase != .failed(text): phase = .failed(text)
        default: break
        }
    }

    private func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "pairing", content: content, trigger: nil)
        )
    }
}
