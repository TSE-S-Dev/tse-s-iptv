import Foundation

/// One entry from a plain M3U/M3U8 playlist (the secondary, non-Xtream mode).
public struct M3UEntry: Sendable, Hashable, Codable, Identifiable {
    public var id: String { url.absoluteString }
    public var name: String
    public var url: URL
    public var group: String?
    public var logoURL: URL?
    public var tvgID: String?
    public var tvgName: String?
    public var duration: Double
    public var attributes: [String: String]
}

public enum M3UParser {
    /// Parses `#EXTM3U` playlists with `#EXTINF:-1 tvg-id="" tvg-logo="" group-title="",Name` lines.
    /// Also handles `#EXTGRP:` groups and tolerates CRLF, BOMs and missing headers.
    public static func parse(_ text: String) -> [M3UEntry] {
        var entries: [M3UEntry] = []
        var pendingInfo: (duration: Double, attrs: [String: String], name: String)?
        var pendingGroup: String?

        let cleaned = text.replacingOccurrences(of: "\u{FEFF}", with: "")
        for rawLine in cleaned.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#EXTINF:") {
                pendingInfo = parseExtInf(String(line.dropFirst("#EXTINF:".count)))
            } else if line.hasPrefix("#EXTGRP:") {
                pendingGroup = String(line.dropFirst("#EXTGRP:".count)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("#") {
                continue
            } else if let url = URL(string: line), url.scheme != nil {
                let info = pendingInfo ?? (-1, [:], url.lastPathComponent)
                entries.append(M3UEntry(
                    name: info.name.isEmpty ? (info.attrs["tvg-name"] ?? url.lastPathComponent) : info.name,
                    url: url,
                    group: info.attrs["group-title"] ?? pendingGroup,
                    logoURL: info.attrs["tvg-logo"].flatMap { $0.isEmpty ? nil : URL(string: $0) },
                    tvgID: info.attrs["tvg-id"].flatMap { $0.isEmpty ? nil : $0 },
                    tvgName: info.attrs["tvg-name"],
                    duration: info.duration,
                    attributes: info.attrs))
                pendingInfo = nil
                pendingGroup = nil
            }
        }
        return entries
    }

    static func parseExtInf(_ body: String) -> (Double, [String: String], String) {
        // The display name follows the first comma that is not inside quotes.
        var inQuotes = false
        var splitIndex: String.Index?
        for i in body.indices {
            let ch = body[i]
            if ch == "\"" { inQuotes.toggle() }
            if ch == "," && !inQuotes { splitIndex = i; break }
        }
        let head = splitIndex.map { String(body[..<$0]) } ?? body
        let name = splitIndex.map { String(body[body.index(after: $0)...]).trimmingCharacters(in: .whitespaces) } ?? ""

        let durationText = head.prefix { !$0.isWhitespace }
        let duration = Double(durationText) ?? -1

        var attrs: [String: String] = [:]
        let scanner = Scanner(string: String(head.dropFirst(durationText.count)))
        scanner.charactersToBeSkipped = .whitespaces
        while !scanner.isAtEnd {
            guard let key = scanner.scanUpToString("=") else { break }
            _ = scanner.scanString("=")
            let value: String
            if scanner.scanString("\"") != nil {
                value = scanner.scanUpToString("\"") ?? ""
                _ = scanner.scanString("\"")
            } else {
                value = scanner.scanUpToCharacters(from: .whitespaces) ?? ""
            }
            attrs[key.trimmingCharacters(in: .whitespaces).lowercased()] = value
        }
        return (duration, attrs, name)
    }
}
