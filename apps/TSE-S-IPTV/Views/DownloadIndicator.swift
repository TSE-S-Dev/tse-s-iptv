import SwiftUI
import RecordKit

/// The Download button on a film page, or the download icon beside an episode. Once a download starts it
/// shows what it's doing: waiting, a ring filling up with the percentage, paused, or downloaded.
struct DownloadControl: View {
    @Environment(AppModel.self) private var model
    let state: DownloadManager.State?
    /// Icon only, for episode rows.
    var compact = false
    var name: String = ""
    let start: () -> Void

    var body: some View {
        Button {
            switch state {
            case nil, .failed?: start()
            case .complete?: model.toast = "\(name.isEmpty ? "This" : name) is downloaded: play it from the Library"
            default: model.toast = "Downloading: see its progress in the Library"
            }
        } label: {
            if compact {
                icon.accessibilityLabel(text)
            } else {
                HStack(spacing: Metrics.s(12)) {
                    icon
                    Text(text).monospacedDigit()
                }
            }
        }
        .accessibilityIdentifier("download")
        .animation(.default, value: state)
    }

    private var text: String {
        switch state {
        case nil: "Download"
        case .queued?: "Waiting to download"
        case .downloading(let f)?: f.map { "Downloading \(Int(($0 * 100).rounded(.down)))%" } ?? "Downloading"
        case .paused?: "Download paused"
        case .complete?: "Downloaded"
        case .failed?: "Download failed, try again"
        }
    }

    @ViewBuilder private var icon: some View {
        switch state {
        case nil: Image(systemName: "arrow.down.circle")
        case .queued?: Image(systemName: "clock")
        case .downloading(let f)?:
            if let f { ProgressRing(fraction: f) } else { ProgressView().controlSize(.small) }
        case .paused?: Image(systemName: "pause.circle")
        case .complete?: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.teal)
        case .failed?: Image(systemName: "exclamationmark.arrow.circlepath")
        }
    }
}

/// A small ring that fills as a download progresses.
struct ProgressRing: View {
    let fraction: Double
    var body: some View {
        ZStack {
            Circle().stroke(.secondary.opacity(0.35), lineWidth: Metrics.s(4))
            Circle().trim(from: 0, to: max(0.02, fraction))
                .stroke(Theme.teal, style: StrokeStyle(lineWidth: Metrics.s(4), lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: Metrics.value(tv: 34, pad: 20, phone: 18), height: Metrics.value(tv: 34, pad: 20, phone: 18))
    }
}
