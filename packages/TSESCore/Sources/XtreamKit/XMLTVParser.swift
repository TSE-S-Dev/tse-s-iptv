import Foundation

#if canImport(FoundationXML)
import FoundationXML
#endif

/// Streaming XMLTV parser. Guides can be hundreds of megabytes, so it never builds a DOM and can
/// skip channels and times the app doesn't need.
public final class XMLTVParser: NSObject, XMLParserDelegate {
    private let channelFilter: Set<String>?
    private let window: DateInterval?
    private(set) var programmes: [EPGProgramme] = []

    private var current: (channel: String, start: Date, end: Date)?
    private var title = ""
    private var desc = ""
    private var element = ""

    init(channelIDs: Set<String>?, window: DateInterval?) {
        self.channelFilter = channelIDs
        self.window = window
    }

    public static func parse(data: Data, channelIDs: Set<String>? = nil, window: DateInterval? = nil) -> [EPGProgramme] {
        let delegate = XMLTVParser(channelIDs: channelIDs, window: window)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.programmes
    }

    public static func parse(contentsOf url: URL, channelIDs: Set<String>? = nil, window: DateInterval? = nil) -> [EPGProgramme] {
        let delegate = XMLTVParser(channelIDs: channelIDs, window: window)
        guard let parser = XMLParser(contentsOf: url) else { return [] }
        parser.delegate = delegate
        parser.parse()
        return delegate.programmes
    }

    /// XMLTV dates: `20261204193000 +0000` (offset optional, seconds optional).
    static func date(_ s: String) -> Date? {
        let parts = s.split(separator: " ")
        guard let stamp = parts.first, stamp.count >= 12 else { return nil }
        let digits = String(stamp.prefix(14)).padding(toLength: 14, withPad: "0", startingAt: 0)
        var comps = DateComponents()
        func n(_ from: Int, _ len: Int) -> Int? {
            let a = digits.index(digits.startIndex, offsetBy: from)
            return Int(digits[a..<digits.index(a, offsetBy: len)])
        }
        comps.year = n(0, 4); comps.month = n(4, 2); comps.day = n(6, 2)
        comps.hour = n(8, 2); comps.minute = n(10, 2); comps.second = n(12, 2)
        var offset = 0
        if parts.count > 1 {
            let o = parts[1]
            if o.count == 5, let sign = o.first, let h = Int(o.dropFirst().prefix(2)), let m = Int(o.suffix(2)) {
                offset = (h * 3600 + m * 60) * (sign == "-" ? -1 : 1)
            }
        }
        comps.timeZone = TimeZone(secondsFromGMT: offset)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal.date(from: comps)
    }

    public func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                       qualifiedName qName: String?, attributes: [String: String] = [:]) {
        element = name
        guard name == "programme" else { return }
        guard let channel = attributes["channel"],
              let start = attributes["start"].flatMap(Self.date),
              let stop = attributes["stop"].flatMap(Self.date) else { current = nil; return }
        if let filter = channelFilter, !filter.contains(channel) { current = nil; return }
        if let window, !(start < window.end && stop > window.start) { current = nil; return }
        current = (channel, start, stop)
        title = ""; desc = ""
    }

    public func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard current != nil else { return }
        if element == "title" { title += string } else if element == "desc" { desc += string }
    }

    public func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
        if name == "programme", let c = current {
            let d = desc.trimmingCharacters(in: .whitespacesAndNewlines)
            programmes.append(EPGProgramme(channelID: c.channel,
                                           title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                                           description: d.isEmpty ? nil : d,
                                           start: c.start, end: c.end))
            current = nil
        }
        element = ""
    }
}
