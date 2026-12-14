import Foundation
import JSONRPC
import Primitives

/// The tools an MCP server offers. The provider decides what a call may do;
/// the server only carries it.
public protocol MCPToolProvider: Sendable {
    func tools(
        in session: MCPServerSession
    ) async throws -> [MCPTool]

    /// Throw `JSONRPCError.invalidParams` for a tool that does not exist or
    /// arguments that do not fit; report failures of the tool itself as a
    /// result with `isError`.
    func call(
        _ name: String,
        arguments: [String: JSONValue],
        in session: MCPServerSession
    ) async throws -> MCPCallToolResult
}

/// One client connection: what it declared, and requests back to it.
public actor MCPServerSession {
    public let peer: JSONRPCPeer

    public private(set) var client: MCPImplementation?
    public private(set) var capabilities = MCPClientCapabilities()
    public private(set) var protocolVersion: String?

    init(
        peer: JSONRPCPeer
    ) {
        self.peer = peer
    }

    public var supportsFormElicitation: Bool {
        capabilities.supportsFormElicitation
    }

    /// Asks the user through the client. Throws `MCPError.elicitationUnsupported`
    /// when the client did not declare form elicitation, so callers fail closed.
    public func elicit(
        _ elicitation: MCPElicitation
    ) async throws -> MCPElicitationResult {
        guard supportsFormElicitation else {
            throw MCPError.elicitationUnsupported
        }

        return try MCPElicitationResult(
            jsonvalue: try await peer.request(
                "elicitation/create",
                params: elicitation.params
            )
        )
    }

    func initialize(
        _ params: [String: JSONValue]
    ) -> String {
        if case .object(let capabilities)? = params["capabilities"] {
            self.capabilities = .init(raw: capabilities)
        }

        if case .object(let info)? = params["clientInfo"],
           case .string(let name)? = info["name"]
        {
            var version = ""

            if case .string(let value)? = info["version"] {
                version = value
            }

            client = .init(name: name, version: version)
        }

        var requested: String?

        if case .string(let value)? = params["protocolVersion"] {
            requested = value
        }

        let version = MCP.negotiate(requested)
        protocolVersion = version

        return version
    }
}

/// An MCP server over JSON-RPC: lifecycle, ping and tools. One `run` serves
/// one client until it disconnects.
public struct MCPServer:
    Sendable
{
    public let info: MCPImplementation
    public let instructions: String?
    public let tools: any MCPToolProvider

    public init(
        info: MCPImplementation,
        instructions: String? = nil,
        tools: any MCPToolProvider
    ) {
        self.info = info
        self.instructions = instructions
        self.tools = tools
    }

    public func run(
        transport: any JSONRPCTransport
    ) async throws {
        let peer = JSONRPCPeer(transport: transport)
        let session = MCPServerSession(peer: peer)

        try await peer.run(
            requests: { request in
                try await handle(request, in: session)
            }
        )
    }

    func handle(
        _ request: JSONRPCRequest,
        in session: MCPServerSession
    ) async throws -> JSONValue {
        let params = Self.object(request.params)

        switch request.method {
        case "initialize":
            let version = await session.initialize(params)

            var result: [String: JSONValue] = [
                "protocolVersion": .string(version),
                "capabilities": .object([
                    "tools": .object([
                        "listChanged": .bool(false),
                    ]),
                ]),
                "serverInfo": try .encoding(info),
            ]
            result["instructions"] = instructions.map(JSONValue.string)

            return .object(result)

        case "ping":
            return .object([:])

        case "tools/list":
            return .object([
                "tools": try .encoding(
                    try await tools.tools(in: session)
                ),
            ])

        case "tools/call":
            guard case .string(let name)? = params["name"] else {
                throw JSONRPCError.invalidParams("tools/call needs a tool name.")
            }

            return try .encoding(
                try await tools.call(
                    name,
                    arguments: Self.object(params["arguments"]),
                    in: session
                )
            )

        default:
            throw JSONRPCError.methodNotFound(request.method)
        }
    }

    static func object(
        _ value: JSONValue?
    ) -> [String: JSONValue] {
        guard case .object(let object)? = value else {
            return [:]
        }

        return object
    }
}
