#if os(iOS)
import AVFoundation
import AVKit
import PlayerKit
import SwiftUI
import UIKit

/// The player screen on iPhone, iPad and Mac. Tap to show or hide the controls, double-tap either side
/// to skip, and on a Mac or with an iPad keyboard: Space plays or pauses, ← → skip, ↑ ↓ change channel,
/// R records, C opens the channel list and Esc closes.
///
/// Picture in Picture keeps the player alive after the screen closes: `PictureInPictureKeeper` holds it
/// until the floating window is closed or tapped to come back full screen.
final class PlayerViewController: UIViewController, AVPictureInPictureControllerDelegate {
    let controller: PlayerController
    private var engineView: UIView?
    private var overlayHost: UIHostingController<PlayerOverlay>!
    private var pip: AVPictureInPictureController?
    private var pipPossible: NSKeyValueObservation?
    /// True while the floating window is up, so leaving the screen doesn't stop playback.
    private(set) var isInPictureInPicture = false
    private var restoringFromPictureInPicture = false
    /// Kept for `viewDidDisappear`, when the view has already left its window.
    private weak var scene: UIWindowScene?

    init(controller: PlayerController) {
        self.controller = controller
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        overlayHost = UIHostingController(rootView: PlayerOverlay(controller: controller))
        overlayHost.view.backgroundColor = .clear
        addChild(overlayHost)
        overlayHost.view.frame = view.bounds
        overlayHost.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(overlayHost.view)
        overlayHost.didMove(toParent: self)

        controller.onEngineChange = { [weak self] in self?.installEngineView() }
        controller.togglePictureInPicture = { [weak self] in self?.togglePictureInPicture() }
        controller.canRotate = PlayerOrientation.isAvailable
        controller.toggleFullScreen = { [weak self] in self?.toggleFullScreen() }
        controller.applyVideoFill = { [weak self] in self?.applyVideoFill() }
        installGestures()
        if controller.engine == nil {
            Task { await controller.start() }
        } else {
            installEngineView()  // back from Picture in Picture
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if controller.canRotate { PlayerOrientation.unlock(scene) }
        if isInPictureInPicture {
            PictureInPictureKeeper.shared.keep(self)
        } else if controller.engine != nil {
            controller.close()
        }
    }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    private func installEngineView() {
        engineView?.removeFromSuperview()
        guard let v = controller.engine?.view else { return }
        v.frame = view.bounds
        v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(v, at: 0)
        engineView = v
        applyVideoFill()
        setUpPictureInPicture()
    }

    // MARK: Full screen and zoom

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let landscape = view.bounds.width > view.bounds.height
        if controller.isLandscape != landscape {
            controller.isLandscape = landscape
            applyVideoFill()
        }
    }

    /// Fills only in landscape: in portrait it would crop most of the picture.
    private func applyVideoFill() {
        controller.engine?.setVideoFill(controller.videoFill && controller.isLandscape)
    }

    private func toggleFullScreen() {
        controller.wantsLandscape = !controller.isLandscape
        PlayerOrientation.lock(controller.wantsLandscape ? .landscape : .portrait, in: scene)
    }

    // MARK: Picture in Picture

