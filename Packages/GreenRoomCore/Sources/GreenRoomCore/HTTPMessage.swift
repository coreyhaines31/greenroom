import Foundation

/// A small HTTP/1.1 request, written out by hand. Green Room talks to lights on the local
/// network over a plain socket, because URLSession refuses plain HTTP unless the app opts out
/// of App Transport Security, and can't connect to a Bonjour service without resolving it first.
public struct HTTPRequest: Sendable, Equatable {
    public var method: String
    public var path: String
    public var host: String
    public var body: Data?
    public var contentType: String?

    public init(method: String, path: String, host: String, body: Data? = nil, contentType: String? = nil) {
        self.method = method
        self.path = path
        self.host = host
        self.body = body
        self.contentType = contentType
    }

    /// The bytes to send. Asks the server to close when it's done, so the end of the stream
    /// ends the response even when the server sends no length.
    public func encoded() -> Data {
        var lines = ["\(method) \(path) HTTP/1.1", "Host: \(host)", "Accept: application/json", "Connection: close"]
        if let body {
            if let contentType { lines.append("Content-Type: \(contentType)") }
            lines.append("Content-Length: \(body.count)")
        }
        var data = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        if let body { data.append(body) }
        return data
    }
}

public struct HTTPResponse: Sendable, Equatable {
    public var status: Int
    /// Names in lowercase, since servers differ on capitals.
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

public enum HTTPParseError: Error, Sendable, Equatable {
    /// Not HTTP, or cut off before the response was whole.
    case malformed
}

public enum HTTPResponseParser {
    private static let headerEnd = Data("\r\n\r\n".utf8)
    private static let lineEnd = Data("\r\n".utf8)

    /// Reads a response from the bytes received so far.
    ///
    /// Returns nil while more bytes are needed. The body ends at Content-Length, at the last
    /// chunk, or, when the server gives neither, at the end of the stream.
    /// - Parameter atEnd: the server closed the connection, so no more bytes are coming.
    public static func parse(_ data: Data, atEnd: Bool) throws -> HTTPResponse? {
        guard let split = data.range(of: headerEnd) else {
            if atEnd { throw HTTPParseError.malformed }
            return nil
        }
        guard let head = String(bytes: data[data.startIndex..<split.lowerBound], encoding: .utf8) else {
            throw HTTPParseError.malformed
        }
        var lines = head.components(separatedBy: "\r\n")
        let status = try statusCode(lines.removeFirst())
        let headers = headerFields(lines)
        let rest = Data(data[split.upperBound...])
        // These never have a body, whatever the headers say.
        if status == 204 || status == 304 || (100..<200).contains(status) {
            return HTTPResponse(status: status, headers: headers)
        }
        guard let body = try body(in: rest, headers: headers, atEnd: atEnd) else {
            if atEnd { throw HTTPParseError.malformed }
            return nil
        }
        return HTTPResponse(status: status, headers: headers, body: body)
    }

    /// The whole body, or nil while part of it is still to come.
    static func body(in rest: Data, headers: [String: String], atEnd: Bool) throws -> Data? {
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            return try dechunked(rest)
        }
        if let lengthText = headers["content-length"] {
            guard let length = Int(lengthText), length >= 0 else { throw HTTPParseError.malformed }
            return rest.count >= length ? Data(rest.prefix(length)) : nil
        }
        return atEnd ? rest : nil
    }

    /// "HTTP/1.1 200 OK" gives 200.
    static func statusCode(_ line: String) throws -> Int {
        let parts = line.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2, parts[0].hasPrefix("HTTP/1."), parts[1].count == 3, let status = Int(parts[1]) else {
            throw HTTPParseError.malformed
        }
        return status
    }

    static func headerFields(_ lines: [String]) -> [String: String] {
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return headers
    }

    /// Joins a chunked body. Nil until the zero-length last chunk has arrived.
    static func dechunked(_ data: Data) throws -> Data? {
        var body = Data()
        var rest = data
        while let lineBreak = rest.range(of: lineEnd) {
            // A chunk's size is hex, and may be followed by ";" and extensions.
            let sizeLine = String(bytes: rest[rest.startIndex..<lineBreak.lowerBound], encoding: .utf8) ?? ""
            let sizeText = sizeLine.split(separator: ";").first.map(String.init) ?? ""
            guard let size = Int(sizeText.trimmingCharacters(in: .whitespaces), radix: 16), size >= 0 else {
                throw HTTPParseError.malformed
            }
            if size == 0 { return body }
            let chunk = rest[lineBreak.upperBound...]
            guard chunk.count >= size + lineEnd.count else { return nil }
            body.append(chunk.prefix(size))
            rest = Data(chunk.dropFirst(size + lineEnd.count))
        }
        return nil
    }
}
