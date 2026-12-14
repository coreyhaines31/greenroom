import Foundation
@testable import GreenRoomCore
import Testing

/// A scripted OBS: hands out the frames it was given, in order, and keeps what the client sent.
actor FakeOBS: OBSTransport {
    private var incoming: [OBSFrame]
    private(set) var sent: [String] = []
    private(set) var isClosed = false

    init(_ incoming: [OBSFrame]) {
        self.incoming = incoming
    }

    func send(_ text: String) {
        sent.append(text)
    }

    func receive() throws -> OBSFrame {
        // A real OBS would just stay quiet; the transport turns that into a timeout.
        guard !incoming.isEmpty else { throw OBSError.timedOut }
        return incoming.removeFirst()
    }

    func close() {
        isClosed = true
    }
}

struct OBSSessionTests {
    static let hello = OBSFrame.text(#"{"op": 0, "d": {"obsWebSocketVersion": "5.5.2", "rpcVersion": 1}}"#)
    static let lockedHello = OBSFrame.text("""
        {"op": 0, "d": {"obsWebSocketVersion": "5.5.2", "rpcVersion": 1,
          "authentication": {"challenge": "the-challenge", "salt": "the-salt"}}}
        """)
    static let identified = OBSFrame.text(#"{"op": 2, "d": {"negotiatedRpcVersion": 1}}"#)
    static let event = OBSFrame.text("""
        {"op": 5, "d": {"eventType": "RecordStateChanged", "eventIntent": 64, "eventData": {"outputActive": true}}}
        """)

    static func answer(_ type: String, id: String, code: Int = 100, data: String? = nil) -> OBSFrame {
        let fields = data.map { #", "responseData": \#($0)"# } ?? ""
        return .text("""
            {"op": 7, "d": {"requestType": "\(type)", "requestId": "\(id)",
              "requestStatus": {"result": \(code == 100), "code": \(code)}\(fields)}}
            """)
    }

    static func status(id: String, active: Bool) -> OBSFrame {
        answer("GetRecordStatus", id: id, data: #"{"outputActive": \#(active), "outputPaused": false}"#)
    }

    /// Request IDs 1, 2, 3…, and an "authentication" that shows what went into it.
    static func session(_ obs: FakeOBS) -> OBSSession {
        let count = Counter()
        return OBSSession(
            transport: obs, authenticate: { "\($0)|\($1)|\($2)" }, makeID: { count.next() }
        )
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0

        func next() -> String {
            lock.withLock {
                value += 1
                return "\(value)"
            }
        }
    }

    @Test func identifiesWithNoPasswordWhenOBSAsksForNone() async throws {
        let obs = FakeOBS([Self.hello, Self.identified])
        // A password saved earlier is not sent once authentication is turned off in OBS. It isn't
        // even looked up, so the Keychain never asks about a password nobody needs.
        let lookups = Counter()
        try await Self.session(obs).identify { lookups.next() }
        #expect(await obs.sent == [#"{"d":{"eventSubscriptions":0,"rpcVersion":1},"op":1}"#])
        #expect(lookups.next() == "1")
    }

    @Test func answersTheChallengeWithThePassword() async throws {
        let obs = FakeOBS([Self.lockedHello, Self.identified])
        try await Self.session(obs).identify { "secret" }
        #expect(await obs.sent == [
            #"{"d":{"authentication":"secret|the-salt|the-challenge","eventSubscriptions":0,"rpcVersion":1},"op":1}"#
        ])
    }

    @Test func asksForAPasswordWhenOBSWantsOneAndNoneIsSaved() async {
        for password in [nil, ""] {
            let obs = FakeOBS([Self.lockedHello, Self.identified])
            await #expect(throws: OBSError.passwordNeeded) { try await Self.session(obs).identify { password } }
            // Identify without the answer would only get the connection closed.
            #expect(await obs.sent.isEmpty)
        }
    }

    @Test func reportsAWrongPassword() async {
        let obs = FakeOBS([Self.lockedHello, .closed(code: 4009)])
        await #expect(throws: OBSError.wrongPassword) { try await Self.session(obs).identify { "wrong" } }
    }

    @Test func reportsOtherCloseCodesAsTheyAre() async {
        let unsupported = FakeOBS([Self.hello, .closed(code: 4010)])
        await #expect(throws: OBSError.closed(code: 4010)) {
            try await Self.session(unsupported).identify { nil }
        }
        let gone = FakeOBS([.closed(code: 0)])
        await #expect(throws: OBSError.closed(code: 0)) { try await Self.session(gone).identify { nil } }
    }

    @Test func refusesAServerThatDoesNotStartWithHello() async {
        let obs = FakeOBS([Self.identified])
        await #expect(throws: OBSError.self) { try await Self.session(obs).identify { nil } }
        #expect(await obs.sent.isEmpty)
        let silent = FakeOBS([Self.hello, Self.event])
        await #expect(throws: OBSError.self) { try await Self.session(silent).identify { nil } }
    }

    @Test func matchesTheAnswerByIDAndSkipsEventsAndOtherAnswers() async throws {
        let obs = FakeOBS([
            Self.event, Self.answer("GetVersion", id: "someone-else"), Self.event,
            Self.answer("StartRecord", id: "1")
        ])
        let response = try await Self.session(obs).request("StartRecord")
        #expect(response.requestID == "1" && response.requestType == "StartRecord")
        #expect(await obs.sent == [#"{"d":{"requestId":"1","requestType":"StartRecord"},"op":6}"#])
    }

    @Test func reportsARequestOBSRefuses() async {
        let obs = FakeOBS([Self.answer("StartRecord", id: "1", code: 500)])
        await #expect(throws: OBSError.requestFailed(request: "StartRecord", code: 500, comment: nil)) {
            try await Self.session(obs).request("StartRecord")
        }
    }

