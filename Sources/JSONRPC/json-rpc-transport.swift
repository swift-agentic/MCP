#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

/// Moves whole JSON-RPC messages (frames) between two peers.
public protocol JSONRPCTransport: Sendable {
    /// The frames received, one message each, in order. The stream finishes
    /// when the other side closes its end.
    func frames() -> AsyncThrowingStream<Data, any Error>

    func send(
        _ frame: Data
    ) async throws
}

public enum JSONRPCTransportError:
    Error,
    Sendable,
    LocalizedError
{
    case frameTooLarge(limit: Int)
    case read(errno: Int32)
    case write(errno: Int32)
    case closed

    public var errorDescription: String? {
        switch self {
        case .frameTooLarge(let limit):
            "A received message exceeds \(limit) bytes."

        case .read(let code):
            "Reading the input failed: \(String(cString: strerror(code)))."

        case .write(let code):
            "Writing the output failed: \(String(cString: strerror(code)))."

        case .closed:
            "The transport is closed."
        }
    }
}

/// Newline-delimited JSON over two file descriptors (by default standard input
/// and standard output), as MCP's stdio transport specifies. Messages never
/// contain a raw newline, because encoded JSON escapes it.
///
/// Nothing but frames may be written to the output descriptor: log to standard error.
public struct StandardIOTransport:
    JSONRPCTransport
{
    public let input: Int32
    public let maximumFrameSize: Int
    private let output: Output

    public init(
        input: Int32 = STDIN_FILENO,
        output: Int32 = STDOUT_FILENO,
        maximumFrameSize: Int = 64 * 1024 * 1024
    ) {
        self.input = input
        self.output = Output(descriptor: output)
        self.maximumFrameSize = maximumFrameSize
    }

    public func frames() -> AsyncThrowingStream<Data, any Error> {
        let (stream, continuation) = AsyncThrowingStream<Data, any Error>
            .makeStream()
        let input = input
        let limit = maximumFrameSize

        // A blocking read belongs on its own thread, not on the cooperative pool.
        let thread = Thread {
            Self.read(
                input,
                limit: limit,
                into: continuation
            )
        }
        thread.name = "JSONRPC.StandardIOTransport.read"
        thread.start()

        return stream
    }

    public func send(
        _ frame: Data
    ) async throws {
        var line = frame
        line.append(0x0A)

        try await output.write(line)
    }
}

private extension StandardIOTransport {
    actor Output {
        let descriptor: Int32

        init(
            descriptor: Int32
        ) {
            self.descriptor = descriptor
        }

        func write(
            _ data: Data
        ) throws {
            try data.withUnsafeBytes { buffer in
                guard var base = buffer.baseAddress else {
                    return
                }

                var remaining = buffer.count

                while remaining > 0 {
                    let written = Glue.write(descriptor, base, remaining)

                    if written < 0 {
                        if errno == EINTR {
                            continue
                        }

                        throw JSONRPCTransportError.write(errno: errno)
                    }

                    remaining -= written
                    base = base.advanced(by: written)
                }
            }
        }
    }

    static func read(
        _ descriptor: Int32,
        limit: Int,
        into continuation: AsyncThrowingStream<Data, any Error>.Continuation
    ) {
        var pending = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)

        while true {
            let count = chunk.withUnsafeMutableBytes {
                Glue.read(descriptor, $0.baseAddress, $0.count)
            }

            if count < 0 {
                if errno == EINTR {
                    continue
                }

                continuation.finish(
                    throwing: JSONRPCTransportError.read(errno: errno)
                )

                return
            }

            if count == 0 {
                yield(pending, into: continuation)
                continuation.finish()

                return
            }

            pending.append(contentsOf: chunk[0..<count])

            while let newline = pending.firstIndex(of: 0x0A) {
                yield(
                    pending[pending.startIndex..<newline],
                    into: continuation
                )
                pending = Data(pending[pending.index(after: newline)...])
            }

            if pending.count > limit {
                continuation.finish(
                    throwing: JSONRPCTransportError.frameTooLarge(limit: limit)
                )

                return
            }
        }
    }

    static func yield(
        _ line: Data,
        into continuation: AsyncThrowingStream<Data, any Error>.Continuation
    ) {
        var frame = Data(line)

        if frame.last == 0x0D {
            frame.removeLast()
        }

        guard frame.contains(where: { $0 != 0x20 && $0 != 0x09 }) else {
            return
        }

        continuation.yield(frame)
    }
}

/// The C calls, named apart from the actor's own `write`.
private enum Glue {
    static func read(
        _ descriptor: Int32,
        _ buffer: UnsafeMutableRawPointer?,
        _ count: Int
    ) -> Int {
        #if canImport(Darwin)
        Darwin.read(descriptor, buffer, count)
        #else
        Glibc.read(descriptor, buffer, count)
        #endif
    }

    static func write(
        _ descriptor: Int32,
        _ buffer: UnsafeRawPointer,
        _ count: Int
    ) -> Int {
        #if canImport(Darwin)
        Darwin.write(descriptor, buffer, count)
        #else
        Glibc.write(descriptor, buffer, count)
        #endif
    }
}

/// Two connected in-memory ends, for tests and for peers in one process.
public struct JSONRPCMemoryTransport:
    JSONRPCTransport
{
    private let incoming: AsyncThrowingStream<Data, any Error>
    private let outgoing: AsyncThrowingStream<Data, any Error>.Continuation

    public static func pair() -> (Self, Self) {
        let (a, toA) = AsyncThrowingStream<Data, any Error>.makeStream()
        let (b, toB) = AsyncThrowingStream<Data, any Error>.makeStream()

        return (
            .init(incoming: a, outgoing: toB),
            .init(incoming: b, outgoing: toA)
        )
    }

    public func frames() -> AsyncThrowingStream<Data, any Error> {
        incoming
    }

    public func send(
        _ frame: Data
    ) async throws {
        if case .terminated = outgoing.yield(frame) {
            throw JSONRPCTransportError.closed
        }
    }

    /// Closes this end's output; the other end's frames finish.
    public func close() {
        outgoing.finish()
    }
}
