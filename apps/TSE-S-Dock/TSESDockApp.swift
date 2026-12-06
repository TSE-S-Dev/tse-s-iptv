import RecordKit
import ShareKit
import SwiftUI

@main
struct TSESDockApp: App {
    @State private var model = DockModel()

    var body: some Scene {
        MenuBarExtra {
            DockMenuView()
                .environment(model)
                .frame(width: 400)
        } label: {
            Image(systemName: model.recordings.contains { $0.state.hasPrefix("Recording") } ? "record.circle.fill" : "play.tv")
                .task { model.start() }
        }
        .menuBarExtraStyle(.window)
    }
}

struct DockMenuView: View {
    @Environment(DockModel.self) private var model
    @State private var pinFor: String?
    @State private var pin = ""
    @State private var pairError: String?

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("TSE-S Dock").font(.headline)
                Spacer()
                if model.isSyncing { ProgressView().controlSize(.small) }
                Button { Task { await model.sync() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("Check now (wakes the Apple TVs)")
            }

            GroupBox("Apple TVs") {
                VStack(alignment: .leading, spacing: 8) {
                    if model.browser.services.isEmpty {
                        Text("Looking for Apple TVs… Turn on Settings › Share to Mac in TSE-S IPTV.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(model.browser.services) { tv in
                        HStack {
                            Image(systemName: "appletv")
                            VStack(alignment: .leading) {
                                Text(tv.name)
                                HStack(spacing: 4) {
                                    if tv.secure { Image(systemName: "lock.fill").help("HTTPS") }
                                    if let known = model.browser.knownEndpoint(for: tv.name) { Text("\(known.host):\(known.port)") }
                                    if let cert = model.certificate(of: tv.name) { Text("· \(cert)").help("Certificate: compare with Settings › Share to Mac on the TV") }
                                }
                                .font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if model.isPaired(tv.name) {
                                Label("Paired", systemImage: "checkmark.circle.fill").labelStyle(.iconOnly).foregroundStyle(.green)
                                Button("Unpair") { model.unpair(tv.name) }.buttonStyle(.borderless)
                            } else {
                                Button("Pair…") { pinFor = tv.name; pin = ""; pairError = nil; Task { await model.showPIN(on: tv.name) } }
                            }
                        }
                        if model.needsTVUpdate(tv) {
                            Text("Update TSE-S IPTV on this TV to copy automatically. Until then, use Check now.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if pinFor == tv.name {
                            HStack {
                                TextField("6-digit PIN on the TV", text: $pin).textFieldStyle(.roundedBorder).frame(width: 170)
                                Button("Pair") {
                                    Task {
                                        do { try await model.pair(tv.name, pin: pin); pinFor = nil }
                                        catch { pairError = error.localizedDescription }
                                    }
                                }
                                .keyboardShortcut(.defaultAction)
                                Button("Cancel") { pinFor = nil }
                            }
                            HStack(spacing: 4) {
                                Text("The PIN is on the TV screen.").font(.caption).foregroundStyle(.secondary)
                                Button("Show it again") { Task { await model.showPIN(on: tv.name) } }
                                    .buttonStyle(.link).font(.caption)
                            }
                            if let pairError { Text(pairError).font(.caption).foregroundStyle(.red) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            GroupBox("Transfers") {
                VStack(alignment: .leading, spacing: 6) {
                    if model.transfers.isEmpty { Text("Nothing copied yet.").font(.caption).foregroundStyle(.secondary) }
                    ForEach(model.transfers.prefix(6)) { t in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.title).lineLimit(1)
                            switch t.state {
                            case .queued: Text("Waiting").font(.caption).foregroundStyle(.secondary)
                            case .running: ProgressView(value: t.fraction ?? 0)
                            case .done: Text("Copied from \(t.tv)").font(.caption).foregroundStyle(.secondary)
                            case .failed(let m): Text(m).font(.caption).foregroundStyle(.red).lineLimit(2)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !model.recordings.isEmpty {
                GroupBox("Recording on this Mac") {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(model.recordings) { r in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(r.job.title).lineLimit(1)
                                    Text("\(r.job.channelName) · \(r.state)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Button { model.cancelRecording(r.id) } label: { Image(systemName: "xmark.circle") }.buttonStyle(.borderless)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            Toggle("Copy new recordings and downloads automatically", isOn: $model.autoPull)
            Toggle("Record the Apple TV's schedule on this Mac", isOn: $model.backgroundRecorder)
            Toggle("Open at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.launchAtLogin = $0 }))
            Picker("Save recordings as", selection: $model.fileFormat) {
                ForEach(RecordingFileFormat.allCases) { Text($0.label).tag($0) }
            }
            .help("MP4 plays in QuickTime. Recordings are copied into the MP4 without re-encoding; subtitles and teletext are left out.")

            HStack {
                Text(model.folder.path(percentEncoded: false)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Change…") { model.chooseFolder() }
                Button("Show") { model.revealFolder() }
            }

            if let e = model.lastError { Text(e).font(.caption).foregroundStyle(.red) }
            Divider()
            HStack {
                if let last = model.lastSync { Text("Checked \(last.formatted(date: .omitted, time: .shortened))").font(.caption2).foregroundStyle(.secondary) }
                Spacer()
                Button("Quit TSE-S Dock") { NSApplication.shared.terminate(nil) }
            }
        }
        .padding(16)
    }
}
