import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
#if DEBUG
        // A standalone graphics lab does not schedule background price work.
        if CardFoilLabView.isRequested { return true }
#endif
        PerformanceSignpost.measureLaunch("Launch.backgroundTaskRegistration") {
            BackgroundPriceRefresh.register()
        }
        PerformanceSignpost.measureLaunch("Launch.backgroundTaskScheduling") {
            BackgroundPriceRefresh.schedule()
        }
        return true
    }
}
