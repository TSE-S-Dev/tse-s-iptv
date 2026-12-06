import RecordKit
import SwiftUI
import XtreamKit

/// The full guide grid: channels down the side, programmes across a timeline.
/// Pick a programme to watch it live, play it from catch-up, or schedule a recording.
struct GuideView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let channels: [LiveStream]

    @State private var rows: [Int: [EPGProgramme]] = [:]
    @State private var loading = true
    @State private var selected: Selection?

    struct Selection: Identifiable { let id = UUID(); let channel: LiveStream; let programme: EPGProgramme }

    private let pointsPerMinute: CGFloat = 9
    private let rowHeight: CGFloat = 90
    private let nameWidth: CGFloat = 320
    private var windowStart: Date {
        let now = Date().timeIntervalSince1970
        return Date(timeIntervalSince1970: now - now.truncatingRemainder(dividingBy: 1800) - 3600)
    }
    private var windowEnd: Date { windowStart.addingTimeInterval(8 * 3600) }

    var body: some View {
        ZStack {
            Theme.background
            VStack(alignment: .leading, spacing: Metrics.s(20)) {
                HStack {
                    Text("Guide").font(.title.weight(.bold))
                    if loading { ProgressView().padding(.leading, Metrics.s(20)) }
                    Spacer()
                    Text(Format.time(Date(), use24Hour: model.interface.use24HourClock)).font(.title3.monospacedDigit())
                }
                .padding(.horizontal, Metrics.edge)
                ScrollView([.vertical]) {
                    ScrollView(.horizontal) {
                        VStack(alignment: .leading, spacing: 6) {
                            timeRuler
                            ForEach(channels) { ch in row(for: ch) }
                        }
                        .padding(.horizontal, Metrics.s(60))
                        .padding(.bottom, Metrics.s(60))
                    }
                }
            }
            .padding(.top, Metrics.s(40))
        }
        .tvExitCommand { dismiss() }
        .task { await load() }
        .sheet(item: $selected) { sel in
            ProgrammeSheet(channel: sel.channel, programme: sel.programme, list: channels) { dismiss() }.environment(model)
        }
    }

    private var timeRuler: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: nameWidth)
            ForEach(0..<16, id: \.self) { i in
                let t = windowStart.addingTimeInterval(Double(i) * 1800)
                Text(Format.time(t, use24Hour: model.interface.use24HourClock))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .frame(width: 30 * pointsPerMinute, alignment: .leading)
            }
        }
    }

    private func row(for ch: LiveStream) -> some View {
        HStack(spacing: 0) {
            Text(ch.name).font(.callout).lineLimit(1).frame(width: nameWidth - 20, alignment: .leading).padding(.trailing, Metrics.s(20))
            let progs = rows[ch.id] ?? []
            if progs.isEmpty {
                Text(loading ? "" : "No guide information").font(.caption).foregroundStyle(.secondary)
                    .frame(width: 8 * 60 * pointsPerMinute, height: rowHeight, alignment: .leading)
            } else {
                HStack(spacing: 4) {
                    let lead = max(0, progs[0].start.timeIntervalSince(windowStart) / 60)
                    if lead > 0 { Color.clear.frame(width: lead * pointsPerMinute) }
                    ForEach(progs) { p in cell(p, channel: ch) }
                }
            }
        }
        .frame(height: rowHeight)
    }

    private func cell(_ p: EPGProgramme, channel: LiveStream) -> some View {
        let start = max(p.start, windowStart)
        let end = min(p.end, windowEnd)
        let width = max(40, end.timeIntervalSince(start) / 60 * pointsPerMinute - 4)
        let isLive = p.isLive()
        let scheduled = model.recordings.upcoming.contains { $0.streamID == channel.id && $0.start == p.start }
        return Button {
            selected = Selection(channel: channel, programme: p)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if scheduled { Image(systemName: "record.circle.fill").foregroundStyle(Theme.pink) }
                    if p.hasArchive { Image(systemName: "clock.arrow.circlepath").font(.caption2) }
                    Text(p.title).font(.caption.weight(isLive ? .bold : .regular)).lineLimit(1)
                }
                Text(Format.time(p.start, use24Hour: model.interface.use24HourClock)).font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.horizontal, Metrics.s(12))
            .frame(width: width, height: rowHeight - 8, alignment: .leading)
        }
        .buttonStyle(GuideCellStyle(isLive: isLive))
        .accessibilityLabel("\(p.title), \(Format.programme(p, use24Hour: model.interface.use24HourClock) ?? "")")
    }

    /// Fills the grid from the cache, then the full XMLTV guide, then per-channel short EPG as a fallback.
    private func load() async {
        defer { loading = false }
        guard let lib = model.catalog(), let profileID = model.profileID else { return }
        func fromCache() {
            for ch in channels {
                rows[ch.id] = lib.programmes(channelID: ch.epgChannelID ?? "\(ch.id)", from: windowStart, to: windowEnd).map(model.shift)
            }
        }
        fromCache()
        guard let client = model.client else { return }
        let ids = Set(channels.compactMap(\.epgChannelID))
        if !ids.isEmpty, let guide = try? await client.fullGuide(channelIDs: ids, window: DateInterval(start: windowStart, end: windowEnd)), !guide.isEmpty {
            try? await model.sync.storeProgrammes(guide, profileID: profileID)
            fromCache()
        }
        for ch in channels where (rows[ch.id] ?? []).isEmpty {
            let list = ch.hasArchive ? ((try? await client.catchUpEPG(streamID: ch.id)) ?? []) : ((try? await client.shortEPG(streamID: ch.id, limit: 12)) ?? [])
            let channelID = ch.epgChannelID ?? "\(ch.id)"
            let fixed = list.map { p -> EPGProgramme in var q = p; q.channelID = channelID; return q }
            try? await model.sync.storeProgrammes(fixed, profileID: profileID)
            rows[ch.id] = fixed.filter { $0.end > windowStart && $0.start < windowEnd }.map(model.shift)
        }
    }
}

