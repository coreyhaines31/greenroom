import Foundation
import Network
import os

/// The WebSocket to OBS on this Mac. Network.framework rather than URLSession, because App
/// Transport Security stops URLSession from opening plain `ws://`, which is all OBS offers.
public final class OBSWebSocket: OBSTransport, @unchecked Sendable {
    public static let defaultPort = 4455
    /// OBS on the same Mac answers in milliseconds, so a long wait means it never will.
    static let connectSeconds = 3.0
    static let answerSeconds = 10.0

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "com.greenroomformac.obs")

    public init(port: Int = OBSWebSocket.defaultPort) throws {
        guard let url = URL(string: "ws://localhost:\(port)") else { throw OBSError.unreachable }
        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        // JSON in text frames. It is OBS's default, asked for by name so it can't change under us.
        options.setSubprotocols(["obswebsocket.json"])
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        connection = NWConnection(to: .url(url), using: parameters)
    }

    /// Opens the connection. With nothing listening, Network.framework waits for the network to
    /// change rather than failing, so waiting counts as unreachable here.
    public func connect() async throws {
        let connection = connection
        let queue = queue
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let first = FirstResult(continuation)
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready: first.resume(.success(()))
                    case .waiting, .failed, .cancelled: first.resume(.failure(OBSError.unreachable))
                    default: break
                    }
                }
                connection.start(queue: queue)
                queue.asyncAfter(deadline: .now() + Self.connectSeconds) {
                    first.resume(.failure(OBSError.unreachable))
                }
            }
        } catch {
            connection.cancel()
            throw error
        }
    }

    public func send(_ text: String) async throws {
        let connection = connection
        let context = NWConnection.ContentContext(
            identifier: "text", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)]
        )
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(
                content: Data(text.utf8), contentContext: context, isComplete: true,
                completion: .contentProcessed { error in
                    if error == nil {
                        continuation.resume()
                    } else {
                        continuation.resume(throwing: OBSError.closed(code: 0))
                    }
                }
            )
        }
    }

    /// The next text message, or the close code OBS hung up with. Gives up after ten seconds, and
    /// the connection with it: a late answer would otherwise be taken for the next request's.
    public func receive() async throws -> OBSFrame {
        let connection = connection
        let queue = queue
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<OBSFrame, any Error>) in
            let first = FirstResult<OBSFrame>(continuation)
            connection.receiveMessage { content, context, _, error in
                first.resume(.success(OBSWebSocket.frame(content, context: context, failed: error != nil)))
            }
            queue.asyncAfter(deadline: .now() + Self.answerSeconds) {
                if first.resume(.failure(OBSError.timedOut)) { connection.cancel() }
            }
        }
    }

    /// Says goodbye with a close frame before hanging up, so OBS doesn't log a dropped client.
    public func close() async {
        let connection = connection
        let metadata = NWProtocolWebSocket.Metadata(opcode: .close)
        metadata.closeCode = .protocolCode(.normalClosure)
        let context = NWConnection.ContentContext(identifier: "close", metadata: [metadata])
        _ = try? await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let first = FirstResult(continuation)
            connection.send(
                content: nil, contentContext: context, isComplete: true,
                completion: .contentProcessed { _ in first.resume(.success(())) }
            )
            // A connection that already failed may never report the send.
            queue.asyncAfter(deadline: .now() + 1) { first.resume(.success(())) }
        }
        connection.cancel()
    }

    static func frame(_ content: Data?, context: NWConnection.ContentContext?, failed: Bool) -> OBSFrame {
        let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
            as? NWProtocolWebSocket.Metadata
        // The close code is read first: it says why, even when the connection then reports an error.
        if let metadata, metadata.opcode == .close { return .closed(code: code(metadata.closeCode)) }
        guard let metadata, !failed else { return .closed(code: 0) }
        switch metadata.opcode {
        case .text:
            guard let content, let text = String(bytes: content, encoding: .utf8) else { return .closed(code: 0) }
            return .text(text)
        default:
            // OBS only sends text in the JSON subprotocol. Anything else means it isn't OBS.
            return .closed(code: 0)
        }
    }

    static func code(_ code: NWProtocolWebSocket.CloseCode) -> Int {
        switch code {
        case .protocolCode(let defined): Int(defined.rawValue)
        case .applicationCode(let value), .privateCode(let value): Int(value)
        @unknown default: 0
        }
    }
}

/// A continuation that takes the first result offered and ignores the rest: the answer or the
/// timeout, whichever comes first. Resuming a continuation twice is a crash.
final class FirstResult<Value: Sendable>: Sendable {
    private let waiting: OSAllocatedUnfairLock<CheckedContinuation<Value, any Error>?>

    init(_ continuation: CheckedContinuation<Value, any Error>) {
        waiting = OSAllocatedUnfairLock(initialState: continuation)
    }

    /// True when this result was the first.
    @discardableResult
    func resume(_ result: Result<Value, any Error>) -> Bool {
        let continuation: CheckedContinuation<Value, any Error>? = waiting.withLock { waiting in
            defer { waiting = nil }
            return waiting
        }
        continuation?.resume(with: result)
        return continuation != nil
    }
}

extension OBSSession {
    /// Connects to OBS on this Mac and says hello. The password is only looked up if OBS asks for one.
    public static func connect(
        port: Int = OBSWebSocket.defaultPort, password: @Sendable () -> String? = { OBSPassword.current() }
    ) async throws -> OBSSession {
        let socket = try OBSWebSocket(port: port)
        try await socket.connect()
        let session = OBSSession(
            transport: socket, authenticate: { OBSAuth.response(password: $0, salt: $1, challenge: $2) }
        )
        do {
            try await session.identify(password: password)
        } catch {
            await session.close()
            throw error
        }
        return session
    }

    /// Connects, starts OBS recording, and hangs up. A take can run for an hour, and nothing
    /// needs the connection in between.
    public static func startRecording() async throws {
        let session = try await connect()
        do {
            try await session.startRecord()
        } catch {
            await session.close()
            throw error
        }
        await session.close()
    }

    /// Connects, stops OBS recording, and returns the finished file's path.
    public static func stopRecording() async throws -> String {
        let session = try await connect()
        do {
            let path = try await session.stopRecord()
            await session.close()
            return path
        } catch {
            await session.close()
            throw error
        }
    }
}
