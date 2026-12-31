import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        // App Group probe: stamp the shared container so the
        // keyboard's perf log can prove the group meets.
        let stamp = ISO8601DateFormatter().string(from: Date())
        for group in PerfLog.appGroupCandidates() {
            UserDefaults(suiteName: group)?
                .set(stamp, forKey: "appgroup_probe")
            if let dir = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: group) {
                try? stamp.write(
                    to: dir.appendingPathComponent(
                        "appgroup_probe.txt"),
                    atomically: true, encoding: .utf8)
            }
        }
        Engine.shared.resumeBackgroundDownloads()
        return true
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        DictionaryDownloader.shared
            .backgroundCompletionHandler = completionHandler
        Engine.shared.resumeBackgroundDownloads()
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
    }
}
