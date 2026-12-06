import SwiftUI
import UIKit

/// Shows the Share to Mac PIN in its own window above everything else, including the player and
/// full-screen guide, when TSE-S Dock asks to pair. Closes when the Mac pairs, after 3 minutes, or on Menu.
@MainActor
final class PINPromptWindow {
    static let shared = PINPromptWindow()
    private var window: UIWindow?

    func show(_ prompt: PINPrompt, share: ShareController) {
        let view = PINPromptView(deviceName: prompt.deviceName, share: share)
        if let host = window?.rootViewController as? UIHostingController<PINPromptView> {
            host.rootView = view
            return
        }
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) ?? UIApplication.shared.connectedScenes.first as? UIWindowScene
        else { return }
        let w = UIWindow(windowScene: scene)
        w.windowLevel = .alert
        let host = UIHostingController(rootView: view)
        host.view.backgroundColor = .clear
        w.rootViewController = host
        w.makeKeyAndVisible()
        window = w
    }

    func hide() {
        guard let w = window else { return }
        w.isHidden = true
        window = nil
        // Hand focus back to the app's own window.
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first { $0 !== w && !$0.isHidden }?.makeKey()
    }
}

struct PINPromptView: View {
    let deviceName: String
    let share: ShareController

    var body: some View {
        ZStack {
            Color.black.opacity(0.75).ignoresSafeArea()
            VStack(spacing: Metrics.s(28)) {
                Image(systemName: "macbook.and.appletv").font(.system(size: Metrics.s(80))).foregroundStyle(Theme.teal)
                Text("Pair \(deviceName)").font(.title2.weight(.bold))
                Text("Type this PIN in TSE-S Dock on the Mac:").foregroundStyle(.secondary)
                Text(share.pin.map { String($0) }.joined(separator: " "))
                    .font(.system(size: Metrics.s(96), weight: .bold, design: .monospaced))
                    .accessibilityLabel("PIN \(share.pin.map { String($0) }.joined(separator: " "))")
                Button("Done") { share.dismissPINPrompt() }
                    .padding(.top, Metrics.s(12))
            }
            .padding(Metrics.s(60))
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 36))
        }
        .tvExitCommand { share.dismissPINPrompt() }
    }
}
