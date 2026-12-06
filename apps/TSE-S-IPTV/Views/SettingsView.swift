import CatalogStore
import PlayerKit
import RecordKit
import ShareKit
import SwiftUI
import XtreamKit

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    /// Opened from the Settings button on iPhone rather than as a tab.
    var inSheet = false

    var body: some View {
        List {
            NavigationLink { ProfilesSettings() } label: { Label("Profiles", systemImage: "person.2") }
            NavigationLink { PlaybackSettings() } label: { Label("Playback", systemImage: "play.tv") }
            if AppConfig.recordingEnabled {
                NavigationLink { RecordingSettingsView() } label: { Label("Recording and downloads", systemImage: "record.circle") }
            }
            NavigationLink { ShareSettingsView() } label: { Label("Share to Mac", systemImage: "laptopcomputer") }
            NavigationLink { InterfaceSettingsView() } label: { Label("Interface", systemImage: "rectangle.3.group") }
            NavigationLink { ParentalSettingsView() } label: { Label("Parental controls", systemImage: "lock") }
            NavigationLink { NetworkSettingsView() } label: { Label("Network", systemImage: "network") }
            // Shown only once the tips are set up in App Store Connect and the App Store answers.
            if !model.tips.products.isEmpty {
                NavigationLink { TipJarView() } label: { Label("Support TSE-S IPTV", systemImage: "heart") }
            }
            NavigationLink { AboutView() } label: { Label("About", systemImage: "info.circle") }
        }
        .task { await model.tips.load() }
        .navigationTitle("Settings")
        .toolbar {
            if inSheet {
                ToolbarItem(placement: .confirmationAction) { DoneButton() }
            }
        }
        .screenBackground()
        #if os(tvOS)
        .frame(maxWidth: Metrics.s(1100))
        #endif
        .wrappedInNavigation()
    }
}

