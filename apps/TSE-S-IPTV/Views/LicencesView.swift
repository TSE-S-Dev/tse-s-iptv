import SwiftUI
import PlayerKit

/// Settings › About › Licences: where the source is, the third-party notices and the full licence texts.
/// The app ships under the MPL 2.0 with FFmpeg and other libraries under the LGPL, which require all of this.
struct LicencesView: View {
    private struct Doc: Identifiable { let file: String; let title: String; var id: String { file } }
    private static let docs = [
        Doc(file: "NOTICES", title: "Third-party notices"),
        Doc(file: "PolyForm-Noncommercial-1.0.0", title: "PolyForm Noncommercial License 1.0.0"),
        Doc(file: "TRADEMARKS", title: "Trademarks"),
        Doc(file: "LGPL-2.1", title: "GNU Lesser General Public License 2.1"),
        Doc(file: "LGPL-3.0", title: "GNU Lesser General Public License 3.0"),
        Doc(file: "GPL-3.0", title: "GNU General Public License 3.0"),
        Doc(file: "Apache-2.0", title: "Apache License 2.0"),
    ]

    var body: some View {
        List {
            Section {
                Text("TSE-S IPTV is free, and its source code is public under the PolyForm Noncommercial License 1.0.0: anyone may use, change and share it, but not sell it. To play every format, it includes FFmpeg, mpv and other libraries under the GNU LGPL and other licences, listed in the notices.")
                LabeledContent("Source code", value: AppConfig.sourceCodeURL)
                    #if os(tvOS)
                    .focusable()
                    #else
                    .textSelection(.enabled)
                    #endif
            }
            Section("Licences") {
                ForEach(Self.docs) { d in
                    NavigationLink(d.title) { LicenceText(title: d.title, file: d.file) }
                }
            }
        }
        .navigationTitle("Licences")
        .screenBackground()
    }
}

private struct LicenceText: View {
    let title: String
    let file: String
    @State private var paragraphs: [String] = []

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.s(12)) {
                ForEach(paragraphs.indices, id: \.self) { i in
                    Text(paragraphs[i])
                        .font(.system(Metrics.isTV ? .callout : .footnote, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        #if os(tvOS)
                        .focusable()  // each paragraph takes focus, so the remote scrolls through the text
                        #else
                        .textSelection(.enabled)
                        #endif
                }
            }
            .padding(Metrics.s(40))
        }
        .navigationTitle(title)
        .screenBackground()
        .task { paragraphs = Self.load(file) }
    }

    static func load(_ file: String) -> [String] {
        guard let url = Bundle.main.url(forResource: file, withExtension: "txt", subdirectory: "Licences"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return ["Missing: \(file).txt"] }
        return text.replacingOccurrences(of: "{SOURCE_URL}", with: AppConfig.sourceCodeURL)
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .newlines) }
            .filter { !$0.isEmpty }
    }
}
