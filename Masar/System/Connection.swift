import Foundation
import Network

/// ملف الاقتران محفوظ داخل التطبيق فقط ومستثنى من النسخ الاحتياطي.
enum PairingFile {
    static var url: URL { Store.folder.appendingPathComponent("pairing.plist") }
    static var exists: Bool { FileManager.default.fileExists(atPath: url.path) }

    static func save(_ data: Data) throws {
        try Core.checkPairing(data)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        excludeFromBackup()
    }

    static func importFile(_ source: URL) throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        try save(Data(contentsOf: source))
    }

    static func excludeFromBackup() {
        var file = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
    }

    static func remove() { try? FileManager.default.removeItem(at: url) }

    /// برامج مثل idevice_pair تقدر تحط الملف مباشرة في مجلد التطبيق (Documents).
    static func adoptFromDocuments() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let files = (try? FileManager.default.contentsOfDirectory(at: documents, includingPropertiesForKeys: nil)) ?? []
        for file in files where ["plist", "mobiledevicepairing"].contains(file.pathExtension.lowercased()) {
            if let data = try? Data(contentsOf: file), (try? save(data)) != nil {
                try? FileManager.default.removeItem(at: file)
                return
            }
        }
    }
}

/// ملفات المطور الرسمية من Apple، ويتحقق منها iOS بتوقيع Apple.
/// تجي داخل التطبيق نفسه (Scripts/build-ipa.sh)، والتنزيل احتياط لو تغيّرت.
enum DeveloperImage {
    private static let base = "https://raw.githubusercontent.com/doronz88/DeveloperDiskImage/main/PersonalizedImages/"

    private static func name(kind: Int32) -> String {
        kind == 5 ? "Xcode_iOS_DDI_Cryptex" : "Xcode_iOS_DDI_Personalized"
    }

    private static func files(kind: Int32) -> [String] {
        let common = ["BuildManifest.plist", "Image.dmg.trustcache", "Image.dmg"]
        return kind == 5 ? common + ["Image.dmg.cryptex_info", "Image.dmg.root_hash"] : common
    }

    static func folder(kind: Int32) -> URL {
        Store.folder.appendingPathComponent(name(kind: kind), isDirectory: true)
    }

    /// النسخة المدمجة داخل التطبيق، أو nil لو ناقصة.
    static func bundled(kind: Int32) -> URL? {
        guard let root = Bundle.main.resourceURL else { return nil }
        let folder = root.appendingPathComponent("DDI/" + name(kind: kind), isDirectory: true)
        let complete = files(kind: kind).allSatisfy {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
        return complete ? folder : nil
    }

    static func download(kind: Int32) async throws -> URL {
        let folder = folder(kind: kind)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in files(kind: kind) {
            let target = folder.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: target.path) { continue }
            guard let source = URL(string: base + folder.lastPathComponent + "/" + name) else { continue }
            do {
                let (file, response) = try await URLSession.shared.download(from: source)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                    throw Problem(code: 10, detail: "download \(name) failed")
                }
                try FileManager.default.moveItem(at: file, to: target)
            } catch let problem as Problem {
                throw problem
            } catch {
                throw Problem(code: 10, detail: "download \(name): \(error.localizedDescription)")
            }
        }
        return folder
    }

    static func remove(kind: Int32) { try? FileManager.default.removeItem(at: folder(kind: kind)) }
}

/// يلقى منفذ خدمة الاقتران لو تغيّر عن المعتاد.
final class PortFinder: @unchecked Sendable {
    private let queue = DispatchQueue(label: "masar.port")
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var continuation: CheckedContinuation<UInt16?, Never>?

    static func find(timeout: Double = 5) async -> UInt16? {
        let finder = PortFinder()
        return await withCheckedContinuation { continuation in
            finder.queue.async {
                finder.continuation = continuation
                finder.start()
            }
            finder.queue.asyncAfter(deadline: .now() + timeout) { finder.finish(nil) }
        }
    }

