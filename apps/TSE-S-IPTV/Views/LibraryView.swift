import RecordKit
import SwiftUI
import XtreamKit

/// Recordings, Downloads, Scheduled, Storage, Share to Mac.
struct LibraryView: View {
    @Environment(AppModel.self) private var model
    enum Section: String, CaseIterable, Identifiable {
        case recordings = "Recordings", downloads = "Downloads", scheduled = "Scheduled", storage = "Storage", share = "Share to Mac"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .recordings: "record.circle"; case .downloads: "arrow.down.circle"; case .scheduled: "calendar.badge.clock"
            case .storage: "internaldrive"; case .share: "laptopcomputer.and.arrow.down"
            }
        }
    }
    @State private var section: Section = .recordings
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        #if os(iOS)
        if sizeClass == .compact {
            // iPhone: a list of sections, each opening on its own screen.
            NavigationStack {
                List(availableSections) { s in
                    NavigationLink { page(s).padding(.horizontal, Metrics.edge).navigationTitle(s.rawValue).screenBackground() } label: {
                        Label(s.rawValue, systemImage: s.symbol)
                    }
                }
                .navigationTitle("Library")
                .screenBackground()
                .settingsButton()
            }
        } else {
            sideBySide
        }
        #else
        sideBySide
        #endif
    }

    @ViewBuilder private func page(_ s: Section) -> some View {
        switch s {
        case .recordings: MediaList(kind: .recording)
        case .downloads: MediaList(kind: .download)
        case .scheduled: ScheduledList()
        case .storage: StorageView()
        case .share: ShareToMacView()
        }
    }

    private var sideBySide: some View {
        HStack(alignment: .top, spacing: Metrics.s(60)) {
            VStack(alignment: .leading, spacing: Metrics.s(12)) {
                ForEach(availableSections) { s in
                    Button { section = s } label: {
                        Label(s.rawValue, systemImage: s.symbol).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .accessibilityAddTraits(section == s ? .isSelected : [])
                }
                Spacer()
            }
            .frame(width: Metrics.s(460))
            page(section)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(Metrics.s(60))
        .wrappedInNavigation()
    }

    private var availableSections: [Section] {
        AppConfig.recordingEnabled ? Section.allCases : [.storage, .share]
    }
}

struct MediaList: View {
    @Environment(AppModel.self) private var model
    let kind: MediaItem.Kind
    @State private var items: [MediaItem] = []

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.s(14)) {
                if items.isEmpty {
                    EmptyStateView(symbol: kind == .recording ? "record.circle" : "arrow.down.circle",
                                   title: kind == .recording ? "No recordings" : "No downloads",
                                   message: kind == .recording
                                       ? "\(Metrics.recordHint), or pick a programme in the Guide."
                                       : "Choose Download on any film or episode. Downloads keep going while you browse.")
                }
                ForEach(items) { item in row(item) }
            }
        }
        .task { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .mediaLibraryChanged)) { _ in Task { await load() } }
    }

    private func row(_ item: MediaItem) -> some View {
        HStack(spacing: Metrics.s(24)) {
            Button {
                if item.isPlayable { model.play(.local(item)) }
            } label: {
                HStack(spacing: Metrics.s(24)) {
                    Artwork(url: item.artworkURL, placeholderSymbol: kind == .recording ? "record.circle" : "film", contentMode: .fit)
                        .frame(width: Metrics.s(200), height: Metrics.s(112)).clipShape(RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.title).font(.headline).lineLimit(1)
                        Text([item.channelName, item.subtitle].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                        statusLine(item)
                    }
                    Spacer()
                }
            }
            .disabled(!item.isPlayable && item.status != .purged)
            actions(item)
        }
    }

    @ViewBuilder private func statusLine(_ item: MediaItem) -> some View {
        switch item.status {
        case .inProgress:
            if item.kind == .recording {
                let bytes = model.recordings.active[item.id]?.bytes ?? 0
                Label("Recording · \(StorageInfo.format(bytes))\(model.recordings.active[item.id]?.reconnecting == true ? " · reconnecting" : "")",
                      systemImage: "record.circle.fill").foregroundStyle(Theme.pink).font(.caption)
            } else if let p = model.downloads.progress[item.id] {
                ProgressView(value: p.fraction) { Text("\(StorageInfo.format(p.received)) of \(StorageInfo.format(p.expected))").font(.caption) }
                    .tint(Theme.teal).frame(width: Metrics.s(500))
            } else {
                Text("Starting…").font(.caption)
            }
        case .queued: Text("Queued").font(.caption).foregroundStyle(.secondary)
        case .paused: Text("Paused").font(.caption).foregroundStyle(Theme.coral)
        case .failed: Text("Failed\(item.errorMessage.map { ": \($0)" } ?? "")").font(.caption).foregroundStyle(Theme.pink).lineLimit(1)
        case .purged: Text("Removed by tvOS to free space").font(.caption).foregroundStyle(Theme.coral)
        case .complete:
            Text([StorageInfo.format(item.fileSize), Format.duration(item.duration),
                  item.copiedToMac ? "Copied to Mac" : nil, item.gaps.isEmpty ? nil : "\(item.gaps.count) gap(s)"]
                .compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func actions(_ item: MediaItem) -> some View {
        HStack(spacing: Metrics.s(16)) {
            switch item.status {
            case .inProgress where item.kind == .recording:
                Button { model.recordings.stopRecording(itemID: item.id) } label: { Image(systemName: "stop.fill") }
                    .accessibilityLabel("Stop recording")
            case .inProgress, .queued:
                Button { model.downloads.pause(item.id) } label: { Image(systemName: "pause.fill") }.accessibilityLabel("Pause download")
            case .paused:
                Button { model.downloads.resume(item.id) } label: { Image(systemName: "play.fill") }.accessibilityLabel("Resume download")
            case .failed where item.kind == .download:
                Button { model.downloads.retry(item.id) } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel("Retry")
            case .purged where item.source?.kind != .live:
                Button {
                    Task { if let c = model.client { await model.downloads.redownload(item, client: c) } }
                } label: { Image(systemName: "arrow.down.circle") }.accessibilityLabel("Download again")
            default: EmptyView()
            }
            Button(role: .destructive) {
                if item.kind == .download { model.downloads.cancel(item.id) } else { Task { await model.library.delete(id: item.id) } }
            } label: { Image(systemName: "trash") }
            .accessibilityLabel("Delete \(item.title)")
        }
    }

    private func load() async {
        items = await model.library.all().filter { $0.kind == kind }
    }
}

struct ScheduledList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let upcoming = model.recordings.schedule.filter { $0.state != .cancelled }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.s(14)) {
                Label(Metrics.recordingNote,
                      systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                if upcoming.isEmpty {
                    EmptyStateView(symbol: "calendar.badge.clock", title: "Nothing scheduled", message: "Open the Guide in Live TV and pick a programme to record.")
                }
                ForEach(upcoming) { s in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(s.title).font(.headline)
                            Text("\(s.channelName) · \(s.start.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(label(s.state)).font(.caption.weight(.semibold)).foregroundStyle(s.state == .failed ? Theme.pink : Theme.teal)
                        if s.state == .scheduled || s.state == .recording || s.state == .handedToMac {
                            Button("Cancel", role: .destructive) { model.recordings.cancel(scheduleID: s.id) }
                        }
                    }
                    .padding(Metrics.s(20))
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
                    .focusable()
                }
                if upcoming.contains(where: { [.done, .failed].contains($0.state) }) {
                    Button("Clear finished") { model.recordings.removeFinishedSchedules() }
                }
            }
        }
    }

    private func label(_ s: ScheduledRecording.State) -> String {
        switch s {
        case .scheduled: "Scheduled"; case .recording: "Recording"; case .done: "Done"; case .failed: "Missed or failed"
        case .handedToMac: "Recording on Mac"; case .cancelled: "Cancelled"
        }
    }
}

