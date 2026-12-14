import Foundation

/// What can go wrong talking to OBS. `message` is the line the person reads.
public enum OBSError: Error, Equatable, Sendable {
    /// Nothing answered: OBS isn't running, or its WebSocket server is off.
    case unreachable
    /// OBS asks for a password and none is saved.
    case passwordNeeded
    case wrongPassword
    /// OBS closed the connection. `code` is an obs-websocket close code, or 0 when it gave none.
    case closed(code: Int)
    /// OBS sent something the protocol doesn't allow at that point.
    case unexpected(String)
    /// OBS answered a request with a failure. `code` is an obs-websocket `RequestStatus`.
    case requestFailed(request: String, code: Int, comment: String?)
    /// OBS accepted StartRecord, but its recording never became active.
    case didNotStart
    case timedOut

    /// obs-websocket's `WebSocketCloseCode::AuthenticationFailed`.
    static let authenticationFailed = 4009
    /// `RequestStatus::NotReady`, `OutputRunning`, and `OutputNotRunning`.
    static let notReady = 207
    static let outputRunning = 500
    static let outputNotRunning = 501

    public var message: String {
        switch self {
        case .unreachable:
            "Can't reach OBS. It needs to be running with its WebSocket server enabled "
                + "(Tools › WebSocket Server Settings)."
        case .passwordNeeded:
            "OBS asks for a WebSocket password. Save it in Green Room's Settings, or set OBS_WEBSOCKET_PASSWORD."
        case .wrongPassword:
            "OBS didn't accept the WebSocket password. Copy it from Tools › WebSocket Server Settings › "
                + "Show Connect Info."
        case .closed(let code):
            code == 0 ? "OBS closed the connection." : "OBS closed the connection (code \(code))."
        case .unexpected(let detail):
            "OBS sent something Green Room didn't expect: \(detail)"
        case .requestFailed(let request, let code, let comment):
            Self.failure(request, code: code, comment: comment)
        case .didNotStart:
            "OBS didn't start recording. Check Settings › Output › Recording in OBS."
        case .timedOut:
            "OBS didn't answer in time."
        }
    }

    private static func failure(_ request: String, code: Int, comment: String?) -> String {
        switch code {
        case outputRunning: "OBS is already recording. Stop that recording first."
        case outputNotRunning: "OBS wasn't recording."
        case notReady: "OBS isn't ready yet. Try again in a moment."
        default: "OBS couldn't do \(request): \(comment ?? "error \(code)")."
        }
    }
}

/// So `localizedDescription` is the same line, wherever the error is caught.
extension OBSError: LocalizedError {
    public var errorDescription: String? { message }
}

/// The first message OBS sends. `authentication` is there only when OBS wants a password.
public struct OBSHello: Decodable, Equatable, Sendable {
    public struct Challenge: Decodable, Equatable, Sendable {
        public let challenge: String
        public let salt: String
    }

    public let rpcVersion: Int
    public let authentication: Challenge?
}

/// OBS's answer to one request.
public struct OBSResponse: Equatable, Sendable {
    public let requestType: String
    public let requestID: String
    public let succeeded: Bool
    /// An obs-websocket `RequestStatus`: 100 is success.
    public let code: Int
    public let comment: String?
    /// The whole message, kept so each request can read its own `responseData`.
    let text: String

    /// The fields this request answers with, such as `outputPath` for StopRecord.
    public func data<Fields: Decodable>(_ type: Fields.Type) throws -> Fields {
        do {
            let message = try JSONDecoder().decode(OBSEnvelope<OBSResponseFields<Fields>>.self, from: Data(text.utf8))
            return message.body.responseData
        } catch {
            throw OBSError.unexpected("\(requestType) answered without the fields it should have.")
        }
    }
}

