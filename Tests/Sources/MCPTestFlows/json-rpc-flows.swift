import Foundation
import JSONRPC
import Primitives
import TestFlows

enum JSONRPCFlows {
    static let flows: [TestFlow] = [
        TestFlow("message-round-trip", tags: ["jsonrpc"]) {
            let messages: [JSONRPCMessage] = [
                .request(.init(id: .int(7), method: "tools/list", params: .object([:]))),
                .request(.init(id: .string("a"), method: "ping")),
                .notification(.init(method: "notifications/initialized")),
                .response(id: .int(7), result: .object(["ok": .bool(true)])),
                .failure(id: .int(3), error: .methodNotFound("x")),
                .failure(id: nil, error: .parseError()),
            ]

            for message in messages {
                let decoded = try JSONRPCPeer.decode(
                    try JSONRPCPeer.encode(message)
                )
                try Expect.equal(decoded, message, "\(message) survives encoding")
            }

            return []
        },

        TestFlow("frames-have-no-newline", tags: ["jsonrpc"]) {
            let frame = try JSONRPCPeer.encode(
                .request(.init(id: .int(1), method: "m", params: .string("two\nlines")))
            )
            try Expect.false(frame.contains(0x0A), "an encoded message never holds a raw newline")
            return []
        },

        TestFlow("rejects-malformed", tags: ["jsonrpc"]) {
            for (text, code) in [
                ("{not json", -32700),
                ("[1,2]", -32600),
                (#"{"id":1,"method":"m"}"#, -32600),
                (#"{"jsonrpc":"2.0","id":true,"method":"m"}"#, -32600),
            ] {
                do {
                    _ = try JSONRPCPeer.decode(Data(text.utf8))
                    try Expect.true(false, "\(text) should not decode")
                } catch let error as JSONRPCError {
                    try Expect.equal(error.code, code, "\(text) → \(code)")
                }
            }

            return []
        },

        TestFlow("requests-both-ways", tags: ["jsonrpc", "peer"]) {
            let (a, b) = JSONRPCMemoryTransport.pair()
            let server = JSONRPCPeer(transport: a)
            let client = JSONRPCPeer(transport: b)

            // The server answers `outer` only after asking the client `inner`.
            let serving = Task {
                try await server.run(requests: { request in
                    guard request.method == "outer" else {
                        throw JSONRPCError.methodNotFound(request.method)
                    }

                    let inner = try await server.request("inner")
                    return .object(["inner": inner])
                })
            }
            let clienting = Task {
                try await client.run(requests: { request in
                    .string("answer to \(request.method)")
                })
            }

            let result = try await client.request("outer")
            try Expect.equal(
                result,
                .object(["inner": .string("answer to inner")]),
                "a handler can wait on its own request to the other side"
            )

            do {
                _ = try await client.request("missing")
                try Expect.true(false, "an unknown method fails")
            } catch let error as JSONRPCError {
                try Expect.equal(error.code, -32601, "method not found")
            }

            a.close()
            b.close()
            try await serving.value
            try await clienting.value

            do {
                _ = try await client.request("late")
                try Expect.true(false, "a closed peer refuses new requests")
            } catch is JSONRPCTransportError {}

            return []
        },
    ]
}
