import ballerina/ai;
import ballerina/http;

import swiftship/logistics_commons as lc;

configurable string shipmentsApiUrl = "http://localhost:9090";

final http:Client shipmentsApi = check new (shipmentsApiUrl);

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
    if ref.toUpperAscii().startsWith("SS") {
        lc:Shipment|http:ClientError s = shipmentsApi->get(string `/shipments/${ref.toUpperAscii()}`);
        if s is lc:Shipment {
            return toView(s);
        }
    }
    lc:Shipment[] byRef = check shipmentsApi->get(string `/shipments?merchantRef=${ref}`);
    if byRef.length() == 0 {
        return error(string `No shipment matches '${ref}'.`);
    }
    return toView(byRef[0]);
}

# Lists the scans and status changes of a shipment, oldest first.
#
# + trackingId - The SwiftShip tracking id
# + return - The tracking events
@ai:AgentTool
isolated function getTrackingHistory(string trackingId) returns lc:TrackingEvent[]|error {
    lc:TrackingEvent[] events = check shipmentsApi->get(string `/shipments/${trackingId}/events`);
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
    http:Response res = check shipmentsApi->post(string `/shipments/${trackingId}/redelivery`, req);
    json body = check res.getJsonPayload();
    if res.statusCode >= 300 {
        lc:ErrorBody err = check body.fromJsonWithType();
        return error(err.message);
    }
    return toView(check body.fromJsonWithType());
}
