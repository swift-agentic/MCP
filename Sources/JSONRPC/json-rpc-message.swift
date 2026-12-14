import Foundation
import Primitives

/// A JSON-RPC 2.0 request identifier: a number or a string.
public enum JSONRPCID:
    Sendable,
    Hashable,
    Codable,
    CustomStringConvertible
{
    case int(Int)
    case string(String)

    public init(
        from decoder: any Decoder
    ) throws {
        let container = try decoder.singleValueContainer()

        if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else {
            self = .string(
                try container.decode(String.self)
            )
        }
    }

    public func encode(
        to encoder: any Encoder
    ) throws {
        var container = encoder.singleValueContainer()

        switch self {
        case .int(let value):
            try container.encode(value)

        case .string(let value):
            try container.encode(value)
        }
    }

    public var jsonvalue: JSONValue {
        switch self {
        case .int(let value):
            .int(value)

        case .string(let value):
            .string(value)
        }
    }

    public var description: String {
        switch self {
        case .int(let value):
            String(value)

        case .string(let value):
            value
        }
    }
}

/// A JSON-RPC 2.0 error object. Handlers throw it to answer a request with an error.
public struct JSONRPCError:
    Error,
    Sendable,
    Hashable,
    Codable,
    LocalizedError
{
    public var code: Int
    public var message: String
    public var data: JSONValue?

    public init(
        code: Int,
        message: String,
        data: JSONValue? = nil
    ) {
        self.code = code
        self.message = message
        self.data = data
    }

    public var errorDescription: String? {
        "JSON-RPC error \(code): \(message)"
    }

    public static func parseError(
        _ message: String = "Parse error"
    ) -> Self {
        .init(code: -32700, message: message)
    }

    public static func invalidRequest(
        _ message: String = "Invalid request"
    ) -> Self {
        .init(code: -32600, message: message)
    }

    public static func methodNotFound(
        _ method: String
    ) -> Self {
        .init(code: -32601, message: "Method not found: \(method)")
    }

    public static func invalidParams(
        _ message: String
    ) -> Self {
        .init(code: -32602, message: message)
    }

    public static func internalError(
        _ message: String
    ) -> Self {
        .init(code: -32603, message: message)
    }
}

public struct JSONRPCRequest:
    Sendable,
    Hashable
{
    public var id: JSONRPCID
    public var method: String
    public var params: JSONValue?

    public init(
        id: JSONRPCID,
        method: String,
        params: JSONValue? = nil
    ) {
        self.id = id
        self.method = method
        self.params = params
    }
}

public struct JSONRPCNotification:
    Sendable,
    Hashable
{
    public var method: String
    public var params: JSONValue?

    public init(
        method: String,
        params: JSONValue? = nil
    ) {
        self.method = method
        self.params = params
    }
}

/// One JSON-RPC 2.0 message. Batches are not supported.
public enum JSONRPCMessage:
    Sendable,
    Hashable
{
    case request(JSONRPCRequest)
    case notification(JSONRPCNotification)
    case response(id: JSONRPCID, result: JSONValue)
    /// An error response. The id is nil when the request could not be read.
    case failure(id: JSONRPCID?, error: JSONRPCError)
}

public extension JSONRPCMessage {
    init(
        jsonvalue: JSONValue
    ) throws(JSONRPCError) {
        guard case .object(let object) = jsonvalue else {
            throw .invalidRequest("A message must be a JSON object.")
        }

        guard object["jsonrpc"] == .string("2.0") else {
            throw .invalidRequest("Missing jsonrpc: \"2.0\".")
        }

        let id = try Self.id(object["id"])

        if case .string(let method)? = object["method"] {
            let params = object["params"]

            if let id {
                self = .request(
                    .init(id: id, method: method, params: params)
                )
            } else {
                self = .notification(
                    .init(method: method, params: params)
                )
            }

            return
        }

        if let error = object["error"] {
            self = .failure(
                id: id,
                error: try Self.error(error)
            )

            return
        }

        if let result = object["result"], let id {
            self = .response(id: id, result: result)

            return
        }

        throw .invalidRequest("Neither a request, a notification nor a response.")
    }

    var jsonvalue: JSONValue {
        var object: [String: JSONValue] = [
            "jsonrpc": .string("2.0"),
        ]

        switch self {
        case .request(let request):
            object["id"] = request.id.jsonvalue
            object["method"] = .string(request.method)
            object["params"] = request.params

        case .notification(let notification):
            object["method"] = .string(notification.method)
            object["params"] = notification.params

        case .response(let id, let result):
            object["id"] = id.jsonvalue
            object["result"] = result

        case .failure(let id, let error):
            object["id"] = id?.jsonvalue ?? .null

            var body: [String: JSONValue] = [
                "code": .int(error.code),
                "message": .string(error.message),
            ]
            body["data"] = error.data
            object["error"] = .object(body)
        }

        return .object(object)
    }
}

private extension JSONRPCMessage {
    static func id(
        _ value: JSONValue?
    ) throws(JSONRPCError) -> JSONRPCID? {
        switch value {
        case nil, .null?:
            return nil

        case .int(let value)?:
            return .int(value)

        case .double(let value)? where value.rounded() == value:
            return .int(Int(value))

        case .string(let value)?:
            return .string(value)

        default:
            throw .invalidRequest("An id must be a string or an integer.")
        }
    }

    static func error(
        _ value: JSONValue
    ) throws(JSONRPCError) -> JSONRPCError {
        guard case .object(let object) = value,
              case .string(let message)? = object["message"]
        else {
            throw .invalidRequest("An error must carry a message.")
        }

        let code: Int

        switch object["code"] {
        case .int(let value)?:
            code = value

        case .double(let value)?:
            code = Int(value)

        default:
            throw .invalidRequest("An error must carry an integer code.")
        }

        return .init(
            code: code,
            message: message,
            data: object["data"]
        )
    }
}
