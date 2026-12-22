#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

/// JSON-RPC over a Unix domain socket: one process listens on a path, others
/// connect to it. Every connection is its own transport, framed like
/// `StandardIOTransport` (newline-delimited JSON).
public enum JSONRPCUnixSocket {
    public enum Failure:
        Error,
        Sendable,
        LocalizedError
    {
        /// `sun_path` holds about 100 bytes; the path does not fit.
        case pathTooLong(String)
        /// Another process is listening on the path.
        case inUse(String)
        /// Nothing is listening on the path.
        case unavailable(String)
        case system(call: String, errno: Int32)

        public var errorDescription: String? {
            switch self {
            case .pathTooLong(let path):
                "The socket path is too long: \(path)"

            case .inUse(let path):
                "Another process is listening on \(path)."

            case .unavailable(let path):
                "Nothing is listening on \(path)."

            case .system(let call, let code):
                "\(call) failed: \(String(cString: strerror(code)))."
            }
        }
    }

    /// One accepted or opened connection. Closing it ends `frames()` on
    /// this side and on the other.
    public struct Connection:
        JSONRPCTransport
    {
        private let descriptor: Int32
        private let transport: StandardIOTransport

        init(
            descriptor: Int32
        ) {
            self.descriptor = descriptor
            self.transport = .init(
                input: descriptor,
                output: descriptor
            )
        }

        public func frames() -> AsyncThrowingStream<Data, any Error> {
            let inner = transport.frames()
            let descriptor = descriptor
            let (stream, continuation) = AsyncThrowingStream<Data, any Error>
                .makeStream()

            // The descriptor is released once its reader has ended, never
            // while a read may still be in flight.
            Task {
                do {
                    for try await frame in inner {
                        continuation.yield(frame)
                    }

                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }

                _ = Glue.close(descriptor)
            }

            return stream
        }

        public func send(
            _ frame: Data
        ) async throws {
            try await transport.send(frame)
        }

        /// Ends both directions; the reader sees the end of its input and
        /// `frames()` then releases the descriptor.
        public func close() {
            _ = shutdown(descriptor, Int32(SHUT_RDWR))
        }
    }

    /// Connects to the process listening on `path`.
    public static func connect(
        path: String
    ) throws -> Connection {
        let descriptor = try socketDescriptor()
        var address = try address(for: path)

        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Glue.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }

        guard result == 0 else {
            let code = errno
            _ = Glue.close(descriptor)

            if code == ENOENT || code == ECONNREFUSED {
                throw Failure.unavailable(path)
            }

            throw Failure.system(call: "connect", errno: code)
        }

        return .init(descriptor: descriptor)
    }

    /// Whether a process is listening on `path` right now.
    public static func isListening(
        path: String
    ) -> Bool {
        guard let connection = try? connect(path: path) else {
            return false
        }

        connection.close()

        return true
    }

    /// Listens on `path`, readable and writable by the owner only: whoever
    /// can connect can do everything the listening process offers.
    public final class Listener: Sendable {
        public let path: String
        private let descriptor: Int32

        /// A socket file nobody listens on (a process that ended without
        /// cleaning up) is replaced; a live one is `Failure.inUse`.
        public init(
            path: String
        ) throws {
            if JSONRPCUnixSocket.isListening(path: path) {
                throw Failure.inUse(path)
            }

            _ = unlink(path)

            let descriptor = try JSONRPCUnixSocket.socketDescriptor()
            var address = try JSONRPCUnixSocket.address(for: path)
            // The file is created by bind: narrow the mask for that call.
            let mask = umask(0o177)
            let bound = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Glue.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            let bindError = errno
            _ = umask(mask)

            guard bound == 0 else {
                _ = Glue.close(descriptor)

                throw Failure.system(call: "bind", errno: bindError)
            }

            guard listen(descriptor, 16) == 0 else {
                let code = errno
                _ = Glue.close(descriptor)
                _ = unlink(path)

                throw Failure.system(call: "listen", errno: code)
            }

            self.path = path
            self.descriptor = descriptor
        }

        /// Every connection accepted, until `close()`.
        public func connections() -> AsyncThrowingStream<Connection, any Error> {
            let (stream, continuation) = AsyncThrowingStream<Connection, any Error>
                .makeStream()
            let descriptor = descriptor

            // A blocking accept belongs on its own thread.
            let thread = Thread {
                while true {
                    let accepted = accept(descriptor, nil, nil)

                    if accepted < 0 {
                        if errno == EINTR {
                            continue
                        }

                        // Closed by `close()`, or a failure that ends listening.
                        continuation.finish()

                        return
                    }

                    JSONRPCUnixSocket.silenceBrokenPipe(accepted)
                    continuation.yield(.init(descriptor: accepted))
                }
            }
            thread.name = "JSONRPC.UnixSocket.accept"
            thread.start()

            return stream
        }

        /// Stops accepting and removes the socket file. Open connections stay.
        public func close() {
            _ = shutdown(descriptor, Int32(SHUT_RDWR))
            _ = Glue.close(descriptor)
            _ = unlink(path)
        }
    }
}

private extension JSONRPCUnixSocket {
    static func socketDescriptor() throws -> Int32 {
        #if canImport(Darwin)
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        #else
        let descriptor = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        #endif

        guard descriptor >= 0 else {
            throw Failure.system(call: "socket", errno: errno)
        }

        silenceBrokenPipe(descriptor)

        return descriptor
    }

    /// A write to a connection the other side closed must fail with EPIPE,
    /// not end this process with SIGPIPE.
    static func silenceBrokenPipe(
        _ descriptor: Int32
    ) {
        #if canImport(Darwin)
        var on: Int32 = 1
        _ = setsockopt(
            descriptor,
            SOL_SOCKET,
            SO_NOSIGPIPE,
            &on,
            socklen_t(MemoryLayout<Int32>.size)
        )
        #else
        _ = signal(SIGPIPE, SIG_IGN)
        #endif
    }

    static func address(
        for path: String
    ) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)

        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)

        guard bytes.count < capacity else {
            throw Failure.pathTooLong(path)
        }

        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }

        return address
    }
}

/// The C calls whose names the types above also use.
private enum Glue {
    static func connect(
        _ descriptor: Int32,
        _ address: UnsafePointer<sockaddr>,
        _ length: socklen_t
    ) -> Int32 {
        #if canImport(Darwin)
        Darwin.connect(descriptor, address, length)
        #else
        Glibc.connect(descriptor, address, length)
        #endif
    }

    static func bind(
        _ descriptor: Int32,
        _ address: UnsafePointer<sockaddr>,
        _ length: socklen_t
    ) -> Int32 {
        #if canImport(Darwin)
        Darwin.bind(descriptor, address, length)
        #else
        Glibc.bind(descriptor, address, length)
        #endif
    }

    static func close(
        _ descriptor: Int32
    ) -> Int32 {
        #if canImport(Darwin)
        Darwin.close(descriptor)
        #else
        Glibc.close(descriptor)
        #endif
    }
}
