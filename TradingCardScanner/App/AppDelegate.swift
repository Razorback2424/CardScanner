import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Pokémon checklist files are written from the bundled seed on the
        // first launch of a build; start that before any screen needs them.
        PokemonCatalogAssets.prepare()
        PerformanceSignpost.measureLaunch("Launch.backgroundTaskRegistration") {
            BackgroundPriceRefresh.register()
        }
        PerformanceSignpost.measureLaunch("Launch.backgroundTaskScheduling") {
            BackgroundPriceRefresh.schedule()
        }
        return true
    }
}
