import TestFlows

@main
struct MCPTestFlowsMain {
    static func main() async {
        await TestFlowCLI.run(
            suite: MCPTestSuite.self
        )
    }
}

enum MCPTestSuite: TestFlowRegistry {
    static let title = "MCP"

    static let flows: [TestFlow] = JSONRPCFlows.flows + ServerFlows.flows
}
