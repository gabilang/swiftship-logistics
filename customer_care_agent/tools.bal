import ballerina/ai;
import ballerina/http;
import ballerina/log;

import swiftship/logistics_commons as lc;

configurable string shipmentsApiUrl = "http://localhost:9090";
// Sent as X-API-Key when set. An agent runs in a sandbox that cannot reach the project's
// services directly, so in the cloud shipmentsApiUrl is the Shipments API's gateway URL and this
// is a key for it.
configurable string shipmentsApiKey = "";

final http:Client shipmentsApi = check new (shipmentsApiUrl);

final readonly & map<string> authHeaders = shipmentsApiKey == "" ? {} : {"X-API-Key": shipmentsApiKey};

// The model sees a tool's error only as text, so failures are logged for whoever runs the agent.
isolated function logged(string tool, error e) returns error {
    log:printError("Tool failed", e, tool = tool);
    return e;
}

// What the agent may tell a customer about a parcel. Price, carrier and internal flags beyond
// the SLA breach stay out of the agent's context, so it cannot leak them.
type CustomerView record {|
    string trackingId;
    string merchantRef;
    string customerEmail;
    lc:ShipmentStatus status;
    string city;
    string promisedBy;
    string lastUpdated;
    string lastLocation?;
    boolean slaBreached;
    lc:RedeliveryRequest redelivery?;
|};

isolated function toView(lc:Shipment s) returns CustomerView => {
    trackingId: s.trackingId,
    merchantRef: s.merchantRef,
    customerEmail: s.customerEmail,
    status: s.status,
    city: s.destination.city,
    promisedBy: s.promisedBy,
    lastUpdated: s.lastUpdated,
    lastLocation: s.lastLocation,
    slaBreached: s.slaBreached,
    redelivery: s.redelivery
};

# Finds a customer's shipment by tracking id or by the merchant's order reference.
#
# + reference - A SwiftShip tracking id (starts with SS) or the order reference from the shop
# + return - The shipment, or an error when none matches
@ai:AgentTool
isolated function findShipment(string reference) returns CustomerView|error {
    string ref = reference.trim();
    do {
        if ref.toUpperAscii().startsWith("SS") {
            lc:Shipment|http:ClientError s = shipmentsApi->get(string `/shipments/${ref.toUpperAscii()}`, authHeaders);
            if s is lc:Shipment {
                return toView(s);
            }
            if !(s is http:ClientRequestError && s.detail().statusCode == 404) {
                fail s;
            }
        }
        lc:Shipment[] byRef = check shipmentsApi->get(string `/shipments?merchantRef=${ref}`, authHeaders);
        if byRef.length() == 0 {
            return error(string `No shipment matches '${ref}'.`);
        }
        return toView(byRef[0]);
    } on fail error e {
        return logged("findShipment", e);
    }
}

# Lists the scans and status changes of a shipment, oldest first.
#
# + trackingId - The SwiftShip tracking id
# + return - The tracking events
@ai:AgentTool
isolated function getTrackingHistory(string trackingId) returns lc:TrackingEvent[]|error {
    lc:TrackingEvent[]|error events = shipmentsApi->get(string `/shipments/${trackingId}/events`, authHeaders);
    if events is error {
        return logged("getTrackingHistory", events);
    }
    return from lc:TrackingEvent e in events
        select {status: e.status, location: e.location, occurredAt: e.occurredAt, 'source: "SwiftShip", note: e.note};
}

# Books another delivery attempt. Call only after the customer has confirmed the date.
#
# + trackingId - The SwiftShip tracking id
# + preferredDate - The date to deliver on, yyyy-MM-dd, after today
# + instructions - Optional note for the driver, for example "leave with the neighbour at no. 14"
# + return - The updated shipment, or why the redelivery could not be booked
@ai:AgentTool
isolated function requestRedelivery(string trackingId, string preferredDate, string? instructions = ())
        returns CustomerView|error {
    lc:RedeliveryRequest req = {preferredDate, instructions};
    http:Response|error res = shipmentsApi->post(string `/shipments/${trackingId}/redelivery`, req, authHeaders);
    if res is error {
        return logged("requestRedelivery", res);
    }
    json body = check res.getJsonPayload();
    if res.statusCode >= 300 {
        lc:ErrorBody err = check body.fromJsonWithType();
        return error(err.message);
    }
    return toView(check body.fromJsonWithType());
}
