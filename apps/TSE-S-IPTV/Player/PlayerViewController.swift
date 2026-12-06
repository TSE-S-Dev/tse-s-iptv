import PlayerKit
import SwiftUI
import UIKit

#if os(tvOS)
/// The player screen. UIKit is used here (only) so presses and swipes on the Siri Remote can be told apart:
/// click up/down changes channel, swipe up opens the channel list, swipe down opens audio/subtitles/decoder/stats,
/// click left/right skips, long-press Select or double Play/Pause records, Menu closes.
final class PlayerViewController: UIViewController {
    let controller: PlayerController
    private var engineView: UIView?
    private var overlayHost: UIHostingController<PlayerOverlay>!
    private var remoteGestures: [UIGestureRecognizer] = []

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
        controller.onPanelChange = { [weak self] in self?.panelChanged() }
        installGestures()
        Task { await controller.start() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if controller.engine != nil { controller.close() }
    }

    private func installEngineView() {
        engineView?.removeFromSuperview()
        guard let v = controller.engine?.view else { return }
        v.frame = view.bounds
        v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(v, at: 0)
        engineView = v
    }

    // MARK: Remote

    private func installGestures() {
        func tap(_ type: UIPress.PressType, taps: Int = 1, _ action: Selector) -> UITapGestureRecognizer {
            let g = UITapGestureRecognizer(target: self, action: action)
            g.allowedPressTypes = [NSNumber(value: type.rawValue)]
            g.numberOfTapsRequired = taps
            return g
        }
        func swipe(_ dir: UISwipeGestureRecognizer.Direction, _ action: Selector) -> UISwipeGestureRecognizer {
            let g = UISwipeGestureRecognizer(target: self, action: action)
            g.direction = dir
            return g
        }

        let doublePlay = tap(.playPause, taps: 2, #selector(record))
        let singlePlay = tap(.playPause, #selector(playPause))
        singlePlay.require(toFail: doublePlay)
        let longSelect = UILongPressGestureRecognizer(target: self, action: #selector(longSelect(_:)))
        longSelect.allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
        longSelect.minimumPressDuration = 0.8
        let select = tap(.select, #selector(selectPressed))
        select.require(toFail: longSelect)

        remoteGestures = [
            doublePlay, singlePlay, longSelect, select,
            tap(.upArrow, #selector(up)), tap(.downArrow, #selector(down)),
            tap(.leftArrow, #selector(left)), tap(.rightArrow, #selector(right)),
            swipe(.up, #selector(swipeUp)), swipe(.down, #selector(swipeDown)),
            swipe(.left, #selector(swipeLeft)), swipe(.right, #selector(swipeRight)),
        ]
        remoteGestures.forEach(view.addGestureRecognizer)
        // Menu stays active while a panel is open, to close it.
        view.addGestureRecognizer(tap(.menu, #selector(menu)))
    }

    @objc private func playPause() { controller.togglePlay() }
    @objc private func record() { controller.record() }
    @objc private func selectPressed() { controller.infoVisible ? (controller.infoVisible = false) : controller.showInfo() }
    @objc private func longSelect(_ g: UILongPressGestureRecognizer) { if g.state == .began { controller.record() } }
    // Up = next channel, down = previous, the same as swiping.
    @objc private func up() { controller.isLive ? controller.zap(by: 1) : controller.showInfo() }
    @objc private func down() { controller.isLive ? controller.zap(by: -1) : controller.showInfo() }
    @objc private func left() { controller.skip(forward: false) }
    @objc private func right() { controller.skip(forward: true) }
    /// Settings › Playback › Remote: swipes change channel instead of opening the panels.
    private var swipesChangeChannel: Bool { controller.isLive && controller.model.interface.liveSwipes == .channels }

    @objc private func swipeUp() {
        if swipesChangeChannel { controller.zap(by: 1) }  // up = next channel
        else if controller.isLive { controller.panel = .channels }
        else { controller.showInfo() }
    }
    @objc private func swipeDown() { swipesChangeChannel ? controller.zap(by: -1) : (controller.panel = .options) }
    @objc private func swipeLeft() { if swipesChangeChannel { controller.panel = .channels } }
    @objc private func swipeRight() { if swipesChangeChannel { controller.panel = .options } }

    @objc private func menu() {
        if controller.panel != .none {
            controller.panel = .none
        } else {
            controller.close()
        }
    }

    private func panelChanged() {
        let open = controller.panel != .none
        remoteGestures.forEach { $0.isEnabled = !open }
        if open { controller.infoVisible = true } else { controller.showInfo() }
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        controller.panel != .none ? [overlayHost] : super.preferredFocusEnvironments
    }
}

#endif

struct PlayerScreen: UIViewControllerRepresentable {
    @Environment(AppModel.self) private var model
    let request: PlaybackRequest

    func makeUIViewController(context: Context) -> PlayerViewController {
        #if os(iOS)
        // Back from Picture in Picture: the same player, still playing, rather than a new one.
        if let kept = PictureInPictureKeeper.shared.take(for: request) { return kept }
        #endif
        return PlayerViewController(controller: PlayerController(model: model, request: request))
    }

    func updateUIViewController(_ vc: PlayerViewController, context: Context) {}
}
