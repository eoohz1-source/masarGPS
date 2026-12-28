import SwiftUI

@main
struct MasarApp: App {
    @State private var model = AppModel.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            MapScreen()
                .environment(model)
                .environment(\.locale, Locale(identifier: "ar_SA"))
                .environment(\.layoutDirection, .rightToLeft)
                .tint(Color.brand)
                .onOpenURL { model.open($0) }
                .onChange(of: phase) { _, new in
                    if new == .active { model.refreshPairing() }
                }
        }
    }
}

extension Color {
    static let brand = Color(red: 0.05, green: 0.62, blue: 0.56)
}