struct ProfilesSettings: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false
    @State private var confirmSignOut = false

    var body: some View {
        List {
            Section {
                ForEach(model.profiles.profiles) { p in
                    Button {
                        Task { await model.switchProfile(p) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(p.name)
                                Text("\(p.username) @ \(p.server.host ?? "")").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if p.id == model.profiles.activeProfile?.id { Image(systemName: "checkmark").foregroundStyle(Theme.teal) }
                        }
                    }
                    .contextMenu {
                        Button("Remove", role: .destructive) { Task { await model.removeProfile(p) } }
                    }
                }
                Button { adding = true } label: { Label("Add a provider", systemImage: "plus") }
            } footer: {
                Text("Select a profile to switch to it, or \(Metrics.holdVerb.lowercased()) it to remove it. Passwords are kept in the Keychain on this \(Metrics.deviceName).")
            }
            if let info = model.userInfo {
                Section("Account") {
                    LabeledContent("Status", value: info.status)
                    LabeledContent("Expires", value: info.expiryDate.map { $0.formatted(date: .long, time: .omitted) } ?? "Never")
                    LabeledContent("Connections", value: "\(info.activeConnections) of \(info.maxConnections) in use")
                    if info.isTrial { LabeledContent("Trial", value: "Yes") }
                }
            }
            Section {
                Button {
                    Task { await model.refresh(force: true) }
                } label: {
                    HStack { Text("Refresh playlist"); if model.isRefreshing { Spacer(); ProgressView() } }
                }
                if let active = model.profiles.activeProfile {
                    Button(role: .destructive) { confirmSignOut = true } label: {
                        Label("Sign Out of \(active.name)", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                }
            }
        }
        .navigationTitle("Profiles")
        .screenBackground()
        .confirmationDialog(signOutTitle, isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) { Task { await model.signOut() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(signOutMessage)
        }
        .sheet(isPresented: $adding) { LoginView().environment(model) }
    }

    private var signOutTitle: String { "Sign out of \(model.profiles.activeProfile?.name ?? "this provider")?" }

    private var signOutMessage: String {
        var text = "The login is removed from this \(Metrics.deviceName). Recordings you've already saved stay in your Library."
        #if RECORDING_ENABLED
        let pending = model.recordings.upcoming.filter { $0.state == .scheduled }.count
        if pending > 0 { text += " \(pending) scheduled recording\(pending == 1 ? "" : "s") will be cancelled." }
        #endif
        if model.profiles.profiles.count > 1 { text += " Your other provider will be used instead." }
        return text
    }
}

struct PlaybackSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                ChoicePicker("Hardware decoding", selection: $model.playerSettings.hardwareDecoding, choices: HardwareDecoding.allCases, label: \.label)
                ChoicePicker("Hardware mode", selection: $model.playerSettings.hardwareMode, choices: HardwareMode.allCases, label: \.label)
                Toggle("Switch decoder automatically", isOn: $model.playerSettings.fallBackToSoftware)
                ChoicePicker("Preferred player engine", selection: $model.playerSettings.enginePreference, choices: EnginePreference.allCases, label: \.label)
            } header: {
                Text("Decoding")
            } footer: {
                Text(DecoderPolicy.ffmpegAvailable
                     ? "Auto uses hardware for H.264 and HEVC, and software for MPEG-2, VP9 and AV1. Apple's player always decodes in hardware, so Off sends every stream to the FFmpeg engine. Switch decoder automatically moves a stream between hardware and software when one fails, drops frames or doesn't start."
                     : "Auto uses hardware for H.264 and HEVC. This version plays MP4, HLS and MKV with H.264 or HEVC video in Apple's player. MPEG-2, VP9, AV1, DTS audio and raw MPEG-TS need the FFmpeg engine, which is in the full version (built from source), so Off has no effect here.")
            }
            Section("Live TV") {
                ChoicePicker("Live buffer", selection: $model.playerSettings.liveBufferSeconds, choices: PlayerSettings.liveBufferChoices) { "\($0) s" }
                ChoicePicker("Deinterlacing", selection: $model.playerSettings.deinterlacing, choices: Deinterlacing.allCases, label: \.label)
            }
            Section("Display and sound") {
                Toggle("Match frame rate and dynamic range", isOn: $model.playerSettings.matchFrameRateAndRange)
                ChoicePicker("Audio output", selection: $model.playerSettings.audioOutput, choices: AudioOutput.allCases, label: \.label)
                ChoicePicker("Audio delay", selection: $model.playerSettings.audioDelaySeconds, choices: [-0.5, -0.25, -0.1, 0, 0.1, 0.25, 0.5]) { String(format: "%+.2f s", $0) }
                ChoicePicker("Skip interval", selection: $model.playerSettings.skipSeconds, options: [(10, "10 s"), (30, "30 s")])
            }
            Section("Subtitles") {
                ChoicePicker("Size", selection: $model.playerSettings.subtitleScale, options: [(0.8, "Small"), (1.0, "Normal"), (1.3, "Large"), (1.6, "Extra large")])
                ChoicePicker("Colour", selection: $model.playerSettings.subtitleColorHex, options: [("#FFFFFF", "White"), ("#FFE14D", "Yellow"), ("#14D6C2", "Teal")])
            }
            #if os(tvOS)
            Section {
                ChoicePicker("Swipe up and down while watching", selection: $model.interface.liveSwipes, choices: InterfaceSettings.LiveSwipes.allCases, label: \.label)
            } header: {
                Text("Remote")
            } footer: {
                Text("For the first Siri Remote, which has a touch surface and no arrow buttons. Change channel: swipe up for the next channel and down for the previous one, swipe left for the channel list and right for audio and subtitles. On any remote, tapping the top or bottom edge of the touch surface also changes channel.")
            }
            #endif
            Section {
                Toggle("Show stats overlay", isOn: $model.playerSettings.showStatsOverlay)
            } footer: {
                Text("Shows the codec, resolution, decoder in use, dropped frames and bitrate while playing.")
            }
        }
        .navigationTitle("Playback")
        .screenBackground()
    }
}

