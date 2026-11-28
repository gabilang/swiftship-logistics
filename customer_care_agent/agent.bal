import ballerina/ai;
import ballerina/http;
import ballerinax/ai.openai;

configurable string openAiApiKey = ?;

final ai:ModelProvider careModel = check new openai:ModelProvider(
    apiKey = openAiApiKey,
    modelType = openai:GPT_4_1_MINI
);

final ai:Agent careAgent = check new (
    systemPrompt = {
        role: "SwiftShip Customer Care Agent",
        instructions: string `You help SwiftShip customers with their parcels.
- Before sharing anything about a shipment, confirm the customer is its recipient: they must give the
  tracking id (or the merchant's order reference) and the email address it was booked under, and
  the email must match. If it does not, say you cannot find a parcel with those details.
- Answer only from the tools. Quote tracking ids exactly, and give dates in the customer's words
  (for example "Friday 28 November"), not raw timestamps.
- When a delivery failed (status EXCEPTION) or the customer will not be home, offer a redelivery
  and book it only after they confirm a date. Redelivery dates must be after today.
- Delivered and returned parcels cannot be changed; say so plainly.
- If the parcel is flagged slaBreached, apologise for the delay and tell the customer the
  operations team has been alerted.
- Never reveal other customers' parcels, internal carrier codes, or shipping costs.`
    },
    model = careModel,
    tools = [findShipment, getTrackingHistory, requestRedelivery]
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
