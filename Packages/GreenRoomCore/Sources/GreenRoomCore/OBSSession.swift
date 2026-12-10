import Foundation

/// What arrives from OBS: a message, or the news that OBS hung up.
public enum OBSFrame: Equatable, Sendable {
    case text(String)
    /// `code` is the WebSocket close code, or 0 when OBS gave none.
    case closed(code: Int)
}

/// The WebSocket under a session. The app's is `OBSWebSocket`; tests script a fake OBS.
public protocol OBSTransport: Sendable {
    func send(_ text: String) async throws
    func receive() async throws -> OBSFrame
    func close() async
}

/// Whether OBS is recording, from GetRecordStatus.
public struct OBSRecordStatus: Decodable, Equatable, Sendable {
    public let outputActive: Bool
    public let outputPaused: Bool?
    /// Milliseconds recorded so far.
    public let outputDuration: Double?
}

/// One conversation with OBS over obs-websocket v5: say hello, then ask for things one at a
/// time. Only one request is ever waiting for its answer.
public struct OBSSession: Sendable {
    /// Turns the password and the two strings from Hello into the string OBS checks.
    /// `OBSAuth.response` in the app. A parameter because CryptoKit only exists on Apple platforms.
    public typealias Authenticate = @Sendable (_ password: String, _ salt: String, _ challenge: String) -> String

    let transport: any OBSTransport
    let authenticate: Authenticate
    let makeID: @Sendable () -> String

    public init(
        transport: any OBSTransport, authenticate: @escaping Authenticate,
        makeID: @escaping @Sendable () -> String = { UUID().uuidString }
    ) {
        self.transport = transport
        self.authenticate = authenticate
        self.makeID = makeID
    }

    /// Waits for Hello and answers with Identify. Nothing else may be sent until OBS says
    /// Identified. `password` is only called when OBS asks for one, so a saved password does no
    /// harm, and the Keychain isn't touched, once authentication is turned off in OBS.
    public func identify(password: @Sendable () -> String?) async throws {
        guard case .hello(let hello) = try await next() else {
            throw OBSError.unexpected("something other than Hello first.")
        }
        var authentication: String?
        if let challenge = hello.authentication {
            guard let password = password(), !password.isEmpty else { throw OBSError.passwordNeeded }
            authentication = authenticate(password, challenge.salt, challenge.challenge)
        }
        try await transport.send(OBSMessage.identify(authentication: authentication))
        guard case .identified = try await next() else {
            throw OBSError.unexpected("something other than Identified after Identify.")
        }
    }

    /// Sends a request and waits for the answer with the same ID. Events and answers to
    /// anything else are skipped: OBS may send them at any time.
    public func request(_ type: String) async throws -> OBSResponse {
        let id = makeID()
        try await transport.send(OBSMessage.request(type, id: id))
        while true {
            guard case .response(let response) = try await next(), response.requestID == id else { continue }
            guard response.succeeded else {
                throw OBSError.requestFailed(request: type, code: response.code, comment: response.comment)
            }
            return response
        }
    }

    public func recordStatus() async throws -> OBSRecordStatus {
        try await request("GetRecordStatus").data(OBSRecordStatus.self)
    }

    /// Starts OBS recording and returns once it really is. StartRecord answers before OBS has
    /// started, and still succeeds when the recording then fails to start, so this checks.
    public func startRecord(checkEvery interval: Duration = .milliseconds(200), checks: Int = 25) async throws {
        _ = try await request("StartRecord")
        for _ in 0..<checks {
            if try await recordStatus().outputActive { return }
            try await Task.sleep(for: interval)
        }
        throw OBSError.didNotStart
    }

    /// Stops OBS recording and returns the file's path. StopRecord answers before OBS has
    /// finished writing the file, so this waits until the recording is no longer active.
    /// After the last check the path is returned anyway; reading the file then says if it isn't ready.
    public func stopRecord(
        checkEvery interval: Duration = .milliseconds(250), checks: Int = 60
    ) async throws -> String {
        struct Stopped: Decodable {
            let outputPath: String
        }
        let path = try await request("StopRecord").data(Stopped.self).outputPath
        for _ in 0..<checks {
            guard try await recordStatus().outputActive else { break }
            try await Task.sleep(for: interval)
        }
        return path
    }

    public func close() async {
        await transport.close()
    }

    private func next() async throws -> OBSMessage {
        switch try await transport.receive() {
        case .text(let text):
            return try OBSMessage.decode(text)
        case .closed(OBSError.authenticationFailed):
            throw OBSError.wrongPassword
        case .closed(let code):
            throw OBSError.closed(code: code)
        }
    }
}