struct RecordingSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var recordings = model.recordings
        Form {
            Section("Padding") {
                ChoicePicker("Start early", selection: $recordings.settings.paddingBeforeMinutes, choices: [0, 1, 2, 5, 10]) { "\($0) min" }
                ChoicePicker("End late", selection: $recordings.settings.paddingAfterMinutes, choices: [0, 2, 5, 10, 15, 30]) { "\($0) min" }
            }
            Section {
                if RecordingManager.canRemuxToMP4 {
                    ChoicePicker("File format", selection: $recordings.settings.fileFormat, choices: RecordingFileFormat.allCases, label: \.label)
                } else {
                    LabeledContent("File format", value: RecordingFileFormat.ts.label)
                }
            } footer: {
                Text(RecordingManager.canRemuxToMP4
                     ? "Recordings are saved exactly as broadcast, never re-encoded. With MP4, the recording is copied into an .mp4 when it finishes; subtitles and teletext are left out."
                     : "Recordings are saved exactly as broadcast, never re-encoded, as .ts.")
            }
            Section("Downloads") {
                ChoicePicker("Simultaneous downloads", selection: Binding(get: { model.downloads.maxConcurrent },
                                                                   set: { model.downloads.maxConcurrent = $0; recordings.settings.simultaneousDownloads = $0 }), choices: Array(1...3)) { "\($0)" }
            }
            Section("Auto-clean") {
                Toggle("Delete after watching", isOn: $recordings.settings.autoClean.deleteAfterWatching)
                Toggle("Delete after copying to Mac", isOn: $recordings.settings.autoClean.deleteAfterCopiedToMac)
                ChoicePicker("Keep", selection: $recordings.settings.autoClean.keepNewest, choices: [nil, 5, 10, 20, 50]) {
                    $0.map { "Newest \($0)" } ?? "Everything"
                }
            }
        }
        .navigationTitle("Recording and downloads")
        .screenBackground()
    }
}

struct ShareSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var share = model.share
        Form {
            Section {
                Toggle("Sharing", isOn: Binding(get: { share.isOn }, set: { share.setOn($0) }))
                ChoicePicker("Turn off", selection: $share.settings.autoOff, choices: ShareSettings.AutoOff.allCases, label: \.label)
                ChoicePicker("Port", selection: $share.settings.port, choices: [UInt16(8765), 8080, 8888, 9000]) { "\($0)" }
            } footer: {
                Text("Only answers on your home network and needs the PIN shown on screen. 5 wrong PINs lock it for 5 minutes.")
            }
            if case .failed(let message) = share.state {
                Section { Label(message, systemImage: "exclamationmark.triangle") }
            }
            if share.port != nil {
                Section {
                    LabeledContent("PIN") {
                        Text(share.pin.map { String($0) }.joined(separator: " "))
                            .font(.title2.monospaced().weight(.bold)).foregroundStyle(.primary)
                    }
                    .accessibilityLabel("PIN \(share.pin.map { String($0) }.joined(separator: " "))")
                    Button("New PIN") { share.newPIN() }
                    ForEach(share.addresses, id: \.self) { LabeledContent("Address", value: $0) }
                } header: {
                    Text("Pair a Mac")
                } footer: {
                    Text("In TSE-S Dock, choose Pair… next to this \(Metrics.deviceName) and type the PIN. Or open an address in Safari on your Mac.")
                }
            }
            Section {
                Toggle("HTTPS", isOn: $share.settings.useHTTPS)
                if let fp = share.fingerprint {
                    LabeledContent("Certificate", value: ShareTLS.shortFingerprint(fp))
                }
            } footer: {
                Text(share.settings.useHTTPS
                     ? "Transfers are encrypted. This \(Metrics.deviceName) makes its own certificate: TSE-S Dock remembers it when it pairs and won't talk to anything else. Safari warns about it the first time; check the certificate matches the one above, then continue."
                     : "Transfers are not encrypted. Anyone on your home network could see what is copied.")
            }
            Section("Paired Macs") {
                if share.pairedDevices.isEmpty { Text("None").foregroundStyle(.secondary) }
                ForEach(share.pairedDevices) { d in
                    Button(role: .destructive) { share.unpair(d) } label: { Text("Unpair \(d.name)") }
                }
            }
        }
        .navigationTitle("Share to Mac")
        .screenBackground()
    }
}

