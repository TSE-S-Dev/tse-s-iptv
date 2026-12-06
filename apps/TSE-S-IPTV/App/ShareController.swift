import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Network
import Observation
import RecordKit
import ShareKit
import UIKit
import XtreamKit

/// Settings › Share to Mac: runs the web server and exposes what the TV should show
/// (address, IP, QR code and PIN).
@MainActor
@Observable
final class ShareController {
    private(set) var state: ShareServer.State = .stopped
    var settings: ShareSettings {
        didSet {
            AppConfig.defaults.encode(settings, forKey: "tse-s-iptv.share")
            // HTTPS and the port only take effect on a fresh listener.
            if isOn && (settings.useHTTPS != oldValue.useHTTPS || settings.port != oldValue.port) { start() }
        }
    }
    /// The certificate fingerprint while sharing runs over HTTPS (compare it with TSE-S Dock's).
    private(set) var fingerprint: String?
    var clientProvider: @MainActor @Sendable () -> XtreamClient? = { nil }
    var userAgent: @MainActor () -> String = { XtreamClient.defaultUserAgent }

    let pairing: PairingManager
    /// Mirrors of the pairing state, so screens update when they change.
    private(set) var pin: String
    private(set) var pairedDevices: [PairingManager.PairedDevice]
    /// A Mac that asked to see the PIN; the app shows it over everything until the Mac pairs.
    private(set) var pinPrompt: PINPrompt?
    private var server: ShareServer?
    private var promptTimeout: Task<Void, Never>?
    private var lastPrompt = Date.distantPast
    private let library: MediaLibrary
    private let recordings: RecordingManager

    init(library: MediaLibrary, recordings: RecordingManager) {
        self.library = library
        self.recordings = recordings
        let pairing = PairingManager(defaults: AppConfig.defaults)
        self.pairing = pairing
        pin = pairing.pin
        pairedDevices = pairing.pairedDevices
        settings = AppConfig.defaults.decoded(ShareSettings.self, forKey: "tse-s-iptv.share") ?? ShareSettings()
        pairing.onChange = { [weak self] event in Task { @MainActor in self?.pairingChanged(event) } }
    }

    private func pairingChanged(_ event: PairingManager.Event) {
        pin = pairing.pin
        pairedDevices = pairing.pairedDevices
        if case .paired = event { dismissPINPrompt() }
    }

    /// Shows the PIN over whatever is on screen. Repeated requests within a few seconds are ignored.
    func showPINPrompt(for deviceName: String) {
        guard isOn else { return }
        let now = Date()
        if pinPrompt == nil && now.timeIntervalSince(lastPrompt) < 3 { return }
        lastPrompt = now
        pinPrompt = PINPrompt(deviceName: deviceName)
        promptTimeout?.cancel()
        promptTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(180))
            if !Task.isCancelled { self?.dismissPINPrompt() }
        }
    }

    func dismissPINPrompt() {
        promptTimeout?.cancel()
        promptTimeout = nil
        pinPrompt = nil
    }

    func unpair(_ device: PairingManager.PairedDevice) { pairing.unpair(device) }

    var isOn: Bool {
        switch state { case .running, .starting: true; default: false }
    }

    var port: UInt16? { if case .running(let p) = state { p } else { nil } }

    var deviceName: String { UIDevice.current.name }

    var addresses: [String] {
        guard let port else { return [] }
        let scheme = fingerprint == nil ? "http" : "https"
        return ["\(scheme)://\(LocalAddresses.hostName):\(port)"] + LocalAddresses.ipv4().map { "\(scheme)://\($0):\(port)" }
    }

    func setOn(_ on: Bool) {
        if on { start() } else { stop() }
    }

    func start() {
        server?.stop()
        var tls: NWProtocolTLS.Options?
        fingerprint = nil
        if settings.useHTTPS {
            do {
                let identity = try ShareIdentity.loadOrCreate(label: "cloud.thesoftwareengineer.tse-s-iptv.share.tls",
                                                              commonName: "TSE-S IPTV")
                tls = identity.serverOptions()
                fingerprint = identity.fingerprint
            } catch {
                state = .failed(error.localizedDescription)
                return
            }
        }
        let source = AppShareDataSource(library: library, recordings: recordings, client: clientProvider, userAgent: userAgent())
        let server = ShareServer(dataSource: source, pairing: pairing)
        // Ignore late updates from a server this one replaced (restarting for HTTPS or a new port).
        server.onStateChange = { [weak self, weak server] st in
            Task { @MainActor in if let self, let server, self.server === server { self.state = st } }
        }
        server.onAutoOff = { [weak self] in Task { @MainActor in self?.pairing.endAllSessions(); self?.dismissPINPrompt() } }
        server.onShowPIN = { [weak self] name in Task { @MainActor in self?.showPINPrompt(for: name) } }
        server.start(port: settings.port, name: deviceName, idleTimeout: settings.autoOff.interval, tls: tls)
        self.server = server
    }

    func stop() {
        server?.stop()
        server = nil
        fingerprint = nil
        pairing.endAllSessions()
        dismissPINPrompt()
        state = .stopped
    }

    func newPIN() { pairing.regeneratePIN() }

    /// QR code for the first address, so a phone or Mac camera can open the page.
    func qrCode() -> UIImage? {
        guard let text = addresses.first else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Bridges the library and the recording schedule to the web server.
struct AppShareDataSource: ShareDataSource {
    let library: MediaLibrary
    let recordings: RecordingManager
    let client: @MainActor @Sendable () -> XtreamClient?
    let userAgent: String

    func items() async -> [MediaItem] { await library.all() }
    func item(id: String) async -> MediaItem? { await library.item(id: id) }
    func fileURL(for item: MediaItem) -> URL { library.fileURL(for: item) }
    func delete(id: String) async { await library.delete(id: id) }

    func copiedToMac(id: String) async {
        await library.update(id: id) { $0.copiedToMac = true }
        let policy = await MainActor.run { recordings.settings.autoClean }
        if policy.deleteAfterCopiedToMac { await library.freeSpace(id: id) }
    }

    func scheduleJobs() async -> [ShareAPI.ScheduleJob] {
        await MainActor.run {
            guard let client = client() else { return [] }
            return recordings.upcoming.filter { $0.state == .scheduled }.map {
                ShareAPI.ScheduleJob(id: $0.id, channelName: $0.channelName, title: $0.title, description: $0.programmeDescription,
                                     streamURL: client.urls.live(streamID: $0.streamID, format: .ts), userAgent: userAgent,
                                     start: $0.effectiveStart, end: $0.effectiveEnd)
            }
        }
    }

    func acceptSchedule(ids: [String]) async {
        await MainActor.run { recordings.markHandedToMac(ids: ids) }
    }
}

struct PINPrompt: Identifiable, Equatable {
    let id = UUID()
    let deviceName: String
}
