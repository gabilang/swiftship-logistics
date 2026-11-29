import ballerina/http;
import ballerina/log;
import ballerina/mcp;

import swiftship/logistics_commons as lc;

configurable string shipmentsApiUrl = "http://localhost:9090";
// Sent as X-API-Key when set, for a shipmentsApiUrl that is the Shipments API's gateway URL.
configurable string shipmentsApiKey = "";
configurable int port = 9093;

final http:Client shipmentsApi = check new (shipmentsApiUrl, retryConfig = {count: 3, interval: 2, backOffFactor: 2});

final readonly & map<string> authHeaders = shipmentsApiKey == "" ? {} : {"X-API-Key": shipmentsApiKey};

// One answer for "no such parcel" and "not your parcel", so the tools cannot be used to find out
// which tracking ids or order references exist.
const NOT_FOUND = "No parcel matches those details. Check the tracking id or order reference and the email address it was booked under.";

// What a customer may see of their own parcel. Price, carrier and internal flags beyond the SLA
// breach stay on the server.
type CustomerView record {|
    string trackingId;
    string merchantRef;
    lc:ShipmentStatus status;
    string city;
    string promisedBy;
    string lastUpdated;
    string lastLocation?;
    boolean slaBreached;
    lc:RedeliveryRequest redelivery?;
|};

type CustomerEvent record {|
    lc:ShipmentStatus status;
    string location;
    string occurredAt;
    string note?;
|};

isolated function toView(lc:Shipment s) returns CustomerView => {
    trackingId: s.trackingId,
    merchantRef: s.merchantRef,
    status: s.status,
    city: s.destination.city,
    promisedBy: s.promisedBy,
    lastUpdated: s.lastUpdated,
    lastLocation: s.lastLocation,
    slaBreached: s.slaBreached,
    redelivery: s.redelivery
};

listener mcp:StreamableHttpListener mcpListener = check new (port);

// Customer-facing tools: every one proves ownership with the email the parcel was booked under, on
// the server, so a model that is talked into skipping the check still cannot read another customer's
// parcel. For staff, Tracking MCP serves the whole network read-only.
@mcp:StreamableHttpServiceConfig {
    info: {name: "SwiftShip Customer Care", version: "0.1.0"},
    sessionMode: mcp:STATELESS
}
service mcp:StreamableHttpService /mcp on mcpListener {

    # Finds the customer's parcel by tracking id or by the shop's order reference.
    #
    # + reference - A SwiftShip tracking id (starts with SS) or the order reference from the shop
    # + email - The email address the parcel was booked under
    # + return - The parcel as the customer may see it
    @mcp:Tool
    remote function findMyShipment(string reference, string email) returns CustomerView|error {
        return toView(check owned(reference, email, "findMyShipment"));
    }

    # Lists the scans and status changes of the customer's parcel, oldest first.
    #
    # + trackingId - The SwiftShip tracking id
    # + email - The email address the parcel was booked under
    # + return - The tracking events
    @mcp:Tool
    remote function getMyTrackingHistory(string trackingId, string email) returns CustomerEvent[]|error {
        lc:Shipment s = check owned(trackingId, email, "getMyTrackingHistory");
        lc:TrackingEvent[]|error events = shipmentsApi->get(string `/shipments/${s.trackingId}/events`, authHeaders);
        if events is error {
            return failed("getMyTrackingHistory", events);
        }
        return from lc:TrackingEvent e in events
            select {status: e.status, location: e.location, occurredAt: e.occurredAt, note: e.note};
    }

    # Books another delivery attempt for the customer's parcel. First repeat the date and
    # instructions back to the customer and ask them to confirm. Call this only when their reply to
    # that question says yes.
    #
    # + trackingId - The SwiftShip tracking id
    # + email - The email address the parcel was booked under
    # + preferredDate - The date to deliver on, yyyy-MM-dd, after today
    # + customerConfirmed - True only when the customer's latest message answers your confirmation
    # question with yes. A new question, a change of subject or silence is not a yes.
    # + instructions - Optional note for the driver, for example "leave with the neighbour at no. 14"
    # + return - The updated parcel, or why the redelivery could not be booked
    @mcp:Tool
    remote function requestRedelivery(string trackingId, string email, string preferredDate,
            boolean customerConfirmed, string? instructions = ()) returns CustomerView|error {
        if !customerConfirmed {
            return error("Not booked. Repeat the date and instructions to the customer, ask them to confirm, "
                + "and call again with customerConfirmed true only if they say yes.");
        }
        lc:Shipment s = check owned(trackingId, email, "requestRedelivery");
        lc:RedeliveryRequest req = {preferredDate, instructions};
        http:Response|error res = shipmentsApi->post(string `/shipments/${s.trackingId}/redelivery`, req, authHeaders);
        if res is error {
            return failed("requestRedelivery", res);
        }
        json body = check res.getJsonPayload();
        if res.statusCode >= 300 {
            // The API's own reason, for example a date in the past or a delivered parcel.
            lc:ErrorBody reason = check body.fromJsonWithType();
            return error(reason.message);
        }
        return toView(check body.fromJsonWithType());
    }
}

# Looks a parcel up and checks it was booked under the given email.
#
# + reference - Tracking id or order reference
# + email - The email the caller claims
# + tool - The tool asking, for the log
# + return - The parcel, or the NOT_FOUND error when it does not exist or is someone else's
isolated function owned(string reference, string email, string tool) returns lc:Shipment|error {
    string ref = reference.trim();
    lc:Shipment? found = ();
    if ref.toUpperAscii().startsWith("SS") {
        lc:Shipment|http:ClientError byId = shipmentsApi->get(string `/shipments/${ref.toUpperAscii()}`, authHeaders);
        if byId is lc:Shipment {
            found = byId;
        } else if !(byId is http:ClientRequestError && byId.detail().statusCode == 404) {
            return failed(tool, byId);
        }
    }
    if found is () {
        lc:Shipment[]|error byRef = shipmentsApi->get(string `/shipments?merchantRef=${ref}`, authHeaders);
        if byRef is error {
            return failed(tool, byRef);
        }
        found = byRef.length() > 0 ? byRef[0] : ();
    }
    if found is () || found.customerEmail.toLowerAscii() != email.trim().toLowerAscii() {
        return error(NOT_FOUND);
    }
    return found;
}

// A failure reaching the Shipments API is logged for whoever runs the server; the caller gets a
// sentence it can pass on.
isolated function failed(string tool, error e) returns error {
    log:printError("Shipments API call failed", e, tool = tool);
    return error("The parcel service is unavailable right now. Try again in a few minutes.");
}