struct InterfaceSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var categoryFilter = ""

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle("Channel numbers", isOn: $model.interface.showChannelNumbers)
                Toggle("24-hour clock", isOn: $model.interface.use24HourClock)
                ChoicePicker("Sort channels by", selection: $model.interface.sortOrder, choices: InterfaceSettings.SortOrder.allCases, label: \.label)
                ChoicePicker("EPG time offset", selection: $model.interface.epgOffsetHours, choices: Array(-12...12)) { $0 == 0 ? "None" : String(format: "%+d h", $0) }
                #if os(tvOS)
                ChoicePicker("Channel list scroll speed", selection: $model.interface.scrollSpeed, choices: InterfaceSettings.ScrollSpeed.allCases, label: \.label)
                #endif
            }
            Section {
                if model.parental.hasPIN && !model.parental.isUnlocked {
                    // Otherwise anyone could unlock or unhide a category here.
                    Button { askPIN = true } label: { Label("Enter PIN to change categories", systemImage: "lock") }
                } else {
                    TextField("Find a category", text: $categoryFilter)
                    let lib = model.catalog()
                    let list = categoryFilter.trimmingCharacters(in: .whitespaces).isEmpty
                        ? (lib?.categories(.live, includeHidden: true) ?? [])
                        : (lib?.categories(.live, matching: categoryFilter, includeHidden: true) ?? [])
                    if list.isEmpty && !categoryFilter.isEmpty {
                        Text("No categories match “\(categoryFilter)”.").foregroundStyle(.secondary)
                    }
                    ForEach(list, id: \.key) { c in
                        ChoicePicker(c.name, selection: access(c), choices: CategoryAccess.allCases.filter { model.parental.hasPIN || !$0.isLocked }, label: \.label, symbol: \.symbol)
                    }
                }
            } header: {
                Text("Live TV categories")
            } footer: {
                Text(model.parental.hasPIN
                     ? "Hidden categories and their channels don't appear anywhere. Locked ones ask for the PIN before they open."
                     : "Hidden categories and their channels don't appear anywhere. Set a PIN in Parental controls to lock categories too.")
            }
        }
        .navigationTitle("Interface")
        .screenBackground()
        .sheet(isPresented: $askPIN) { PINEntryView(mode: .unlock).environment(model) }
    }

    @State private var askPIN = false

    private func access(_ c: CachedCategory) -> Binding<CategoryAccess> {
        Binding {
            CategoryAccess(hidden: c.isHidden, locked: model.parental.isMarkedLocked(c.categoryID, profile: model.profileID))
        } set: { a in
            if c.isHidden != a.isHidden { model.catalog()?.setCategoryHidden(c, hidden: a.isHidden) }
            if let profile = model.profileID { model.parental.setLocked(c.categoryID, a.isLocked, profile: profile) }
            model.updateTopShelf()
        }
    }
}

/// How a live TV category is shown: Settings › Interface › Live TV categories.
enum CategoryAccess: CaseIterable, Identifiable {
    case shown, hidden, locked, hiddenAndLocked

    init(hidden: Bool, locked: Bool) {
        switch (hidden, locked) {
        case (false, false): self = .shown
        case (true, false): self = .hidden
        case (false, true): self = .locked
        case (true, true): self = .hiddenAndLocked
        }
    }

    var id: Self { self }
    var isHidden: Bool { self == .hidden || self == .hiddenAndLocked }
    var isLocked: Bool { self == .locked || self == .hiddenAndLocked }
    var label: String {
        switch self {
        case .shown: "Shown"
        case .hidden: "Hidden"
        case .locked: "Locked"
        case .hiddenAndLocked: "Hidden and locked"
        }
    }
    var symbol: String {
        switch self {
        case .shown: "eye"
        case .hidden: "eye.slash"
        case .locked: "lock"
        case .hiddenAndLocked: "lock.slash"
        }
    }
}

