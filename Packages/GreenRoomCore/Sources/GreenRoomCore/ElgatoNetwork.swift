import Foundation
import Network

/// Finds Elgato lights on the local network and carries requests to them. Nothing here runs
/// until it's called, and the callers only call it when the person asks for their lights.
public enum ElgatoNetwork {
    /// The Bonjour service Key Lights, Key Light Airs, and Ring Lights announce.
    public static let serviceType = "_elg._tcp"

    public enum DiscoveryError: Error, Sendable {
        /// macOS won't let this app look at the local network.
        case denied
    }

    /// A light that announced itself. Its announced name only sets the order lights are listed in.
    public struct Found: @unchecked Sendable {
        let name: String
        let endpoint: NWEndpoint
    }

    /// Looks for lights for up to three seconds, and stops sooner once the answers stop coming.
    public static func discover() async throws -> [Found] {
        try await LightBrowser().run()
    }

    /// Connects straight to the browsed service, so there's no separate step to find its address.
    public static func client(for found: Found) -> ElgatoHTTPClient {
        // The Host header is filled in from the address once connected; this is only what's
        // sent if macOS doesn't report one.
        ElgatoHTTPClient(host: "elgato-light.local:\(ElgatoAddress.defaultPort)") { request in
            try await HTTPExchange(endpoint: found.endpoint, request: request).run()
        }
    }

    /// For a light at an address typed by hand, when discovery is blocked.
    public static func client(at address: ElgatoAddress) -> ElgatoHTTPClient? {
        guard let number = UInt16(exactly: address.port), let port = NWEndpoint.Port(rawValue: number) else {
            return nil
        }
        let found = Found(name: address.host, endpoint: .hostPort(host: NWEndpoint.Host(address.host), port: port))
        return ElgatoHTTPClient(host: address.authority) { request in
            try await HTTPExchange(endpoint: found.endpoint, request: request).run()
        }
    }

    /// Every light that answers: the one at `address`, or else all that announce themselves.
    /// Throws `DiscoveryError.denied`, or an `ElgatoError` when the light at `address` doesn't answer.
    public static func lights(at address: ElgatoAddress?) async throws -> [ConnectedLight] {
        if let address {
            guard let client = client(at: address) else { return [] }
            return [try await ConnectedLight.connect(client)]
        }
        var lights: [ConnectedLight] = []
        // In the order of the names they announce, so two of the same model keep their numbers.
        for found in try await discover() {
            // A light that announces itself but doesn't answer is left out, not a failure for the rest.
            if let light = try? await ConnectedLight.connect(client(for: found)) { lights.append(light) }
        }
        return ConnectedLight.distinctlyNamed(lights)
    }
}

/// One Bonjour search. Everything runs on its own queue.
private final class LightBrowser: @unchecked Sendable {
    private let browser = NWBrowser(
        for: .bonjour(type: ElgatoNetwork.serviceType, domain: nil), using: NWParameters()
    )
    private let queue = DispatchQueue(label: "com.greenroomformac.lights.browse")
    private var found: [ElgatoNetwork.Found] = []
    private var finish: ((Result<[ElgatoNetwork.Found], ElgatoNetwork.DiscoveryError>) -> Void)?
    private var quiet: DispatchWorkItem?
    /// kDNSServiceErr_PolicyDenied: local network access is off for this app in System Settings.
    /// kDNSServiceErr_NoAuth: the app isn't set up to browse for this service. Either way,
    /// lights can't be found. While macOS is still asking, neither arrives: the search is just empty.
    private static let refusals: Set<Int32> = [-65_570, -65_555]

    func run() async throws -> [ElgatoNetwork.Found] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                finish = { continuation.resume(with: $0) }
                start()
            }
        }
    }

    private func start() {
        browser.stateUpdateHandler = { [self] state in
            switch state {
            case .failed(let error), .waiting(let error):
                if case .dns(let code) = error, Self.refusals.contains(code) { end(.failure(.denied)) }
            default: break
            }
        }
        browser.browseResultsChangedHandler = { [self] results, _ in
            var lights: [ElgatoNetwork.Found] = []
            for result in results {
                if case .service(let name, _, _, _) = result.endpoint {
                    lights.append(ElgatoNetwork.Found(name: name, endpoint: result.endpoint))
                }
            }
            found = lights.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            // Lights answer within a moment of each other, so a short silence means that's all of them.
            let item = DispatchWorkItem { [self] in end(.success(found)) }
            quiet?.cancel()
            quiet = item
            queue.asyncAfter(deadline: .now() + 0.6, execute: item)
        }
        browser.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 3) { [self] in end(.success(found)) }
    }

    private func end(_ result: Result<[ElgatoNetwork.Found], ElgatoNetwork.DiscoveryError>) {
        guard let finish else { return }
        self.finish = nil
        quiet?.cancel()
        browser.stateUpdateHandler = nil
        browser.browseResultsChangedHandler = nil
        browser.cancel()
        finish(result)
    }
}

/// One HTTP request and its response over a plain TCP connection, then the connection closes.
/// Everything runs on its own queue.
private final class HTTPExchange: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "com.greenroomformac.lights.http")
    private var request: HTTPRequest
    private var received = Data()
    private var waitingReason: String?
    private var finish: ((Result<HTTPResponse, ElgatoError>) -> Void)?
    /// A light on the same network answers in well under a second.
    private static let timeout: TimeInterval = 4

    init(endpoint: NWEndpoint, request: HTTPRequest) {
        connection = NWConnection(to: endpoint, using: .tcp)
        self.request = request
    }

    func run() async throws -> HTTPResponse {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                finish = { continuation.resume(with: $0) }
                connection.stateUpdateHandler = { [self] state in
                    switch state {
                    case .ready: send()
                    // Waiting means it can't connect yet and will try again, as while macOS is
                    // still asking about local network access. The reason is kept for the timeout.
                    case .waiting(let error): waitingReason = Self.reason(error)
                    case .failed(let error): end(.failure(.unreachable(Self.reason(error))))
                    default: break
                    }
                }
                connection.start(queue: queue)
                queue.asyncAfter(deadline: .now() + Self.timeout) { [self] in
                    end(.failure(waitingReason.map(ElgatoError.unreachable) ?? .timedOut))
                }
            }
        }
    }

    private func send() {
        if case .hostPort(let host, let port)? = connection.currentPath?.remoteEndpoint {
            request.host = ElgatoAddress(host: "\(host)", port: Int(port.rawValue)).authority
        }
        connection.send(content: request.encoded(), completion: .contentProcessed { [self] error in
            if let error {
                end(.failure(.unreachable(Self.reason(error))))
            } else {
                receive()
            }
        })
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] data, _, isComplete, error in
            if let data { received.append(data) }
            let atEnd = isComplete || error != nil
            do {
                if let response = try HTTPResponseParser.parse(received, atEnd: atEnd) {
                    end(.success(response))
                } else if atEnd {
                    end(.failure(.unreadable))
                } else {
                    receive()
                }
            } catch {
                end(.failure(.unreadable))
            }
        }
    }

    private func end(_ result: Result<HTTPResponse, ElgatoError>) {
        guard let finish else { return }
        self.finish = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        finish(result)
    }

    /// A few plain words, like "Connection refused" or "No route to host".
    private static func reason(_ error: NWError) -> String {
        switch error {
        case .posix(let code): String(cString: strerror(code.rawValue)) + "."
        case .dns: "Its name wasn't found on this network."
        default: "The connection failed."
        }
    }
}