/// One obs-websocket v5 message, as JSON text. Every message is `{"op": number, "d": object}`.
/// https://github.com/obsproject/obs-websocket/blob/master/docs/generated/protocol.md
public enum OBSMessage: Equatable, Sendable {
    case hello(OBSHello)
    case identified(rpcVersion: Int)
    /// Something changed in OBS. Green Room asks for no events, but tolerates them.
    case event(type: String)
    case response(OBSResponse)
    /// An opcode this client has no use for, such as a batch response.
    case other(opcode: Int)

    /// The only protocol version there is so far.
    static let rpcVersion = 1

    public static func decode(_ text: String) throws -> OBSMessage {
        let data = Data(text.utf8)
        let decoder = JSONDecoder()
        do {
            switch try decoder.decode(OBSOpcode.self, from: data).opcode {
            case 0:
                return .hello(try decoder.decode(OBSEnvelope<OBSHello>.self, from: data).body)
            case 2:
                let body = try decoder.decode(OBSEnvelope<OBSIdentified>.self, from: data).body
                return .identified(rpcVersion: body.negotiatedRpcVersion)
            case 5:
                return .event(type: try decoder.decode(OBSEnvelope<OBSEvent>.self, from: data).body.eventType)
            case 7:
                let body = try decoder.decode(OBSEnvelope<OBSResponseHead>.self, from: data).body
                return .response(OBSResponse(
                    requestType: body.requestType, requestID: body.requestId, succeeded: body.requestStatus.result,
                    code: body.requestStatus.code, comment: body.requestStatus.comment, text: text
                ))
            case let opcode:
                return .other(opcode: opcode)
            }
        } catch {
            throw OBSError.unexpected("a message that isn't obs-websocket 5.")
        }
    }

    /// The answer to Hello. `authentication` is the string from `OBSAuth`, left out when OBS
    /// asked for none. Subscribes to no events: recording only needs requests and their answers.
    public static func identify(authentication: String?) throws -> String {
        try encode(1, OBSIdentify(rpcVersion: rpcVersion, authentication: authentication, eventSubscriptions: 0))
    }

    /// A request with no fields of its own, which is all recording needs. OBS repeats `id` in
    /// its answer, so the two can be matched.
    public static func request(_ type: String, id: String) throws -> String {
        try encode(6, OBSRequest(requestType: type, requestId: id))
    }

    private static func encode<Body: Encodable>(_ opcode: Int, _ body: Body) throws -> String {
        let encoder = JSONEncoder()
        // Sorted so the same message is always the same text; the challenge answer is base64, full of slashes.
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(OBSOutgoing(opcode: opcode, body: body))
        guard let text = String(bytes: data, encoding: .utf8) else {
            throw OBSError.unexpected("text that isn't UTF-8.")
        }
        return text
    }
}

// The shapes of the JSON, named as obs-websocket names them.

private struct OBSOpcode: Decodable {
    let opcode: Int

    enum CodingKeys: String, CodingKey {
        case opcode = "op"
    }
}

private struct OBSEnvelope<Body: Decodable>: Decodable {
    let body: Body

    enum CodingKeys: String, CodingKey {
        case body = "d"
    }
}

private struct OBSOutgoing<Body: Encodable>: Encodable {
    let opcode: Int
    let body: Body

    enum CodingKeys: String, CodingKey {
        case opcode = "op"
        case body = "d"
    }
}

private struct OBSIdentify: Encodable {
    let rpcVersion: Int
    let authentication: String?
    let eventSubscriptions: Int
}

private struct OBSRequest: Encodable {
    let requestType: String
    let requestId: String
}

private struct OBSIdentified: Decodable {
    let negotiatedRpcVersion: Int
}

private struct OBSEvent: Decodable {
    let eventType: String
}

private struct OBSResponseStatus: Decodable {
    let result: Bool
    let code: Int
    let comment: String?
}

private struct OBSResponseHead: Decodable {
    let requestType: String
    let requestId: String
    let requestStatus: OBSResponseStatus
}

private struct OBSResponseFields<Fields: Decodable>: Decodable {
    let responseData: Fields
}