struct ParentalSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var sheet: PINEntryView.Mode?
    @State private var confirmRemove = false

    var body: some View {
        let parental = model.parental
        Form {
            if !parental.hasPIN {
                Section {
                    Button { sheet = .create } label: { Label("Set a PIN", systemImage: "lock") }
                } footer: {
                    Text("A PIN of 4 to 6 numbers. Then choose categories to lock in Settings › Interface › Live TV categories.")
                }
            } else if !parental.isUnlocked {
                Section {
                    Button { sheet = .unlock } label: { Label("Enter PIN", systemImage: "lock.open") }
                } footer: {
                    Text("Enter the PIN to change parental controls.")
                }
            } else {
                Section {
                    Button { sheet = .create } label: { Label("Change PIN", systemImage: "key") }
                    Button { parental.lock() } label: { Label("Lock now", systemImage: "lock") }
                } footer: {
                    Text("Locked categories stay open until you choose Lock now or leave the app.")
                }
                Section {
                    Button(role: .destructive) { confirmRemove = true } label: { Label("Turn off PIN", systemImage: "lock.slash") }
                } footer: {
                    Text("Turning off the PIN unlocks every locked category. Hidden categories stay hidden.")
                }
            }
        }
        .navigationTitle("Parental controls")
        .screenBackground()
        .sheet(item: $sheet) { PINEntryView(mode: $0).environment(model) }
        .confirmationDialog("Turn off the PIN?", isPresented: $confirmRemove) {
            Button("Turn off PIN", role: .destructive) { parental.removePIN(); model.updateTopShelf() }
        } message: {
            Text("Every locked category will be unlocked.")
        }
    }
}

/// Asks for the parental PIN, or sets a new one (entered twice).
struct PINEntryView: View {
    enum Mode: Identifiable { case unlock, create; var id: Self { self } }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let mode: Mode
    /// Called after a correct PIN (unlock) or once a new PIN is saved (create).
    var onSuccess: () -> Void = {}
    @State private var pin = ""
    @State private var firstEntry: String?
    @State private var error: String?

    private var prompt: String {
        switch mode {
        case .unlock: "Enter PIN"
        case .create: firstEntry == nil ? "Choose a PIN of 4 to 6 numbers" : "Enter the same PIN again"
        }
    }

    var body: some View {
        VStack(spacing: Metrics.s(40)) {
            Image(systemName: "lock.fill").font(.system(size: Metrics.s(60))).foregroundStyle(Theme.teal)
            Text(prompt).font(.title2.weight(.semibold))
            SecureField("PIN", text: $pin)
                .keyboardType(.numberPad)
                .frame(width: Metrics.s(500))
                .onSubmit(submit)
            if let error { Text(error).foregroundStyle(Theme.pink) }
            HStack(spacing: Metrics.s(40)) {
                Button("Cancel", role: .cancel) { dismiss() }
                Button("OK", action: submit).disabled(pin.isEmpty)
            }
        }
        .padding(Metrics.s(80))
    }

    private func submit() {
        let entered = pin.trimmingCharacters(in: .whitespaces)
        pin = ""
        switch mode {
        case .unlock:
            if model.parental.unlock(with: entered) {
                dismiss()
                onSuccess()
                model.updateTopShelf()
            } else {
                error = "That PIN isn't right. Try again."
            }
        case .create:
            guard ParentalControls.isValidPIN(entered) else {
                error = "A PIN is 4 to 6 numbers."
                return
            }
            guard let first = firstEntry else {
                firstEntry = entered
                error = nil
                return
            }
            guard first == entered else {
                firstEntry = nil
                error = "The PINs didn't match. Start again."
                return
            }
            do {
                try model.parental.setPIN(entered)
                model.toast = "PIN set"
                dismiss()
                onSuccess()
            } catch {
                self.error = "Couldn't save the PIN (\(error.localizedDescription))."
            }
        }
    }
}

