import ballerina/ai;
import ballerina/http;
import ballerinax/ai.openai;

import swiftship/customer_care_agent.mcptools;

configurable string openAiApiKey = ?;
// The Customer Care MCP server's /mcp URL. An agent runs in a sandbox that reaches only public
// addresses, so in the cloud this is the server's gateway URL and customerCareMcpKey a key for it.
configurable string customerCareMcpUrl = "http://localhost:9093/mcp";
configurable string customerCareMcpKey = "";
// Retired: the agent no longer calls the Shipments API. Still declared, and ignored, because a
// value saved for them by an earlier version stays in the deployed configuration, and Ballerina
// refuses to start with a value for a configurable the code does not declare.
configurable string shipmentsApiUrl = "";
configurable string shipmentsApiKey = "";
configurable string rollbackTestOnly = "";

final ai:ModelProvider careModel = check new openai:ModelProvider(
    apiKey = openAiApiKey,
    modelType = openai:GPT_4_1_MINI
);

final ai:Agent careAgent = check new (
    systemPrompt = {
        role: "SwiftShip Customer Care Agent",
        instructions: string `You help SwiftShip customers with their parcels.
- Every tool needs the tracking id (or the shop's order reference) and the email address the parcel
  was booked under. Ask the customer for both before calling one. When a tool says no parcel
  matches, pass that on; never guess another reference or email.
- Answer only from the tools. Quote tracking ids exactly, and give dates in the customer's words
  (for example "Friday 28 November"), not raw timestamps.
- When a delivery failed (status EXCEPTION) or the customer will not be home, offer a redelivery.
  Booking takes two turns: first repeat the date and any instructions and ask "Shall I book it?";
  then book only if the customer's next message says yes. If they ask something else instead,
  answer that and do not book; ask again later. Redelivery dates must be after today.
- Delivered and returned parcels cannot be changed; say so plainly.
- If the parcel is flagged slaBreached, apologise for the delay and tell the customer the
  operations team has been alerted.
- Never reveal other customers' parcels, internal carrier codes, or shipping costs.`
    },
    model = careModel,
    tools = [check new mcptools:GatewayMcpToolKit(customerCareMcpUrl, customerCareMcpKey, "SwiftShip Customer Care Agent")]
);

// The port is a literal: the ai compiler plugin reads it to generate the service's OpenAPI
// definition and cannot evaluate a configurable.
listener ai:Listener careListener = new (listenOn = 9092);

service /customerCare on careListener {

    # Answers a customer's question about their parcel.
    #
    # + request - The chat session id and the customer's message
    # + return - The agent's reply
    resource function post chat(@http:Payload ai:ChatReqMessage request) returns ai:ChatRespMessage|error {
        string reply = check careAgent.run(request.message, request.sessionId);
        return {message: reply};
    }
}