struct StorageView: View {
    @Environment(AppModel.self) private var model
    @State private var used: (recordings: Int64, downloads: Int64) = (0, 0)
    @State private var free: Int64?

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.s(30)) {
            Text("Storage").font(.title2.weight(.bold))
            Grid(alignment: .leading, horizontalSpacing: 60, verticalSpacing: 16) {
                GridRow { Text("Recordings"); Text(StorageInfo.format(used.recordings)).monospacedDigit() }
                GridRow { Text("Downloads"); Text(StorageInfo.format(used.downloads)).monospacedDigit() }
                GridRow { Text("Free on this \(Metrics.deviceName)"); Text(free.map(StorageInfo.format) ?? "Unknown").monospacedDigit() }
            }
            Text("tvOS gives apps no permanent storage. It may delete recordings and downloads when space runs low, so copy anything you want to keep to your Mac with Share to Mac or TSE-S Dock.")
                .font(.callout).foregroundStyle(.secondary).frame(maxWidth: Metrics.s(1000), alignment: .leading)
            Button("Run auto-clean now") { Task { await model.applyAutoClean(); await load() } }
        }
        .task { await load() }
    }

    private func load() async {
        used = await model.library.usedBytes()
        free = StorageInfo.freeBytes()
    }
}

struct ShareToMacView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let share = model.share
        VStack(alignment: .leading, spacing: Metrics.s(28)) {
            Toggle("Sharing", isOn: Binding(get: { share.isOn }, set: { share.setOn($0) }))
            if case .failed(let message) = share.state {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.pink)
            }
            if share.port != nil {
                HStack(alignment: .top, spacing: Metrics.s(60)) {
                    VStack(alignment: .leading, spacing: Metrics.s(18)) {
                        Text("On your Mac, open Safari and go to:").foregroundStyle(.secondary)
                        ForEach(share.addresses, id: \.self) { Text($0).font(.title3.monospaced()) }
                        Text("PIN").font(.caption.weight(.bold)).foregroundStyle(Theme.teal).padding(.top, Metrics.s(10))
                        Text(share.pin.map { String($0) }.joined(separator: " ")).font(.system(size: Metrics.s(72), weight: .bold, design: .monospaced))
                            .accessibilityLabel("PIN \(share.pin.map { String($0) }.joined(separator: " "))")
                        Button("New PIN") { share.newPIN() }
                        Text("Or install TSE-S Dock on your Mac: it finds this \(Metrics.deviceName) automatically and copies new recordings for you.")
                            .font(.callout).foregroundStyle(.secondary).frame(maxWidth: Metrics.s(800), alignment: .leading)
                    }
                    if let qr = share.qrCode() {
                        Image(uiImage: qr).interpolation(.none).resizable().frame(width: Metrics.s(320), height: Metrics.s(320))
                            .padding(Metrics.s(16)).background(.white, in: RoundedRectangle(cornerRadius: 16))
                            .accessibilityLabel("QR code for \(share.addresses.first ?? "")")
                    }
                }
            } else {
                Text("Turn on Sharing to copy recordings and downloads to a Mac on your home network. It turns itself off \(share.settings.autoOff == .never ? "only when you turn it off" : share.settings.autoOff.label.lowercased()) without use.")
                    .foregroundStyle(.secondary).frame(maxWidth: Metrics.s(1000), alignment: .leading)
            }
            if !share.pairedDevices.isEmpty {
                Text("Paired Macs").font(.headline).padding(.top, Metrics.s(10))
                ForEach(share.pairedDevices) { d in
                    HStack {
                        Text(d.name)
                        Text("last seen \(d.lastSeen.formatted(.relative(presentation: .named)))").foregroundStyle(.secondary)
                        Spacer()
                        Button("Unpair", role: .destructive) { share.unpair(d) }
                    }
                }
            }
        }
    }
}
