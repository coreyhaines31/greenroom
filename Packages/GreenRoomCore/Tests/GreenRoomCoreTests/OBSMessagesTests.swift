import Foundation
@testable import GreenRoomCore
import Testing

struct OBSMessagesTests {
    @Test func readsHelloWithAndWithoutAChallenge() throws {
        // Both examples are from the obs-websocket protocol document.
        let locked = try OBSMessage.decode("""
            {"op": 0, "d": {"obsStudioVersion": "30.2.2", "obsWebSocketVersion": "5.5.2", "rpcVersion": 1,
              "authentication": {"challenge": "+IxH4CnCiqpX1rM9scsNynZzbOe4KhDeYcTNS3PDaeY=",
                                 "salt": "lM1GncleQOaCu9lT1yeUZhFYnqhsLLP1G5lAGo3ixaI="}}}
            """)
        guard case .hello(let hello) = locked else {
            Issue.record("Expected Hello, got \(locked)")
            return
        }
        #expect(hello.rpcVersion == 1)
        #expect(hello.authentication?.challenge == "+IxH4CnCiqpX1rM9scsNynZzbOe4KhDeYcTNS3PDaeY=")
        #expect(hello.authentication?.salt == "lM1GncleQOaCu9lT1yeUZhFYnqhsLLP1G5lAGo3ixaI=")

        let open = try OBSMessage.decode(
            #"{"op": 0, "d": {"obsStudioVersion": "30.2.2", "obsWebSocketVersion": "5.5.2", "rpcVersion": 1}}"#
        )
        #expect(open == .hello(OBSHello(rpcVersion: 1, authentication: nil)))
    }

    @Test func readsIdentifiedAndEvents() throws {
        #expect(try OBSMessage.decode(#"{"op": 2, "d": {"negotiatedRpcVersion": 1}}"#) == .identified(rpcVersion: 1))
        let event = try OBSMessage.decode("""
            {"op": 5, "d": {"eventType": "RecordStateChanged", "eventIntent": 64,
              "eventData": {"outputActive": true, "outputState": "OBS_WEBSOCKET_OUTPUT_STARTED", "outputPath": null}}}
            """)
        #expect(event == .event(type: "RecordStateChanged"))
    }

    @Test func readsAnAnswerAndItsFields() throws {
        struct Stopped: Decodable {
            let outputPath: String
        }
        let message = try OBSMessage.decode("""
            {"op": 7, "d": {"requestType": "StopRecord", "requestId": "abc",
              "requestStatus": {"result": true, "code": 100},
              "responseData": {"outputPath": "/Users/me/Movies/2026-12-10 09-30-00.mp4"}}}
            """)
        guard case .response(let response) = message else {
            Issue.record("Expected an answer, got \(message)")
            return
        }
        #expect(response.requestType == "StopRecord" && response.requestID == "abc")
        #expect(response.succeeded && response.code == 100 && response.comment == nil)
        #expect(try response.data(Stopped.self).outputPath == "/Users/me/Movies/2026-12-10 09-30-00.mp4")
    }

    @Test func readsAFailedAnswerAndSaysWhenFieldsAreMissing() throws {
        let message = try OBSMessage.decode("""
            {"op": 7, "d": {"requestType": "StopRecord", "requestId": "abc",
              "requestStatus": {"result": false, "code": 501, "comment": "Output is not running."}}}
            """)
        guard case .response(let response) = message else {
            Issue.record("Expected an answer, got \(message)")
            return
        }
        #expect(!response.succeeded && response.code == 501 && response.comment == "Output is not running.")
        #expect(throws: OBSError.self) { try response.data(OBSRecordStatus.self) }
    }

    @Test func toleratesOpcodesItHasNoUseForAndRejectsOtherText() throws {
        #expect(try OBSMessage.decode(#"{"op": 9, "d": {"requestId": "abc", "results": []}}"#) == .other(opcode: 9))
        #expect(throws: OBSError.self) { try OBSMessage.decode("not json") }
        #expect(throws: OBSError.self) { try OBSMessage.decode(#"{"op": 0, "d": {}}"#) }
        #expect(throws: OBSError.self) { try OBSMessage.decode(#"{"d": {"rpcVersion": 1}}"#) }
    }

    @Test func writesIdentifyWithTheAnswerOnlyWhenThereIsOne() throws {
        #expect(try OBSMessage.identify(authentication: nil)
            == #"{"d":{"eventSubscriptions":0,"rpcVersion":1},"op":1}"#)
        // The answer is base64, so it can hold slashes and plus signs. They go out as they are.
        #expect(try OBSMessage.identify(authentication: "a/b+c=")
            == #"{"d":{"authentication":"a/b+c=","eventSubscriptions":0,"rpcVersion":1},"op":1}"#)
    }

    @Test func writesARequestWithItsID() throws {
        #expect(try OBSMessage.request("StartRecord", id: "id-1")
            == #"{"d":{"requestId":"id-1","requestType":"StartRecord"},"op":6}"#)
    }

    @Test func saysWhatToDoInPlainWords() {
        #expect(OBSError.unreachable.message.contains("Tools › WebSocket Server Settings"))
        #expect(OBSError.requestFailed(request: "StartRecord", code: 500, comment: nil).message
            == "OBS is already recording. Stop that recording first.")
        #expect(OBSError.requestFailed(request: "StartRecord", code: 702, comment: "Disk is full").message
            == "OBS couldn't do StartRecord: Disk is full.")
        #expect(OBSError.requestFailed(request: "StartRecord", code: 702, comment: nil).message
            == "OBS couldn't do StartRecord: error 702.")
        #expect(OBSError.wrongPassword.localizedDescription == OBSError.wrongPassword.message)
    }
}
