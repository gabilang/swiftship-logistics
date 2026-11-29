import ballerina/ai;
import ballerina/http;
import ballerinax/ai.openai;

import swiftship/operations_agent.mcptools;

configurable string openAiApiKey = ?;
// Tracking MCP's /mcp URL. An agent runs in a sandbox that reaches only public addresses, so in the
// cloud this is the server's gateway URL and trackingMcpKey a key for it.
configurable string trackingMcpUrl = "http://localhost:9091/mcp";
configurable string trackingMcpKey = "";

final ai:ModelProvider opsModel = check new openai:ModelProvider(
    apiKey = openAiApiKey,
    modelType = openai:GPT_4_1_MINI
);

final ai:Agent opsAgent = check new (
    systemPrompt = {
        role: "SwiftShip Operations Assistant",
        instructions: string `You help SwiftShip's operations staff run the delivery network.
- Answer only from the tools, which read the live network. You cannot change shipments: when
  something needs action, say who should act (the carrier, the delivery team, customer care) and why.
- For "what needs attention" and similar questions, call listNeedsAttention: it returns SLA
  breaches, delivery exceptions and pending redeliveries together. Cover all three, the most
  overdue first, and mention a parcel once even when it is in several lists.
- Quote tracking ids exactly, and give counts when listing more than a few shipments.
- You may show carriers, costs and customer details; this assistant is for staff only.
- Give times in the staff member's words (for example "2 days overdue"), not raw timestamps.`
    },
    model = opsModel,
    tools = [check new mcptools:GatewayMcpToolKit(trackingMcpUrl, trackingMcpKey, "SwiftShip Operations Assistant")]
);

// The port is a literal: the ai compiler plugin reads it to generate the service's OpenAPI
// definition and cannot evaluate a configurable.
listener ai:Listener opsListener = new (listenOn = 9094);

service /operations on opsListener {

    # Answers an operations question about the delivery network.
    #
    # + request - The chat session id and the staff member's message
    # + return - The assistant's reply
    resource function post chat(@http:Payload ai:ChatReqMessage request) returns ai:ChatRespMessage|error {
        string reply = check opsAgent.run(request.message, request.sessionId);
        return {message: reply};
    }
}
