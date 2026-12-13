import Foundation
import Combine

/// Uživatelské nastavení (UserDefaults). Klíče a tokeny zadává uživatel sám v záložce Nastavení.
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let d = UserDefaults.standard

    @Published var golemioToken: String { didSet { d.set(golemioToken, forKey: "golemioToken") } }
    @Published var disabledTabs: [String] { didSet { d.set(disabledTabs, forKey: "disabledTabs") } }
    @Published var bakalariServer: String { didSet { d.set(bakalariServer, forKey: "bakalariServer") } }
    @Published var bakalariUser: String { didSet { d.set(bakalariUser, forKey: "bakalariUser") } }
    @Published var bakalariClass: String { didSet { d.set(bakalariClass, forKey: "bakalariClass") } }
    @Published var bakalariGroup: Int { didSet { d.set(bakalariGroup, forKey: "bakalariGroup") } }   // 0 = vše, 1, 2
    @Published var favoriteRoutes: [String] { didSet { d.set(favoriteRoutes, forKey: "favoriteRoutes") } }
    @Published var discordClientId: String { didSet { d.set(discordClientId, forKey: "discordClientId") } }
    @Published var discordClientSecret: String { didSet { d.set(discordClientSecret, forKey: "discordClientSecret") } }
    @Published var discordAccessToken: String { didSet { d.set(discordAccessToken, forKey: "discordAccessToken") } }
    @Published var favoriteStops: [String] { didSet { d.set(favoriteStops, forKey: "favoriteStops") } }
    @Published var screenshotFolder: String { didSet { d.set(screenshotFolder, forKey: "screenshotFolder") } }
    /// Na kterém monitoru je ostrůvek: "notch" (vestavěný s výřezem), "main" (s hlavní lištou), "mouse" (kde je kurzor).
    @Published var displayMode: String { didSet { d.set(displayMode, forKey: "displayMode"); Task { @MainActor in NotchController.relocate?() } } }

    private init() {
        golemioToken = d.string(forKey: "golemioToken") ?? ""
        disabledTabs = d.stringArray(forKey: "disabledTabs") ?? []
        bakalariServer = d.string(forKey: "bakalariServer") ?? "https://mot-spsd.bakalari.cz"
        bakalariUser = d.string(forKey: "bakalariUser") ?? ""
        bakalariClass = d.string(forKey: "bakalariClass") ?? ""
        bakalariGroup = d.integer(forKey: "bakalariGroup")
        favoriteRoutes = d.stringArray(forKey: "favoriteRoutes") ?? ["Praha|Brno"]
        discordClientId = d.string(forKey: "discordClientId") ?? ""
        discordClientSecret = d.string(forKey: "discordClientSecret") ?? ""
        discordAccessToken = d.string(forKey: "discordAccessToken") ?? ""
        favoriteStops = d.stringArray(forKey: "favoriteStops") ?? ["Anděl"]
        screenshotFolder = d.string(forKey: "screenshotFolder") ?? (NSHomeDirectory() + "/Pictures/NotchIsland")
        displayMode = d.string(forKey: "displayMode") ?? "notch"
    }
}