/// A programme in the grid. Focused on Apple TV it turns white with dark text, like the app's lists:
/// the system's plain style lightened the box but left the text white, which made it unreadable.
private struct GuideCellStyle: ButtonStyle {
    let isLive: Bool
    func makeBody(configuration: Configuration) -> some View { Cell(configuration: configuration, isLive: isLive) }

    private struct Cell: View {
        let configuration: ButtonStyleConfiguration
        let isLive: Bool
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .foregroundStyle(isFocused ? Color.black : Color.white)
                .background(isFocused ? Color.white : (isLive ? Theme.violet.opacity(0.35) : Theme.panel),
                            in: RoundedRectangle(cornerRadius: 8))
                .scaleEffect(isFocused ? 1.06 : (configuration.isPressed ? 0.97 : 1))
                .shadow(color: .black.opacity(isFocused ? 0.5 : 0), radius: 12, y: 6)
                .zIndex(isFocused ? 1 : 0)
                .animation(.easeOut(duration: 0.15), value: isFocused)
        }
    }
}

/// Details for one programme with the actions that make sense for its time.
struct ProgrammeSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let channel: LiveStream
    let programme: EPGProgramme
    let list: [LiveStream]
    let closeGuide: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.s(24)) {
            Text(programme.title).font(.title.weight(.bold))
            Text("\(channel.name) · \(Format.programme(programme, use24Hour: model.interface.use24HourClock) ?? "")").foregroundStyle(.secondary)
            if let d = programme.description { Text(d).font(.body).lineLimit(8) }
            HStack(spacing: Metrics.s(30)) {
                if programme.isLive() {
                    Button("Watch live") { dismiss(); closeGuide(); model.play(.live(channel, list: list)) }
                }
                if programme.end < Date() && channel.hasArchive {
                    Button("Play from catch-up") { dismiss(); closeGuide(); model.play(.catchUp(channel, programme)) }
                }
                if AppConfig.recordingEnabled && programme.end > Date() {
                    Button("Record") {
                        _ = model.recordings.schedule(stream: channel, programme: programme)
                        model.toast = "\(programme.title) will be recorded. Keep TSE-S IPTV open then, or let TSE-S Dock record it on your Mac."
                        dismiss()
                    }
                }
            }
            .buttonStyle(.borderedProminent)
            if AppConfig.recordingEnabled && programme.end > Date() {
                Text(Metrics.recordingNote)
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(Metrics.s(60))
        .frame(maxWidth: Metrics.s(1200))
    }
}
