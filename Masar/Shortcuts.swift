import AppIntents

/// أوامر لتطبيق الاختصارات و Siri.
struct TeleportIntent: AppIntent {
    static let title: LocalizedStringResource = "غيّر الموقع"
    static let description: IntentDescription? = IntentDescription("ينقل موقع الجهاز لإحداثيات أو رابط خرائط")
    static let openAppWhenRun = true

    @Parameter(title: "الإحداثيات أو الرابط")
    var place: String

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let coordinate = Coordinate.parse(place) else {
            throw $place.needsValueError("اكتبها كذا: 21.4225, 39.8262")
        }
        AppModel.shared.selected = coordinate
        AppModel.shared.focus = coordinate
        AppModel.shared.teleport(to: coordinate)
        return .result()
    }
}

struct RestoreIntent: AppIntent {
    static let title: LocalizedStringResource = "رجّع الموقع الحقيقي"
    static let description: IntentDescription? = IntentDescription("يوقف المحاكاة")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.stop()
        return .result()
    }
}

struct MasarShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: TeleportIntent(),
            phrases: ["غيّر الموقع في \(.applicationName)"],
            shortTitle: "غيّر الموقع",
            systemImageName: "mappin.and.ellipse"
        )
        AppShortcut(
            intent: RestoreIntent(),
            phrases: ["رجّع موقعي في \(.applicationName)"],
            shortTitle: "رجّع الموقع الحقيقي",
            systemImageName: "location.slash"
        )
    }
}
