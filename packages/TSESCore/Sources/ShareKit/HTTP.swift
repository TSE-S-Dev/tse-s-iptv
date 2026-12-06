import Foundation

public struct HTTPRequest: Sendable {
    public var method: String
    public var path: String
    public var query: [String: String]
    public var headers: [String: String]  // lower-cased names
    public var body: Data

    public func header(_ name: String) -> String? { headers[name.lowercased()] }

    public var cookies: [String: String] {
        guard let raw = header("cookie") else { return [:] }
        var out: [String: String] = [:]
        for part in raw.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if kv.count == 2 { out[kv[0]] = kv[1] }
        }
        return out
    }

    /// Path split into components: `/api/items/abc/file` → `["api", "items", "abc", "file"]`.
    public var pathComponents: [String] { path.split(separator: "/").map(String.init) }
}

public enum HTTPParser {
    public static let maxHeaderBytes = 16 * 1024
    public static let maxBodyBytes = 64 * 1024

    public enum Result: Sendable {
        case incomplete
        case invalid
        case complete(HTTPRequest, consumed: Int)
    }

    /// Parses one HTTP/1.1 request from the start of `data`.
    public static func parse(_ data: Data) -> Result {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerEnd = data.range(of: separator) else {
            return data.count > maxHeaderBytes ? .invalid : .incomplete
        }
        guard let headText = String(data: data[data.startIndex..<headerEnd.lowerBound], encoding: .utf8) else { return .invalid }
        var lines = headText.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return .invalid }
        let method = String(requestLine[0]).uppercased()
        let target = String(requestLine[1])

        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }

        let length = Int(headers["content-length"] ?? "0") ?? 0
        guard length >= 0, length <= maxBodyBytes else { return .invalid }
        let bodyStart = headerEnd.upperBound
        guard data.count - (bodyStart - data.startIndex) >= length else { return .incomplete }
        let body = data[bodyStart..<(bodyStart + length)]

        let comps = URLComponents(string: target)
        var query: [String: String] = [:]
        for item in comps?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        let path = comps?.percentEncodedPath.removingPercentEncoding ?? target

        return .complete(HTTPRequest(method: method, path: path.isEmpty ? "/" : path, query: query, headers: headers, body: Data(body)),
                         consumed: bodyStart - data.startIndex + length)
    }
}

/// A single `Range: bytes=…` request, resolved against the file size.
public struct ByteRange: Equatable, Sendable {
    public var start: Int64
    public var end: Int64  // inclusive
    public var length: Int64 { end - start + 1 }

    /// Supports `bytes=500-999`, `bytes=500-` and `bytes=-500`. Multiple ranges are not supported
    /// (the first one is used). Returns nil for an unsatisfiable range.
    public static func parse(_ header: String?, fileSize: Int64) -> ByteRange?? {
        guard let header, header.lowercased().hasPrefix("bytes=") else { return .some(nil) }  // no range: whole file
        let spec = header.dropFirst(6).split(separator: ",").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        let parts = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, fileSize > 0 else { return nil }
        if parts[0].isEmpty {
            guard let suffix = Int64(parts[1]), suffix > 0 else { return nil }
            return ByteRange(start: max(0, fileSize - suffix), end: fileSize - 1)
        }
        guard let start = Int64(parts[0]), start < fileSize else { return nil }
        let end = parts[1].isEmpty ? fileSize - 1 : min(Int64(parts[1]) ?? (fileSize - 1), fileSize - 1)
        guard end >= start else { return nil }
        return ByteRange(start: start, end: end)
    }
}

public struct HTTPResponse: Sendable {
    public var status: Int
    public var headers: [(String, String)]
    public var body: Body

    public enum Body: Sendable {
        case data(Data)
        case file(URL, ByteRange?, size: Int64)
    }

    public init(status: Int, headers: [(String, String)] = [], body: Body = .data(Data())) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public static func json<T: Encodable>(_ value: T, status: Int = 200, extraHeaders: [(String, String)] = []) -> HTTPResponse {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let data = (try? enc.encode(value)) ?? Data("{}".utf8)
        return HTTPResponse(status: status, headers: [("Content-Type", "application/json; charset=utf-8")] + extraHeaders, body: .data(data))
    }

    public static func error(_ status: Int, _ message: String) -> HTTPResponse {
        json(["error": message], status: status)
    }

    public static func html(_ html: String) -> HTTPResponse {
        HTTPResponse(status: 200, headers: [("Content-Type", "text/html; charset=utf-8"),
                                            ("Content-Security-Policy", "default-src 'self'; style-src 'self' 'unsafe-inline'; script-src 'self' 'unsafe-inline'; img-src 'self' http: https: data:")],
                     body: .data(Data(html.utf8)))
    }

    var contentLength: Int64 {
        switch body {
        case .data(let d): return Int64(d.count)
        case .file(_, let range, let size): return range?.length ?? size
        }
    }

    func head() -> Data {
        var s = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        var names = Set<String>()
        for (k, v) in headers { s += "\(k): \(v)\r\n"; names.insert(k.lowercased()) }
        if !names.contains("content-length") { s += "Content-Length: \(contentLength)\r\n" }
        s += "Connection: close\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n\r\n"
        return Data(s.utf8)
    }

    static func reason(_ code: Int) -> String {
        switch code {
        case 200: "OK"; case 204: "No Content"; case 206: "Partial Content"
        case 400: "Bad Request"; case 401: "Unauthorized"; case 403: "Forbidden"; case 404: "Not Found"
        case 405: "Method Not Allowed"; case 416: "Range Not Satisfiable"; case 423: "Locked"; case 429: "Too Many Requests"
        default: code < 400 ? "OK" : "Error"
        }
    }
}
