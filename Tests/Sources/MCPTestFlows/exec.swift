import TestFlows

@main
struct MCPTestFlowsMain {
    static func main() async {
        await TestFlowCLI.run(MCPTestSuite.suite)
    }
}

enum MCPTestSuite {
    static var suite: TestSuite { TestSuite("mcp", title: "MCP", tests: flows) }

    static let flows: [Test] = JSONRPCFlows.flows + ServerFlows.flows
}
