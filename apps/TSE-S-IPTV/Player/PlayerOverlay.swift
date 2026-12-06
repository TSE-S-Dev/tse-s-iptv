import PlayerKit
import SwiftUI
import XtreamKit

/// Info bar, stats, toasts and the two panels drawn over the video.
struct PlayerOverlay: View {
    @Bindable var controller: PlayerController

    var body: some View {
        ZStack {
            if case .failed(let message) = controller.state {
                VStack(spacing: 20) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 80)).foregroundStyle(Theme.pink)
                    Text("Can't play this").font(.title2.weight(.bold))
                    Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 1100)
                    #if os(tvOS)
                    Text("Press Menu to go back").font(.caption).foregroundStyle(.secondary)
                    #else
                    Button("Close") { controller.close() }.buttonStyle(.borderedProminent)
                    #endif
                }
                .padding(Metrics.panelPadding)
                .background(Theme.overlayPanel, in: RoundedRectangle(cornerRadius: 24))
            } else if controller.state == .loading || controller.state == .buffering {
                ProgressView().scaleEffect(1.6)
            }

            VStack {
                HStack(alignment: .top) {
                    if controller.isRecordingCurrent {
                        Label("REC", systemImage: "record.circle.fill")
                            .font(.callout.weight(.bold)).foregroundStyle(.white)
                            .padding(.horizontal, 16).padding(.vertical, 8)
                            .background(Theme.pink, in: Capsule())
                    }
                    Spacer()
                    if !controller.statsLines.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(controller.statsLines, id: \.self) { Text($0) }
                        }
                        .font(.caption.monospaced())
                        .padding(16)
                        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                Spacer()
                #if os(iOS)
                if controller.infoVisible && controller.panel == .none && (controller.canRotate || controller.isLandscape) {
                    ScreenButtons(controller: controller).transition(.opacity)
                }
                #endif
                if controller.infoVisible && controller.panel == .none { infoBar.transition(.move(edge: .bottom).combined(with: .opacity)) }
            }
            .padding(Metrics.panelPadding)

            #if os(tvOS)
            if controller.panel == .channels { ChannelPanel(controller: controller).transition(.move(edge: .leading)) }
            if controller.panel == .options { OptionsPanel(controller: controller).transition(.move(edge: .bottom)) }
            #else
            if controller.infoVisible {
                TouchControls(controller: controller)
                    .padding(Metrics.panelPadding)
                    .transition(.opacity)
            }
            #endif
        }
        #if os(iOS)
        .sheet(isPresented: Binding(get: { controller.panel == .channels }, set: { if !$0 { controller.panel = .none } })) {
            ChannelSheet(controller: controller)
        }
        .sheet(isPresented: Binding(get: { controller.panel == .options }, set: { if !$0 { controller.panel = .none } })) {
            OptionsSheet(controller: controller)
        }
        #endif
        .animation(.easeInOut(duration: 0.25), value: controller.infoVisible)
        .animation(.easeInOut(duration: 0.25), value: controller.panel)
        .toast($controller.toast)
    }

    private var infoBar: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 20) {
                if let n = controller.currentChannel?.number { Text("\(n)").font(.title2.monospacedDigit()).foregroundStyle(Theme.teal) }
                Text(controller.title).font(.title2.weight(.bold)).lineLimit(1)
                if controller.isWatchingFromRecording {
                    // Following the recording on a shared connection: a few seconds behind, and rewindable.
                    Text("BEHIND LIVE").font(.caption.weight(.heavy)).padding(.horizontal, 10).padding(.vertical, 3)
                        .background(Theme.violet, in: Capsule())
                        .accessibilityLabel("Behind live, watching from the recording")
                } else if controller.isLive {
                    Text("LIVE").font(.caption.weight(.heavy)).padding(.horizontal, 10).padding(.vertical, 3).background(Theme.pink, in: Capsule())
                }
                Spacer()
                Text(Format.time(Date(), use24Hour: controller.model.interface.use24HourClock)).font(.title3.monospacedDigit())
            }
            if controller.isLive {
                if let now = controller.nowNext.now {
                    Text(Format.programme(now, use24Hour: controller.model.interface.use24HourClock) ?? "").font(.headline)
                    ProgressView(value: now.progress()).tint(Theme.coral)
                }
                if let next = controller.nowNext.next {
                    Text("Next: \(Format.programme(next, use24Hour: controller.model.interface.use24HourClock) ?? "")").font(.callout).foregroundStyle(.secondary)
                }
                #if os(tvOS)
                Text(controller.model.interface.liveSwipes == .channels
                     ? "Swipe up for next channel, down for previous · swipe left for channels · swipe right for audio and subtitles · hold Select to record"
                     : "Click up for next channel, down for previous · swipe up for channels · swipe down for audio and subtitles · hold Select to record")
                    .font(.caption2).foregroundStyle(.secondary)
                #endif
            } else {
                if let s = controller.subtitle { Text(s).font(.headline).foregroundStyle(.secondary) }
                HStack(spacing: 20) {
                    Text(Format.clock(controller.position)).monospacedDigit()
                    #if os(tvOS)
                    ProgressView(value: min(1, controller.position / max(1, controller.duration ?? 1))).tint(Theme.teal)
                    #else
                    Scrubber(controller: controller)
                    #endif
                    Text(controller.duration.map { "-" + Format.clock($0 - controller.position) } ?? "--:--").monospacedDigit()
                }
                .font(.callout)
            }
        }
        .padding(Metrics.value(tv: 36, pad: 20, phone: 14))
        .background(Theme.overlayPanel, in: RoundedRectangle(cornerRadius: Metrics.value(tv: 24, pad: 16, phone: 14)))
        .frame(maxWidth: Metrics.value(tv: .infinity, pad: 900, phone: .infinity))
    }
}