    @Test func reportsOBSHangingUpBeforeItAnswers() async {
        let obs = FakeOBS([Self.event, .closed(code: 4011)])
        await #expect(throws: OBSError.closed(code: 4011)) { try await Self.session(obs).request("StartRecord") }
    }

    @Test func startRecordWaitsUntilOBSIsRecording() async throws {
        let obs = FakeOBS([
            Self.answer("StartRecord", id: "1"), Self.status(id: "2", active: false), Self.event,
            Self.status(id: "3", active: true)
        ])
        try await Self.session(obs).startRecord(checkEvery: .zero)
        #expect(await obs.sent.count == 3)
    }

    @Test func startRecordSaysWhenOBSNeverStarts() async {
        // OBS answers StartRecord with success even when its output then fails to start.
        let obs = FakeOBS([
            Self.answer("StartRecord", id: "1"), Self.status(id: "2", active: false),
            Self.status(id: "3", active: false)
        ])
        await #expect(throws: OBSError.didNotStart) {
            try await Self.session(obs).startRecord(checkEvery: .zero, checks: 2)
        }
    }

    @Test func stopRecordReturnsThePathOnceOBSHasFinishedTheFile() async throws {
        let obs = FakeOBS([
            Self.answer("StopRecord", id: "1", data: #"{"outputPath": "/Users/me/Movies/take.mp4"}"#),
            Self.status(id: "2", active: true), Self.status(id: "3", active: false)
        ])
        let session = Self.session(obs)
        #expect(try await session.stopRecord(checkEvery: .zero) == "/Users/me/Movies/take.mp4")
        #expect(await obs.sent.count == 3)
        await session.close()
        #expect(await obs.isClosed)
    }

    @Test func stopRecordSaysWhenOBSWasNotRecording() async {
        let obs = FakeOBS([Self.answer("StopRecord", id: "1", code: 501)])
        await #expect(throws: OBSError.requestFailed(request: "StopRecord", code: 501, comment: nil)) {
            try await Self.session(obs).stopRecord(checkEvery: .zero)
        }
    }
}