    private func start() {
        let browser = NWBrowser(for: .bonjour(type: "_remotepairing._tcp", domain: "local."), using: .tcp)
        self.browser = browser
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self, self.connection == nil else { return }
            // نفضّل الخدمة المعلنة من نفس الجهاز
            let own = results.first { $0.interfaces.contains { $0.type == .loopback } }
            if let result = own ?? results.first { self.resolve(result.endpoint) }
        }
        browser.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.finish(nil) }
        }
        browser.start(queue: queue)
    }

    private func resolve(_ endpoint: NWEndpoint) {
        let connection = NWConnection(to: endpoint, using: .tcp)
        self.connection = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .ready:
                if case let .hostPort(_, port)? = connection.currentPath?.remoteEndpoint {
                    self.finish(port.rawValue)
                } else {
                    self.finish(nil)
                }
            case .failed: self.finish(nil)
            default: break
            }
        }
        connection.start(queue: queue)
    }

    private func finish(_ port: UInt16?) {
        guard let continuation else { return }
        self.continuation = nil
        browser?.cancel()
        connection?.cancel()
        continuation.resume(returning: port)
    }
}

/// خطوات الاتصال كاملة: ملف الاقتران ← النفق ← ملفات المطور ← خدمة الموقع.
enum Connector {
    static let defaultAddress = "10.7.0.1"
    static let defaultPort: UInt16 = 49152

    static var address: String {
        let saved = UserDefaults.standard.string(forKey: "address") ?? ""
        return saved.isEmpty ? defaultAddress : saved
    }

    static var port: UInt16 {
        get { UInt16(exactly: UserDefaults.standard.integer(forKey: "port")).flatMap { $0 == 0 ? nil : $0 } ?? defaultPort }
        set { UserDefaults.standard.set(Int(newValue), forKey: "port") }
    }

    private static func attempt(port: UInt16) async throws {
        try Core.configure(pairingFile: PairingFile.url, address: address, port: port)
        try await Core.connect()
    }

    private static func attemptFindingPort() async throws {
        do {
            try await attempt(port: port)
        } catch let problem as Problem where problem.needsVPN {
            guard let found = await PortFinder.find(), found != port else { throw problem }
            try await attempt(port: found)
            port = found
        }
    }

    private static func mountImage(kind: Int32, progress: @escaping @MainActor (String) -> Void) async throws {
        if let folder = DeveloperImage.bundled(kind: kind) {
            await progress("تركيب ملفات المطور…")
            if (try? await Core.mount(kind: kind, folder: folder)) != nil { return }
            // النسخة المدمجة ما ناسبت هذا الإصدار: نجرب الأحدث من النت
        }
        await progress("تنزيل ملفات المطور (مرة وحدة، حوالي 20 م.ب)…")
        let folder = try await DeveloperImage.download(kind: kind)
        await progress("تركيب ملفات المطور…")
        do {
            try await Core.mount(kind: kind, folder: folder)
        } catch {
            // نحذفها عشان المحاولة القادمة تنزّل نسخة جديدة
            DeveloperImage.remove(kind: kind)
            throw error
        }
    }

    static func connect(progress: @escaping @MainActor (String) -> Void) async throws {
        if Core.status().link == .connected { return }
        guard PairingFile.exists else { throw Problem(code: 1, detail: "no pairing file") }
        await progress("جاري الاتصال…")
        do {
            try await attemptFindingPort()
            return
        } catch let problem as Problem where problem.code == 4 || problem.code == 5 {
            try await mountImage(kind: problem.code, progress: progress)
        }
        // iOS يحتاج ثواني يشغّل الخدمة بعد التركيب
        await progress("تشغيل خدمة الموقع…")
        var last: Error?
        for _ in 0..<5 {
            try await Task.sleep(for: .seconds(2))
            do {
                try await attemptFindingPort()
                return
            } catch {
                last = error
            }
        }
        if let last { throw last }
    }
}
