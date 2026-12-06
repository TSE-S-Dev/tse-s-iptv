import SwiftUI
import XtreamKit

/// First launch: what TSE-S IPTV is, a reminder that it has no content, then the login form.
struct WelcomeFlow: View {
    @State private var step = 0

    var body: some View {
        Group {
            switch step {
            case 0:
                WelcomeStep(symbol: nil, title: "Welcome to TSE\u{2011}S IPTV",  // non-breaking hyphen: "TSE-S" stays on one line
                            message: Metrics.isMac
                                ? "A free player for your Mac. Watch live TV, films and series from your own IPTV provider, and record them."
                                : "A free player for \(Metrics.isTV ? "Apple TV" : "iPhone and iPad"). Watch live TV, films and series from your own IPTV provider, record them, and copy them to your Mac.",
                            button: "Continue") { step = 1 }
            case 1:
                WelcomeStep(symbol: "exclamationmark.shield",
                            title: "Bring your own provider",
                            message: "TSE-S IPTV comes with no channels, playlists or content of any kind. It plays only what your own, lawfully obtained service provides. Your login stays on this \(Metrics.deviceName) and goes only to your provider.",
                            button: "I have a provider") { step = 2 }
            default:
                LoginView(isFirstProfile: true)
            }
        }
        .animation(.easeInOut, value: step)
    }
}

private struct WelcomeStep: View {
    let symbol: String?
    let title: String
    let message: String
    let button: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: Metrics.s(48)) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: Metrics.s(120))).foregroundStyle(Theme.teal)
            } else {
                AppLogo(size: Metrics.s(220))
            }
            Text(title).font(.largeTitle.weight(.bold))
            Text(message).font(.title3).multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: Metrics.s(1200))
            Button(button, action: action).buttonStyle(.borderedProminent)
        }
        .padding(Metrics.s(80))
    }
}

/// Server URL, username and password, or a full `get.php` M3U link.
struct LoginView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var isFirstProfile = false

    enum Mode: String, CaseIterable, Identifiable { case xtream = "Server and login", m3u = "M3U link"; var id: String { rawValue } }

    @State private var mode: Mode = .xtream
    @State private var name = ""
    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var m3u = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.s(32)) {
            Text(isFirstProfile ? "Sign in to your provider" : "Add a provider").font(.title.weight(.bold))
            Picker("Sign in with", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            Group {
                TextField("Profile name (optional)", text: $name)
                if mode == .xtream {
                    TextField("Server URL, e.g. http://provider.example:8080", text: $server)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                    TextField("Username", text: $username)
                        .textContentType(.username)
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                } else {
                    TextField("http://host:port/get.php?username=…&password=…", text: $m3u)
                        .keyboardType(.URL)
                }
            }
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)

            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.pink)
            }

            HStack(spacing: Metrics.s(32)) {
                Button {
                    Task { await signIn() }
                } label: {
                    if busy { ProgressView() } else { Text("Sign In") }
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy)
                if !isFirstProfile { Button("Cancel", role: .cancel) { dismiss() } }
            }

            #if os(tvOS)
            Text("Tip: type on your iPhone with the Apple TV Remote keyboard, or use dictation.")
                .font(.caption).foregroundStyle(.secondary)
            #endif
        }
        .padding(Metrics.s(80))
        .frame(maxWidth: Metrics.s(1300))
        .onAppear {
            if server.isEmpty, let def = AppConfig.defaultServer {
                server = def
                #if DEBUG
                // UI tests can sign in as another test-server account, e.g. the one-connection "limited".
                // …or reach it another way, e.g. through Toxiproxy on :8081 for bad-network tests.
                if let other = ProcessInfo.processInfo.environment["TSES_TEST_SERVER_URL"] { server = other }
                let testUser = ProcessInfo.processInfo.environment["TSES_TEST_USER"] ?? "demo"
                username = testUser
                password = testUser
                name = "Test server"
                #endif
            }
        }
    }

    private func signIn() async {
        error = nil
        let creds: XtreamCredentials?
        switch mode {
        case .xtream: creds = XtreamCredentials(serverString: server, username: username, password: password)
        case .m3u: creds = XtreamCredentials(m3uLink: m3u)
        }
        guard let creds else {
            error = mode == .xtream ? "Enter the server address and your username." : "That doesn't look like a get.php link with a username and password."
            return
        }
        busy = true
        defer { busy = false }
        do {
            try await model.signIn(name: name, credentials: creds)
            if !isFirstProfile { dismiss() }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
