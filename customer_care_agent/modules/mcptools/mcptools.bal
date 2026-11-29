import ballerina/ai;
import ballerina/http;
import ballerina/mcp.v2 as mcpv2;

# An MCP server's tools for an agent, sent through a gateway that asks for an API key.
#
# A gateway in front of the server asks for its key on every request, the handshake and the tool
# list included, so the key goes on each call as X-API-Key. The toolkit connects once, when it is
# created: if the server is down then, the agent fails to start and is restarted until it is up.
public isolated class GatewayMcpToolKit {
    *ai:McpBaseToolKit;
    private final ai:ToolConfig[] & readonly tools;

    # Connects to the server and lists its tools.
    #
    # + serverUrl - The server's /mcp URL
    # + apiKey - Key sent as X-API-Key; empty sends none
    # + clientName - Name the agent introduces itself with
    # + return - An error when the server cannot be reached or refuses the key
    public isolated function init(string serverUrl, string apiKey, string clientName) returns error? {
        final readonly & map<string> headers = apiKey == "" ? {} : {"X-API-Key": apiKey};
        // HTTP/1.1: over plain http the client would otherwise ask to upgrade to HTTP/2, which a
        // gateway or proxy in between may answer by closing the connection.
        final mcpv2:StreamableHttpClient mcpClient = check new (serverUrl, {httpConfig: {httpVersion: http:HTTP_1_1}});
        _ = check mcpClient->connect({name: clientName, version: "0.1.0"}, headers = headers);
        mcpv2:ListToolsResult listed = check mcpClient->listTools(headers);
        isolated function (mcpv2:CallToolParams params) returns mcpv2:CallToolResult|error dispatch =
            isolated function(mcpv2:CallToolParams params) returns mcpv2:CallToolResult|error {
                return mcpClient->callTool(params, headers);
            };
        ai:ToolConfig[] tools = [];
        foreach mcpv2:ToolDefinition tool in listed.tools {
            map<json> parameters = check tool.inputSchema.cloneWithType();
            tools.push({name: tool.name, description: tool.description ?: "", parameters: parameters.cloneReadOnly(), caller: dispatch});
        }
        self.tools = tools.cloneReadOnly();
    }

    public isolated function getTools() returns ai:ToolConfig[] => self.tools;
}