struct NetworkSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                TextField("User-Agent", text: $model.network.userAgent).autocorrectionDisabled()
            } footer: {
                Text("Some providers block unknown players. Changes apply the next time you sign in or switch profile.")
            }
            ChoicePicker("Connection timeout", selection: $model.network.timeoutSeconds, choices: [10, 20, 30, 60]) { "\($0) s" }
            ChoicePicker("Refresh playlist every", selection: $model.network.refreshIntervalHours, choices: [6, 12, 24, 48]) { "\($0) hours" }
        }
        .navigationTitle("Network")
        .screenBackground()
    }
}

struct AboutView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.s(24)) {
                HStack(spacing: Metrics.s(30)) {
                    AppLogo(size: Metrics.s(140))
                    VStack(alignment: .leading) {
                        Text("TSE-S IPTV").font(.title.weight(.bold))
                        Text("The Software Engineer - Streaming IPTV").foregroundStyle(.secondary)
                        Text("Your channels, set free.").foregroundStyle(Theme.teal)
                        Text("Version \(AppConfig.version)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("TSE-S IPTV costs nothing, with no ads and no tracking. Every feature is free: optional tips in Settings › Support TSE-S IPTV unlock nothing. It ships with no channels or content: it plays only what your own provider supplies.")
                Text("Privacy: TSE-S IPTV collects no data. Your login stays on this \(Metrics.deviceName) and goes only to your provider.").foregroundStyle(.secondary)
                // Optional tips: only once the products load from the App Store (or Xcode's StoreKit file).
                if !model.tips.products.isEmpty {
                    NavigationLink { TipJarView() } label: { Label("Support TSE-S IPTV with a tip", systemImage: "heart") }
                        .fixedSize()
                }
                Text("Licences").font(.headline).padding(.top, Metrics.s(20))
                Text("TSE-S IPTV — PolyForm Noncommercial License 1.0.0: free, never to be sold. FFmpeg, mpv and other libraries — GNU LGPL and other licences.\nSource code: \(AppConfig.sourceCodeURL)")
                    .font(.callout).foregroundStyle(.secondary)
                NavigationLink { LicencesView() } label: { Label("Licences and source code", systemImage: "doc.text") }
                    .fixedSize()
            }
            .padding(Metrics.s(60))
        }
        .task { await model.tips.load() }
        .navigationTitle("About")
        .screenBackground()
    }
}

/// Optional tips (In-App Purchase consumables). Nothing is unlocked by tipping.
struct TipJarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let tips = model.tips
        Form {
            Section {
                ForEach(tips.products, id: \.id) { product in
                    Button {
                        Task { await tips.tip(product) }
                    } label: {
                        LabeledContent(product.displayName) {
                            if tips.state == .purchasing(product.id) { ProgressView() } else { Text(product.displayPrice) }
                        }
                    }
                    .disabled(tips.state == .purchasing(product.id))
                }
            } header: {
                Text("Leave a tip")
            } footer: {
                Text("TSE-S IPTV is free, with no ads and nothing to unlock. If you enjoy it, a tip helps pay for its development. Tips are one-off payments through the App Store and don't change anything in the app.")
            }
            switch tips.state {
            case .thanks:
                Section { Label("Thank you! Your tip means a lot.", systemImage: "heart.fill").foregroundStyle(Theme.pink) }
            case .pending:
                Section { Label("Your tip is waiting for approval, for example by a family organiser.", systemImage: "clock") }
            case .failed(let message):
                Section { Label(message, systemImage: "exclamationmark.triangle") }
            default:
                EmptyView()
            }
        }
        .navigationTitle("Support TSE-S IPTV")
        .screenBackground()
        .onDisappear { if tips.state != .idle, !isPurchasing(tips.state) { tips.state = .idle } }
    }

    private func isPurchasing(_ state: TipJar.State) -> Bool {
        if case .purchasing = state { return true }
        return false
    }
}

/// Closes Settings when it's a sheet. Its own view so `dismiss` comes from inside the sheet's stack.
private struct DoneButton: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View { Button("Done") { dismiss() } }
}
