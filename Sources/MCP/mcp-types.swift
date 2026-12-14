import Foundation
import JSONRPC
import Primitives

public enum MCP {
    /// Protocol revisions this package speaks, oldest first. Elicitation exists
    /// from 2025-06-18 on.
    public static let supportedProtocolVersions = [
        "2025-06-18",
        "2025-11-25",
    ]

    public static var latestProtocolVersion: String {
        supportedProtocolVersions[supportedProtocolVersions.count - 1]
    }

    /// The client's version when this package speaks it, otherwise the latest.
    public static func negotiate(
        _ requested: String?
    ) -> String {
        guard let requested,
              supportedProtocolVersions.contains(requested)
        else {
            return latestProtocolVersion
        }

        return requested
    }
}

public enum MCPError:
    Error,
    Sendable,
    LocalizedError
{
    /// The client did not declare form elicitation when it connected.
    case elicitationUnsupported
    case malformed(String)

    public var errorDescription: String? {
        switch self {
        case .elicitationUnsupported:
            "The client does not support elicitation."

        case .malformed(let message):
            message
        }
    }
}

public struct MCPImplementation:
    Sendable,
    Hashable,
    Codable
{
    public var name: String
    public var version: String
    public var title: String?

    public init(
        name: String,
        version: String,
        title: String? = nil
    ) {
        self.name = name
        self.version = version
        self.title = title
    }
}

/// What the client declared in `initialize`, kept raw apart from the parts
/// this package acts on.
public struct MCPClientCapabilities:
    Sendable,
    Hashable
{
    public var raw: [String: JSONValue]

    public init(
        raw: [String: JSONValue] = [:]
    ) {
        self.raw = raw
    }

    /// Form elicitation: `elicitation: {}` (2025-06-18) or `elicitation: { form: {} }`.
    /// An object naming only `url` does not count.
    public var supportsFormElicitation: Bool {
        guard case .object(let elicitation)? = raw["elicitation"] else {
            return false
        }

        if elicitation.isEmpty {
            return true
        }

        return elicitation["form"] != nil
    }
}

public struct MCPToolAnnotations:
    Sendable,
    Hashable,
    Codable
{
    public var title: String?
    public var readOnlyHint: Bool?
    public var destructiveHint: Bool?
    public var idempotentHint: Bool?
    public var openWorldHint: Bool?

    public init(
        title: String? = nil,
        readOnlyHint: Bool? = nil,
        destructiveHint: Bool? = nil,
        idempotentHint: Bool? = nil,
        openWorldHint: Bool? = nil
    ) {
        self.title = title
        self.readOnlyHint = readOnlyHint
        self.destructiveHint = destructiveHint
        self.idempotentHint = idempotentHint
        self.openWorldHint = openWorldHint
    }
}

public struct MCPTool:
    Sendable,
    Hashable,
    Codable
{
    public var name: String
    public var title: String?
    public var description: String?
    /// A JSON Schema object for the tool's arguments.
    public var inputSchema: JSONValue
    public var annotations: MCPToolAnnotations?

    public init(
        name: String,
        title: String? = nil,
        description: String? = nil,
        inputSchema: JSONValue,
        annotations: MCPToolAnnotations? = nil
    ) {
        self.name = name
        self.title = title
        self.description = description
        self.inputSchema = inputSchema
        self.annotations = annotations
    }
}

public enum MCPContent:
    Sendable,
    Hashable,
    Codable
{
    case text(String)

    private enum CodingKeys: String, CodingKey {
        case type, text
    }

    public init(
        from decoder: any Decoder
    ) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)

        guard type == "text" else {
            throw MCPError.malformed("Unsupported content type '\(type)'.")
        }

        self = .text(
            try container.decode(String.self, forKey: .text)
        )
    }

    public func encode(
        to encoder: any Encoder
    ) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)

        switch self {
        case .text(let text):
            try container.encode("text", forKey: .type)
            try container.encode(text, forKey: .text)
        }
    }
}

public struct MCPCallToolResult:
    Sendable,
    Hashable,
    Codable
{
    public var content: [MCPContent]
    public var structuredContent: JSONValue?
    public var isError: Bool

    public init(
        content: [MCPContent],
        structuredContent: JSONValue? = nil,
        isError: Bool = false
    ) {
        self.content = content
        self.structuredContent = structuredContent
        self.isError = isError
    }

    public static func text(
        _ text: String,
        isError: Bool = false
    ) -> Self {
        .init(
            content: [.text(text)],
            isError: isError
        )
    }
}

/// A form the server asks the user to answer. `requestedSchema` is a flat
/// object schema of primitive properties, as the protocol restricts it.
public struct MCPElicitation:
    Sendable,
    Hashable
{
    public var message: String
    public var requestedSchema: JSONValue

    public init(
        message: String,
        requestedSchema: JSONValue
    ) {
        self.message = message
        self.requestedSchema = requestedSchema
    }

    var params: JSONValue {
        // `mode` is left out: form is the default, and 2025-06-18 has no mode.
        .object([
            "message": .string(message),
            "requestedSchema": requestedSchema,
        ])
    }
}

public struct MCPElicitationResult:
    Sendable,
    Hashable
{
    public enum Action:
        String,
        Sendable,
        Hashable,
        Codable
    {
        /// The user submitted the form.
        case accept
        /// The user explicitly refused.
        case decline
        /// The user dismissed the form without choosing.
        case cancel
    }

    public var action: Action
    public var content: [String: JSONValue]

    public init(
        action: Action,
        content: [String: JSONValue] = [:]
    ) {
        self.action = action
        self.content = content
    }

    init(
        jsonvalue: JSONValue
    ) throws {
        guard case .object(let object) = jsonvalue,
              case .string(let raw)? = object["action"],
              let action = Action(rawValue: raw)
        else {
            throw MCPError.malformed("An elicitation result must carry an action.")
        }

        var content: [String: JSONValue] = [:]

        if case .object(let values)? = object["content"] {
            content = values
        }

        self.init(action: action, content: content)
    }
}

extension JSONValue {
    static func encoding<T: Encodable>(
        _ value: T
    ) throws -> JSONValue {
        try JSONDecoder().decode(
            JSONValue.self,
            from: JSONEncoder().encode(value)
        )
    }
}
