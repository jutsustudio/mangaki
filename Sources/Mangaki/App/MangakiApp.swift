import BackgroundTasks
import GRDB
import SwiftUI
import UIKit

@main
struct Mangaki: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var dependencies = AppDependencies.shared
    @AppStorage(AppSettings.language) private var appLanguage: String = AppLanguage.system.rawValue

    init() {
        AppSettings.registerDefaults()
        LanguageOverride.persist(UserDefaults.standard.string(forKey: AppSettings.language) ?? AppLanguage.system.rawValue)
        // Paper-colored titles, not pure white.
        let titleColor: [NSAttributedString.Key: Any] = [.foregroundColor: UIColor.brandText]
        UINavigationBar.appearance().largeTitleTextAttributes = titleColor
        UINavigationBar.appearance().titleTextAttributes = titleColor
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(dependencies)
                .preferredColorScheme(.dark)
                .applyAppLanguage(appLanguage)
                .task { await dependencies.bootstrap() }
                .onChange(of: appLanguage) { _, raw in LanguageOverride.persist(raw) }
        }
    }
}

/// Launch hook that SwiftUI's `App` lifecycle does not expose. `BGTaskScheduler` needs
/// every identifier registered before `didFinishLaunchingWithOptions` returns, and a
/// background launch creates no scene, so registering from a view is too late and the
/// system kills the app.
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // A background launch may skip `Mangaki.init()`; idempotent.
        AppSettings.registerDefaults()
        let dependencies = AppDependencies.shared
        dependencies.registerBackgroundTasks()
        // The system drops a request once it fired, so every launch queues the next one.
        dependencies.scheduleBackgroundTasks()
        return true
    }
}

/// One-shot gate around `BGTask.setTaskCompleted(success:)`. The work task and the
/// expiration handler (arbitrary queue) both finish the same `BGTask`, so a lock guards
/// the decision. `BGTask` is not `Sendable`; this wrapper is what crosses isolation boundaries.
final class BackgroundTaskCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private let task: BGTask
    private var didComplete = false

    init(task: BGTask) {
        self.task = task
    }

    /// Main-actor only (the expiration handler is assigned there); `complete` is thread-safe.
    var rawTask: BGTask { task }

    func complete(success: Bool) {
        lock.lock()
        let isFirst = !didComplete
        didComplete = true
        lock.unlock()
        guard isFirst else { return }
        task.setTaskCompleted(success: success)
    }
}