#if os(iOS)
/// Drag to seek. The playback position doesn't move the thumb while it's being dragged.
private struct Scrubber: View {
    let controller: PlayerController
    @State private var dragging: Double?

    var body: some View {
        let total = max(1, controller.duration ?? 1)
        Slider(value: Binding(get: { dragging ?? min(total, controller.position) }, set: { dragging = $0 }),
               in: 0...total) { editing in
            if !editing, let target = dragging {
                controller.seek(to: target)
                dragging = nil
            } else {
                controller.showInfo()
            }
        }
        .tint(Theme.teal)
        .accessibilityLabel("Position")
    }
}
#endif

/// Swipe up: the channel list, to jump straight to another channel.
private struct ChannelPanel: View {
    let controller: PlayerController
    @FocusState private var focusedID: Int?

    var body: some View {
        HStack {
            ScrollViewReader { proxy in
                // A List so moving through a long channel list stays quick (see the Live TV columns).
                List {
                    ForEach(controller.channels) { ch in
                        ChannelRow(channel: ch, showNumber: controller.model.interface.showChannelNumbers,
                                   isRecording: controller.model.recordings.isRecording(streamID: ch.id)) {
                            controller.selectChannel(ch)
                        }
                        .focused($focusedID, equals: ch.id)
                        .id(ch.id)
                        .listRowStyle()
                    }
                }
                .listStyle(.plain)
                .padding(.vertical, 40)
                // Opens on the channel being watched, so up or down moves to its neighbours.
                .defaultFocus($focusedID, controller.currentChannel?.id)
                .onAppear { if let c = controller.currentChannel { proxy.scrollTo(c.id, anchor: .center) } }
            }
            .frame(width: 760)
            .background(Theme.overlayPanel)
            Spacer()
        }
        .ignoresSafeArea()
    }
}

/// Swipe down: audio, subtitles, decoder, audio delay and stats.
private struct OptionsPanel: View {
    let controller: PlayerController

    var body: some View {
        VStack {
            Spacer()
            HStack(alignment: .top, spacing: 60) {
                column("Audio", scrolls: true) {
                    if controller.audioTracks.isEmpty { Text("Default").foregroundStyle(.secondary) }
                    ForEach(controller.audioTracks) { t in
                        choice(t.title, selected: t.isSelected) { controller.select(t, kind: .audio) }
                    }
                }
                column("Subtitles", scrolls: true) {
                    choice("Off", selected: !controller.subtitleTracks.contains { $0.isSelected }) { controller.select(nil, kind: .subtitle) }
                    ForEach(controller.subtitleTracks) { t in
                        choice(t.title, selected: t.isSelected) { controller.select(t, kind: .subtitle) }
                    }
                }
                if controller.canChooseDecoder {
                    column(controller.decoderOverrideTitle) {
                        ForEach(DecoderOverride.allCases) { d in
                            choice(d.label, selected: controller.decoderOverride == d) { controller.setDecoder(d) }
                        }
                    }
                }
                column("More") {
                    choice("Stats overlay", selected: controller.model.playerSettings.showStatsOverlay) { controller.toggleStats() }
                    if DecoderPolicy.ffmpegAvailable {
                        HStack {
                            Button("−") { controller.setAudioDelay(controller.model.playerSettings.audioDelaySeconds - 0.05) }
                            Text(String(format: "Audio delay %+.2f s", controller.model.playerSettings.audioDelaySeconds)).monospacedDigit()
                            Button("+") { controller.setAudioDelay(controller.model.playerSettings.audioDelaySeconds + 0.05) }
                        }
                    }
                    if controller.canRecord {
                        choice(controller.isRecordingCurrent ? "Stop recording" : "Record", selected: false) { controller.record() }
                    }
                }
            }
            // Every column the same height, so each focus section spans the whole panel. Long track lists
            // scroll inside their column rather than growing the panel off the screen.
            .frame(height: panelHeight)
            .padding(50)
            .frame(maxWidth: .infinity)
            .background(Theme.overlayPanel)
        }
        .ignoresSafeArea()
    }

    private static let rowHeight: CGFloat = 58

    /// Tall enough for the longest column up to 7 rows; longer lists scroll.
    private var panelHeight: CGFloat {
        let rows = max(controller.audioTracks.count, controller.subtitleTracks.count + 1, 4)
        return 50 + CGFloat(min(rows, 7)) * Self.rowHeight
    }

    private func column<C: View>(_ title: String, scrolls: Bool = false, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline).foregroundStyle(Theme.teal)
            if scrolls {
                // Built like the Live TV channel list, which scrolls fast however long it is: a plain List
                // (the focus engine only weighs the visible rows) of flat, unanimated highlights.
                List { content() }
                    .listStyle(.plain)
            } else {
                content()
            }
        }
        .frame(minWidth: 320, maxHeight: .infinity, alignment: .topLeading)
        // Each column is its own focus section: moving left or right from low down a long column still
        // reaches a shorter neighbour, where otherwise there'd be nothing level to move to and focus stuck.
        .tvFocusSection()
    }

    /// A flat highlight, like the channel list: the system's plain style lifts each row and animates it back,
    /// which makes a long list of languages lag as focus runs down it.
    private func choice(_ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle").foregroundStyle(selected ? Theme.teal : .secondary)
                Text(label).lineLimit(1)
            }
        }
        .buttonStyle(.listRow)
        .listRowStyle()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