    private func setUpPictureInPicture() {
        guard let layer = (controller.engine as? AVPlayerEngine)?.playerLayer,
              AVPictureInPictureController.isPictureInPictureSupported() else {
            pip = nil
            controller.canPictureInPicture = false
            return
        }
        if pip?.playerLayer === layer { return }
        let p = AVPictureInPictureController(playerLayer: layer)
        p?.delegate = self
        // Swiping home while something plays carries on in the floating window.
        p?.canStartPictureInPictureAutomaticallyFromInline = true
        pip = p
        pipPossible = p?.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] p, _ in
            let possible = p.isPictureInPicturePossible
            Task { @MainActor in self?.controller.canPictureInPicture = possible }
        }
    }

    private func togglePictureInPicture() {
        guard let pip else { return }
        if pip.isPictureInPictureActive { pip.stopPictureInPicture() } else { pip.startPictureInPicture() }
    }

    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ p: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            isInPictureInPicture = true
            // Back to the app while the video carries on in the corner.
            controller.model.nowPlaying = nil
        }
    }

    nonisolated func pictureInPictureController(_ p: AVPictureInPictureController,
                                                restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void) {
        MainActor.assumeIsolated {
            restoringFromPictureInPicture = true
            // Present the same player again: PlayerScreen picks this controller up from the keeper.
            controller.model.nowPlaying = controller.request
        }
        completion(true)
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ p: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            isInPictureInPicture = false
            if restoringFromPictureInPicture {
                restoringFromPictureInPicture = false
            } else if view.window == nil {
                // The floating window was closed: playback ends.
                PictureInPictureKeeper.shared.release(self)
                controller.close()
            }
        }
    }

    // MARK: Touch

    private func installGestures() {
        view.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:))))
        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        double.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: self, action: #selector(tapped))
        single.require(toFail: double)
        view.addGestureRecognizer(double)
        view.addGestureRecognizer(single)
    }

    /// Pinch out to zoom the picture to fill the screen, in to fit it again (landscape only).
    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        guard g.state == .ended, controller.isLandscape else { return }
        if g.scale > 1.1 { controller.videoFill = true } else if g.scale < 0.9 { controller.videoFill = false }
    }

    @objc private func tapped() {
        if controller.infoVisible { controller.infoVisible = false } else { controller.showInfo() }
    }

    /// Left third skips back, right third skips forward; on live TV, changes channel.
    @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
        let x = g.location(in: view).x / max(1, view.bounds.width)
        guard x < 0.34 || x > 0.66 else { return }
        if controller.isLive { controller.zap(by: x > 0.5 ? 1 : -1) } else { controller.skip(forward: x > 0.5) }
    }

    // MARK: Keyboard (Mac, and iPad with a keyboard)

    override var canBecomeFirstResponder: Bool { true }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
        scene = view.window?.windowScene
        // Opens in landscape (or however the full-screen button last left it), whatever rotation lock says.
        if controller.canRotate { PlayerOrientation.lock(controller.wantsLandscape ? .landscape : .portrait, in: scene) }
    }

    override var keyCommands: [UIKeyCommand]? {
        func key(_ input: String, _ title: String, _ action: Selector, _ mods: UIKeyModifierFlags = []) -> UIKeyCommand {
            let c = UIKeyCommand(title: title, action: action, input: input, modifierFlags: mods)
            c.wantsPriorityOverSystemBehavior = true
            return c
        }
        var commands = [
            key(" ", "Play or Pause", #selector(keyPlayPause)),
            key(UIKeyCommand.inputLeftArrow, "Back", #selector(keyLeft)),
            key(UIKeyCommand.inputRightArrow, "Forward", #selector(keyRight)),
            key(UIKeyCommand.inputEscape, "Close", #selector(keyEscape)),
        ]
        if controller.isLive {
            commands += [key(UIKeyCommand.inputUpArrow, "Next Channel", #selector(keyUp)),
                         key(UIKeyCommand.inputDownArrow, "Previous Channel", #selector(keyDown)),
                         key("c", "Channels", #selector(keyChannels))]
        }
        if controller.canRecord { commands.append(key("r", "Record", #selector(keyRecord))) }
        return commands
    }

    @objc private func keyPlayPause() { controller.togglePlay() }
    @objc private func keyLeft() { controller.isLive && controller.duration == nil ? controller.showInfo() : controller.skip(forward: false) }
    @objc private func keyRight() { controller.isLive && controller.duration == nil ? controller.showInfo() : controller.skip(forward: true) }
    @objc private func keyUp() { controller.zap(by: 1) }
    @objc private func keyDown() { controller.zap(by: -1) }
    @objc private func keyChannels() { controller.panel = .channels }
    @objc private func keyRecord() { controller.record() }
    @objc private func keyEscape() {
        if controller.panel != .none { controller.panel = .none } else { controller.close() }
    }
}

/// The orientation the app allows: everything, except while the player has locked it on iPhone.
/// `AppDelegate` hands this to the system. iPadOS ignores an app's rotation requests (the app's windows can
/// share the screen), so on iPad the player turns only with the iPad itself.
@MainActor
enum PlayerOrientation {
    private(set) static var mask: UIInterfaceOrientationMask = .all

    /// iPhone only; not the iPad, the Mac app, nor the iPhone app running on a Mac.
    static var isAvailable: Bool {
        #if targetEnvironment(macCatalyst)
        false
        #else
        !ProcessInfo.processInfo.isiOSAppOnMac && UIDevice.current.userInterfaceIdiom == .phone
        #endif
    }

    /// Turns to `orientation` and holds it there, even with rotation lock on.
    static func lock(_ orientation: UIInterfaceOrientationMask, in scene: UIWindowScene?) {
        mask = orientation
        update(scene, to: orientation)
    }

    /// Back to the app's own orientations, and to portrait.
    static func unlock(_ scene: UIWindowScene?) {
        guard mask != .all else { return }
        mask = .all
        update(scene, to: .portrait)
    }

    private static func update(_ scene: UIWindowScene?, to orientation: UIInterfaceOrientationMask?) {
        guard let scene else { return }
        for window in scene.windows {
            var vc = window.rootViewController
            while let v = vc {
                v.setNeedsUpdateOfSupportedInterfaceOrientations()
                vc = v.presentedViewController
            }
        }
        if let orientation {
            // UIKit calls this on a background queue: it mustn't be tied to the main actor, or it traps.
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientation)) { @Sendable error in
                print("Player orientation: \(error.localizedDescription)")
            }
        }
    }
}

/// Holds the player while it plays in Picture in Picture with its screen closed.
@MainActor
final class PictureInPictureKeeper {
    static let shared = PictureInPictureKeeper()
    private var kept: PlayerViewController?

    func keep(_ vc: PlayerViewController) { kept = vc }

    func release(_ vc: PlayerViewController) { if kept === vc { kept = nil } }

    /// The kept player when coming back to the same request. Starting something else ends it first.
    func take(for request: PlaybackRequest) -> PlayerViewController? {
        guard let vc = kept else { return nil }
        kept = nil
        if vc.controller.request.id == request.id { return vc }
        vc.controller.close()
        return nil
    }
}

/// The AirPlay button.
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .white
        v.activeTintColor = UIColor(Theme.teal)
        v.prioritizesVideoDevices = true
        return v
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

/// On-screen controls over the video, shown with the info bar.
struct TouchControls: View {
    @Bindable var controller: PlayerController

    var body: some View {
        VStack {
            HStack(spacing: 18) {
                circle("xmark", label: "Close") { controller.close() }
                Spacer()
                if controller.canRecord {
                    circle(controller.isRecordingCurrent ? "stop.circle" : "record.circle",
                           label: controller.isRecordingCurrent ? "Stop recording" : "Record",
                           tint: controller.isRecordingCurrent ? Theme.pink : .white) { controller.record() }
                }
                if controller.isLive && controller.channels.count > 1 {
                    circle("list.bullet", label: "Channels") { controller.panel = .channels }
                }
                circle("captions.bubble", label: "Audio and subtitles") { controller.panel = .options }
                if controller.canPictureInPicture {
                    circle("pip.enter", label: "Picture in Picture") { controller.togglePictureInPicture?() }
                }
                AirPlayButton().frame(width: 44, height: 44)
                    .background(.black.opacity(0.45), in: Circle())
                    .accessibilityLabel("AirPlay")
            }
            Spacer()
            HStack(spacing: 56) {
                if controller.isLive && controller.channels.count > 1 {
                    big("chevron.backward.2", label: "Previous channel") { controller.zap(by: -1) }
                } else if !controller.isLive {
                    big("gobackward.\(controller.model.playerSettings.skipSeconds)", label: "Back") { controller.skip(forward: false) }
                }
                big(controller.state == .playing ? "pause.fill" : "play.fill",
                    label: controller.state == .playing ? "Pause" : "Play", size: 64) { controller.togglePlay() }
                if controller.isLive && controller.channels.count > 1 {
                    big("chevron.forward.2", label: "Next channel") { controller.zap(by: 1) }
                } else if !controller.isLive {
                    big("goforward.\(controller.model.playerSettings.skipSeconds)", label: "Forward") { controller.skip(forward: true) }
                }
            }
            Spacer()
        }
        .buttonStyle(.plain)
    }

    private func circle(_ symbol: String, label: String, tint: Color = .white, action: @escaping () -> Void) -> some View {
        Button {
            action()
            controller.showInfo()
        } label: {
            Image(systemName: symbol).font(.title3.weight(.semibold)).foregroundStyle(tint)
                .frame(width: 44, height: 44)
                .background(.black.opacity(0.45), in: Circle())
        }
        .hoverEffect()
        .accessibilityLabel(label)
    }

    private func big(_ symbol: String, label: String, size: CGFloat = 40, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .semibold)).foregroundStyle(.white)
                .shadow(color: .black.opacity(0.6), radius: 8)
                .frame(width: size + 30, height: size + 30)
                .contentShape(Rectangle())
        }
        .hoverEffect()
        .accessibilityLabel(label)
    }
}

/// Zoom (landscape, iPhone and iPad) and full screen (iPhone), at the bottom right above the info bar.
struct ScreenButtons: View {
    @Bindable var controller: PlayerController

    var body: some View {
        HStack(spacing: 14) {
            Spacer()
            if controller.isLandscape {
                button(controller.videoFill ? "rectangle.arrowtriangle.2.inward" : "rectangle.arrowtriangle.2.outward",
                       label: controller.videoFill ? "Fit to screen" : "Zoom to fill") { controller.videoFill.toggle() }
            }
            if controller.canRotate {
                button(controller.isLandscape ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                       label: controller.isLandscape ? "Exit full screen" : "Full screen") { controller.toggleFullScreen?() }
            }
        }
        .buttonStyle(.plain)
    }

    private func button(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button {
            action()
            controller.showInfo()
        } label: {
            Image(systemName: symbol).font(.title3.weight(.semibold)).foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(.black.opacity(0.45), in: Circle())
        }
        .accessibilityLabel(label)
    }
}

/// The channel list as a sheet.
struct ChannelSheet: View {
    let controller: PlayerController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List(controller.channels) { ch in
                    ChannelRow(channel: ch, showNumber: controller.model.interface.showChannelNumbers,
                               isRecording: controller.model.recordings.isRecording(streamID: ch.id)) {
                        controller.selectChannel(ch)
                        dismiss()
                    }
                    .listRowBackground(ch.id == controller.currentChannel?.id ? Theme.violet.opacity(0.35) : Color.clear)
                    .id(ch.id)
                }
                .listStyle(.plain)
                .onAppear { if let c = controller.currentChannel { proxy.scrollTo(c.id, anchor: .center) } }
            }
            .navigationTitle("Channels")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Audio, subtitles, decoder and stats as a sheet.
struct OptionsSheet: View {
    let controller: PlayerController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                // Each opens its own page, so a long list of languages doesn't push everything else away.
                Section {
                    NavigationLink {
                        TrackPage(title: "Audio", controller: controller, kind: .audio)
                    } label: {
                        LabeledContent("Audio", value: controller.audioTracks.first(where: \.isSelected)?.title ?? "Default")
                    }
                    NavigationLink {
                        TrackPage(title: "Subtitles", controller: controller, kind: .subtitle)
                    } label: {
                        LabeledContent("Subtitles", value: controller.subtitleTracks.first(where: \.isSelected)?.title ?? "Off")
                    }
                }
                if controller.canChooseDecoder {
                    Section(controller.decoderOverrideTitle) {
                        ForEach(DecoderOverride.allCases) { d in
                            choice(d.label, selected: controller.decoderOverride == d) { controller.setDecoder(d) }
                        }
                    }
                }
                Section("More") {
                    Toggle("Stats overlay", isOn: Binding(get: { controller.model.playerSettings.showStatsOverlay },
                                                          set: { _ in controller.toggleStats() }))
                }
            }
            .navigationTitle("Audio and Subtitles")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func choice(_ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        TrackChoice(label: label, selected: selected, action: action)
    }
}

/// The audio or subtitle tracks, one page each.
private struct TrackPage: View {
    let title: String
    let controller: PlayerController
    let kind: MediaTrack.Kind

    var body: some View {
        let tracks = kind == .audio ? controller.audioTracks : controller.subtitleTracks
        List {
            if kind == .subtitle {
                TrackChoice(label: "Off", selected: !tracks.contains { $0.isSelected }) { controller.select(nil, kind: .subtitle) }
            } else if tracks.isEmpty {
                Text("Default").foregroundStyle(.secondary)
            }
            ForEach(tracks) { t in
                TrackChoice(label: t.title, selected: t.isSelected) { controller.select(t, kind: kind) }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct TrackChoice: View {
    let label: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(label).foregroundStyle(.primary)
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(Theme.teal) }
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
#endif
