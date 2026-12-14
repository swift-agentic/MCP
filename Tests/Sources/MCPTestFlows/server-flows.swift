import Foundation
import JSONRPC
import MCP
import Primitives
import TestFlows

/// One tool, `confirm`, that asks the user before it answers.
struct ConfirmingTools: MCPToolProvider {
    func tools(
        in session: MCPServerSession
    ) async throws -> [MCPTool] {
        [
            .init(
                name: "confirm",
                description: "Asks, then answers.",
                inputSchema: .object(["type": .string("object")]),
                annotations: .init(readOnlyHint: false)
            ),
        ]
    }

    func call(
        _ name: String,
        arguments: [String: JSONValue],
        in session: MCPServerSession
    ) async throws -> MCPCallToolResult {
        guard name == "confirm" else {
            throw JSONRPCError.invalidParams("Unknown tool '\(name)'.")
        }

        do {
            let answer = try await session.elicit(
                .init(
                    message: "Go ahead?",
                    requestedSchema: .object([
                        "type": .string("object"),
                        "properties": .object([:]),
                    ])
                )
            )

            return .text(answer.action.rawValue)
        } catch MCPError.elicitationUnsupported {
            return .text("refused: no elicitation", isError: true)
        }
    }
}

/// A server on one end of a memory transport, and a client peer on the other
/// that answers elicitations with `answer`.
struct Connection {
    let client: JSONRPCPeer
    let ends: (JSONRPCMemoryTransport, JSONRPCMemoryTransport)
    let tasks: [Task<Void, any Error>]

    init(
        answer: MCPElicitationResult.Action
    ) {
        ends = JSONRPCMemoryTransport.pair()
        client = JSONRPCPeer(transport: ends.1)

        let server = MCPServer(
            info: .init(name: "test", version: "0"),
            tools: ConfirmingTools()
        )
        let serverEnd = ends.0
        let client = client

        tasks = [
            Task {
                try await server.run(transport: serverEnd)
            },
            Task {
                try await client.run(requests: { request in
                    guard request.method == "elicitation/create" else {
                        throw JSONRPCError.methodNotFound(request.method)
                    }

                    return .object(["action": .string(answer.rawValue)])
                })
            },
        ]
    }

    func initialize(
        capabilities: [String: JSONValue],
        version: String = "2025-06-18"
    ) async throws -> JSONValue {
        try await client.request(
            "initialize",
            params: .object([
                "protocolVersion": .string(version),
                "capabilities": .object(capabilities),
                "clientInfo": .object([
                    "name": .string("client"),
                    "version": .string("1"),
                ]),
            ])
        )
    }

    func call() async throws -> JSONValue {
        try await client.request(
            "tools/call",
            params: .object([
                "name": .string("confirm"),
                "arguments": .object([:]),
            ])
        )
    }

    func close() async throws {
        ends.0.close()
        ends.1.close()

        for task in tasks {
            try await task.value
        }
    }
}

enum ServerFlows {
    static func text(
        _ result: JSONValue
    ) -> String? {
        guard case .object(let object) = result,
              case .array(let content)? = object["content"],
              case .object(let first)? = content.first,
              case .string(let text)? = first["text"]
        else {
            return nil
        }

        return text
    }

    static let flows: [TestFlow] = [
        TestFlow("initialize-negotiates", tags: ["mcp", "lifecycle"]) {
            let connection = Connection(answer: .accept)

            let known = try await connection.initialize(capabilities: [:])
            guard case .object(let result) = known else {
                try Expect.true(false, "initialize answers with an object")
                return []
            }
            try Expect.equal(result["protocolVersion"], .string("2025-06-18"), "a supported version is kept")
            try Expect.notNil(result["serverInfo"], "names the server")

            let unknown = try await connection.initialize(capabilities: [:], version: "1999-01-01")
            guard case .object(let fallback) = unknown else {
                return []
            }
            try Expect.equal(fallback["protocolVersion"], .string(MCP.latestProtocolVersion), "an unknown version gets the latest")

            try await connection.close()
            return []
        },

        TestFlow("elicitation-capability", tags: ["mcp", "elicitation"]) {
            try Expect.true(MCPClientCapabilities(raw: ["elicitation": .object([:])]).supportsFormElicitation, "{} means form")
            try Expect.true(MCPClientCapabilities(raw: ["elicitation": .object(["form": .object([:])])]).supportsFormElicitation, "form named")
            try Expect.false(MCPClientCapabilities(raw: ["elicitation": .object(["url": .object([:])])]).supportsFormElicitation, "url alone is not form")
            try Expect.false(MCPClientCapabilities().supportsFormElicitation, "absent")
            return []
        },

        TestFlow("tool-asks-through-elicitation", tags: ["mcp", "elicitation"]) {
            for answer in [MCPElicitationResult.Action.accept, .decline, .cancel] {
                let connection = Connection(answer: answer)
                _ = try await connection.initialize(capabilities: ["elicitation": .object([:])])

                let result = try await connection.call()
                try Expect.equal(text(result), answer.rawValue, "the tool sees the user's \(answer.rawValue)")

                try await connection.close()
            }

            return []
        },

        TestFlow("fails-closed-without-elicitation", tags: ["mcp", "elicitation"]) {
            let connection = Connection(answer: .accept)
            _ = try await connection.initialize(capabilities: [:])

            let result = try await connection.call()
            try Expect.equal(text(result), "refused: no elicitation", "no capability, no question, no approval")

            try await connection.close()
            return []
        },

        TestFlow("tools-list-and-errors", tags: ["mcp", "tools"]) {
            let connection = Connection(answer: .accept)
            _ = try await connection.initialize(capabilities: [:])

            let list = try await connection.client.request("tools/list")
            guard case .object(let object) = list, case .array(let tools)? = object["tools"] else {
                try Expect.true(false, "tools/list answers with tools")
                return []
            }
            try Expect.equal(tools.count, 1, "one tool")

            do {
                _ = try await connection.client.request(
                    "tools/call",
                    params: .object(["name": .string("nope")])
                )
                try Expect.true(false, "an unknown tool fails")
            } catch let error as JSONRPCError {
                try Expect.equal(error.code, -32602, "invalid params")
            }

            do {
                _ = try await connection.client.request("resources/list")
                try Expect.true(false, "an unoffered method fails")
            } catch let error as JSONRPCError {
                try Expect.equal(error.code, -32601, "method not found")
            }

            try await connection.close()
            return []
        },
    ]
}
