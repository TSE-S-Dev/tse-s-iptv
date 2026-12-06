import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var showSettings = false

    var body: some View {
        @Bindable var model = model
        ZStack {
            Theme.background
            if model.profiles.profiles.isEmpty {
                WelcomeFlow()
            } else {
                MainTabView(showSettings: $showSettings)
            }
        }
        .toast($model.toast)
        .onChange(of: model.share.pinPrompt) { _, prompt in
            if let prompt { PINPromptWindow.shared.show(prompt, share: model.share) } else { PINPromptWindow.shared.hide() }
        }
        // Presented here, beside the player, rather than from inside the tabs.
        .sheet(isPresented: $showSettings) {
            SettingsView(inSheet: true)
                .environment(model)
                .environment(\.showSettings, nil)
        }
        .fullScreenCover(item: $model.nowPlaying) { request in
            PlayerScreen(request: request)
                .environment(model)
                .ignoresSafeArea()
        }
    }
}

struct MainTabView: View {
    @Environment(AppModel.self) private var model

    enum Tab: Hashable { case home, live, films, series, library, settings }
    @State private var tab: Tab = .home
    /// iPhone: Settings as a sheet, presented by `RootView`.
    @Binding var showSettings: Bool
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    /// A compact tab bar holds five tabs; a sixth would go under More, whose navigation clashes with
    /// each tab's own stack (pages open blank). There Settings opens from a button in each tab's bar.
    private var settingsInSheet: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }

    var body: some View {
        TabView(selection: $tab) {
            HomeView().tabItem { Label("Home", systemImage: "house") }.tag(Tab.home)
            LiveTVView().tabItem { Label("Live TV", systemImage: "dot.radiowaves.left.and.right") }.tag(Tab.live)
            FilmsView().tabItem { Label("Films", systemImage: "film") }.tag(Tab.films)
            SeriesView().tabItem { Label("Series", systemImage: "play.rectangle.on.rectangle") }.tag(Tab.series)
            LibraryView().tabItem { Label("Library", systemImage: "square.stack") }.tag(Tab.library)
            if !settingsInSheet {
                SettingsView().tabItem { Label("Settings", systemImage: "gearshape") }.tag(Tab.settings)
            }
        }
        .environment(\.showSettings, settingsInSheet ? { showSettings = true } : nil)
        .onChange(of: settingsInSheet) { _, inSheet in
            if inSheet && tab == .settings { tab = .home; showSettings = true }
            if !inSheet && showSettings { showSettings = false; tab = .settings }
        }
    }
}
