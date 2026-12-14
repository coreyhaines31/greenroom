import Foundation
@testable import GreenRoomCore
import Testing

struct HTTPMessageTests {
    func parse(_ text: String, atEnd: Bool) throws -> HTTPResponse? {
        try HTTPResponseParser.parse(Data(text.utf8), atEnd: atEnd)
    }

    @Test func writesAGetWithNoBody() {
        let request = HTTPRequest(method: "GET", path: "/elgato/lights", host: "192.168.1.20:9123")
        let expected = "GET /elgato/lights HTTP/1.1\r\nHost: 192.168.1.20:9123\r\n"
            + "Accept: application/json\r\nConnection: close\r\n\r\n"
        #expect(String(bytes: request.encoded(), encoding: .utf8) == expected)
    }

    @Test func writesAPutWithItsLengthInBytesNotCharacters() {
        let body = Data(#"{"name":"é"}"#.utf8)
        let request = HTTPRequest(
            method: "PUT", path: "/elgato/lights", host: "light.local:9123", body: body, contentType: "application/json"
        )
        let text = String(bytes: request.encoded(), encoding: .utf8) ?? ""
        #expect(text.hasPrefix("PUT /elgato/lights HTTP/1.1\r\nHost: light.local:9123\r\n"))
        #expect(text.contains("\r\nContent-Type: application/json\r\nContent-Length: 13\r\n\r\n"))
        #expect(text.hasSuffix(#"{"name":"é"}"#))
    }

    @Test func readsTheStatusLine() throws {
        #expect(try HTTPResponseParser.statusCode("HTTP/1.1 200 OK") == 200)
        #expect(try HTTPResponseParser.statusCode("HTTP/1.0 404 Not Found") == 404)
        // Some small servers leave the words off.
        #expect(try HTTPResponseParser.statusCode("HTTP/1.1 500") == 500)
        for line in ["", "200 OK", "HTTP/2 200", "HTTP/1.1 OK", "HTTP/1.1 20 OK", "SSH-2.0-OpenSSH"] {
            #expect(throws: HTTPParseError.malformed) { try HTTPResponseParser.statusCode(line) }
        }
    }

    @Test func waitsForAllOfABodyWithALength() throws {
        let head = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\ncontent-length: 10\r\n\r\n"
        #expect(try parse("HTTP/1.1 200 OK\r\nContent-Le", atEnd: false) == nil)
        #expect(try parse(head, atEnd: false) == nil)
        #expect(try parse(head + "{\"on\":1", atEnd: false) == nil)
        let whole = try #require(try parse(head + "{\"on\": 1 }", atEnd: false))
        #expect(whole.status == 200)
        #expect(whole.headers["content-type"] == "application/json")
        #expect(String(bytes: whole.body, encoding: .utf8) == "{\"on\": 1 }")
        // Anything past the length isn't part of this response.
        let extra = try #require(try parse(head + "{\"on\": 1 }HTTP/1.1 200", atEnd: true))
        #expect(extra.body.count == 10)
    }

    @Test func aBodyCutShortIsAnErrorOnceTheStreamEnds() {
        let head = "HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\n"
        #expect(throws: HTTPParseError.malformed) { try parse(head + "{\"on\"", atEnd: true) }
        #expect(throws: HTTPParseError.malformed) { try parse("HTTP/1.1 200 OK\r\nContent-Le", atEnd: true) }
        #expect(throws: HTTPParseError.malformed) { try parse("", atEnd: true) }
        #expect(throws: HTTPParseError.malformed) {
            try parse("HTTP/1.1 200 OK\r\nContent-Length: x\r\n\r\n", atEnd: true)
        }
    }

    @Test func readsABodyWithNoLengthToTheEndOfTheStream() throws {
        let text = "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n{\"on\":1}"
        // More may still be coming until the server closes.
        #expect(try parse(text, atEnd: false) == nil)
        let response = try #require(try parse(text, atEnd: true))
        #expect(String(bytes: response.body, encoding: .utf8) == "{\"on\":1}")
        let empty = try #require(try parse("HTTP/1.1 200 OK\r\n\r\n", atEnd: true))
        #expect(empty.body.isEmpty)
    }

    @Test func joinsAChunkedBody() throws {
        let head = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
        #expect(try parse(head + "5\r\n{\"on\"\r\n", atEnd: false) == nil)
        #expect(try parse(head + "5\r\n{\"on\"\r\nA;note=1\r\n:1,\"b\":", atEnd: false) == nil)
        let whole = head + "5\r\n{\"on\"\r\nA;note=1\r\n:1,\"b\":20}\r\n0\r\n\r\n"
        let response = try #require(try parse(whole, atEnd: false))
        #expect(String(bytes: response.body, encoding: .utf8) == "{\"on\":1,\"b\":20}")
        #expect(throws: HTTPParseError.malformed) { try parse(head + "5\r\n{\"on\"\r\n", atEnd: true) }
        #expect(throws: HTTPParseError.malformed) { try parse(head + "zz\r\n{\"on\"\r\n", atEnd: false) }
    }

    @Test func answersWithNoBodyAreWholeAtTheirHeaders() throws {
        let response = try #require(try parse("HTTP/1.1 204 No Content\r\n\r\n", atEnd: false))
        #expect(response.status == 204 && response.body.isEmpty)
    }

    @Test func readsBytesFromTheMiddleOfALargerBuffer() throws {
        // Data sliced from a bigger buffer keeps the bigger buffer's indices.
        let padded = Data("xxxxHTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8)
        let response = try #require(try HTTPResponseParser.parse(padded.dropFirst(4), atEnd: false))
        #expect(String(bytes: response.body, encoding: .utf8) == "ok")
    }
}
