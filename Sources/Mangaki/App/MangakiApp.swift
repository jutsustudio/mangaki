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
        // Navigation titles in paper, not pure white, to match the brand.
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

/// Exists only for the launch hook that SwiftUI's `App` lifecycle does not
/// expose. `BGTaskScheduler` requires every identifier to be registered before
/// `application(_:didFinishLaunchingWithOptions:)` returns — and a background
/// launch never creates a scene, so registering from a view (`.task`) would be
/// too late and the system would kill the app.
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // A background launch may never run `Mangaki.init()`, so the defaults
        // the dependency graph reads are registered here first (idempotent).
        AppSettings.registerDefaults()
        let dependencies = AppDependencies.shared
        dependencies.registerBackgroundTasks()
        // The system drops a task request once it fired, so every launch also
        // queues the next occurrence — otherwise a user who opens the app
        // regularly would still never get a background pass.
        dependencies.scheduleBackgroundTasks()
        return true
    }
}

/// One-shot gate around `BGTask.setTaskCompleted(success:)`.
///
/// The work task and the expiration handler both finish the same `BGTask`, and
/// the expiration handler is called on an arbitrary queue, so a plain `Bool`
/// living next to the main actor is not enough. `BGTask` itself is not
/// `Sendable`; this wrapper is the only thing that crosses an isolation
/// boundary, and only the completion decision travels through the lock.
final class BackgroundTaskCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private let task: BGTask
    private var didComplete = false

    init(task: BGTask) {
        self.task = task
    }

    /// The task being tracked. Only touched from the main actor (the
    /// expiration handler is assigned there); completion is thread-safe.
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
