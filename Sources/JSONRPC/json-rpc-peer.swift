import Foundation
import Primitives

/// One end of a JSON-RPC 2.0 connection. Both sides may send requests: a
/// handler that is still answering a request can send its own request to the
/// other side and wait for the reply, because every incoming request runs in
/// its own task while the receive loop keeps reading.
public actor JSONRPCPeer {
    public typealias RequestHandler =
        @Sendable (JSONRPCRequest) async throws -> JSONValue
    public typealias NotificationHandler =
        @Sendable (JSONRPCNotification) async -> Void

    public let transport: any JSONRPCTransport

    private var nextID = 1
    private var pending: [JSONRPCID: CheckedContinuation<JSONValue, any Error>] = [:]
    private var closed = false

    public init(
        transport: any JSONRPCTransport
    ) {
        self.transport = transport
    }

    /// Reads messages until the other side closes the connection. Requests go
    /// to `requests`, whose result or thrown `JSONRPCError` becomes the
    /// response; any other thrown error becomes an internal error. Returns
    /// once the input ends and the handlers still running have answered.
    public func run(
        requests: @escaping RequestHandler,
        notifications: @escaping NotificationHandler = { _ in }
    ) async throws {
        defer {
            close(with: JSONRPCTransportError.closed)
        }

        try await withThrowingTaskGroup(of: Void.self) { group in
            for try await frame in transport.frames() {
                let message: JSONRPCMessage

                do {
                    message = try Self.decode(frame)
                } catch let error as JSONRPCError {
                    try await send(
                        .failure(id: nil, error: error)
                    )

                    continue
                }

                switch message {
                case .request(let request):
                    group.addTask {
                        await self.answer(
                            request,
                            with: requests
                        )
                    }

                case .notification(let notification):
                    group.addTask {
                        await notifications(notification)
                    }

                case .response(let id, let result):
                    resume(id, with: .success(result))

                case .failure(let id, let error):
                    if let id {
                        resume(id, with: .failure(error))
                    }
                }
            }

            close(with: JSONRPCTransportError.closed)
            try await group.waitForAll()
        }
    }

    /// Sends a request and waits for its response.
    public func request(
        _ method: String,
        params: JSONValue? = nil
    ) async throws -> JSONValue {
        guard !closed else {
            throw JSONRPCTransportError.closed
        }

        let id = JSONRPCID.int(nextID)
        nextID += 1

        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation

            Task {
                do {
                    try await self.send(
                        .request(
                            .init(id: id, method: method, params: params)
                        )
                    )
                } catch {
                    self.resume(id, with: .failure(error))
                }
            }
        }
    }

    public func notify(
        _ method: String,
        params: JSONValue? = nil
    ) async throws {
        try await send(
            .notification(
                .init(method: method, params: params)
            )
        )
    }

    public func send(
        _ message: JSONRPCMessage
    ) async throws {
        try await transport.send(
            try Self.encode(message)
        )
    }

    public static func encode(
        _ message: JSONRPCMessage
    ) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]

        return try encoder.encode(message.jsonvalue)
    }

    public static func decode(
        _ frame: Data
    ) throws(JSONRPCError) -> JSONRPCMessage {
        let value: JSONValue

        do {
            value = try JSONDecoder().decode(JSONValue.self, from: frame)
        } catch {
            throw .parseError()
        }

        return try JSONRPCMessage(jsonvalue: value)
    }
}

private extension JSONRPCPeer {
    func answer(
        _ request: JSONRPCRequest,
        with handler: RequestHandler
    ) async {
        let reply: JSONRPCMessage

        do {
            reply = .response(
                id: request.id,
                result: try await handler(request)
            )
        } catch let error as JSONRPCError {
            reply = .failure(id: request.id, error: error)
        } catch {
            reply = .failure(
                id: request.id,
                error: .internalError(error.localizedDescription)
            )
        }

        // The other side may be gone; there is no one left to tell.
        try? await send(reply)
    }

    func resume(
        _ id: JSONRPCID,
        with result: Result<JSONValue, any Error>
    ) {
        pending.removeValue(forKey: id)?.resume(with: result)
    }

    func close(
        with error: any Error
    ) {
        closed = true

        let waiting = pending
        pending = [:]

        for continuation in waiting.values {
            continuation.resume(throwing: error)
        }
    }
}
