import SwiftUI
#if FFMPEG_ENGINE
import FFmpegEngine
#endif
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    static var backgroundCompletion: (() -> Void)?

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        AppDelegate.backgroundCompletion = completionHandler
    }

    #if os(iOS)
    /// The player locks the orientation while it's open (see `PlayerOrientation`).
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        PlayerOrientation.mask
    }
    #endif
}

@main
struct TSESIPTVApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: AppModel

    init() {
        #if DEBUG && targetEnvironment(simulator)
        // UI tests start from a clean slate. Simulator only: this must never wipe profiles on a real Apple TV.
        if ProcessInfo.processInfo.arguments.contains("--reset-for-ui-tests") {
            AppConfig.defaults.removePersistentDomain(forName: AppConfig.appGroup)
            if let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
        }
        #endif
        #if FFMPEG_ENGINE
        FFmpegEngine.register()  // full build only; the App Store build plays MKV natively
        #endif
        _model = State(initialValue: AppModel())
    }
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            #if DEBUG && targetEnvironment(simulator)
            // UI tests: open straight on the tip jar, for the In-App Purchase review screenshot.
            if ProcessInfo.processInfo.arguments.contains("--show-tip-jar") {
                NavigationStack { TipJarView() }
                    .environment(model)
                    .preferredColorScheme(.dark)
                    .task { await model.tips.load() }
            } else {
                mainView
            }
            #else
            mainView
            #endif
        }
    }

    private var mainView: some View {
            RootView()
                .environment(model)
                .modelContainer(model.container)
                .preferredColorScheme(.dark)
                .onOpenURL { model.open($0) }
                .task {
                    model.downloads.backgroundCompletionHandler = AppDelegate.backgroundCompletion
                    await model.connect()
                    await model.applyAutoClean()
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await model.refresh(force: false) } }
                    if phase == .background { model.updateTopShelf(); model.parental.lock() }
                }
                .onChange(of: model.recordings.isRecording) { _, _ in model.updateIdleTimer() }
                .onChange(of: model.isPlaying) { _, _ in model.updateIdleTimer() }
    }
}
