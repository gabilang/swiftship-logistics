import ballerina/http;
import ballerina/time;

import swiftship/logistics_commons as lc;

// POST resources answer 201 by default; these update an existing shipment, so they answer 200.
type Updated record {|
    *http:Ok;
    lc:Shipment body;
|};

configurable int port = 9090;

function init() returns error? {
    check seed();
}


isolated function reject(Rejection r) returns http:BadRequest|http:NotFound|http:Conflict {
    lc:ErrorBody body = {message: r.message};
    match r.status {
        404 => {
            return <http:NotFound>{body};
        }
        409 => {
            return <http:Conflict>{body};
        }
    }
    return <http:BadRequest>{body};
}

# SwiftShip shipments API: book parcels, record tracking scans and manage delivery exceptions.
service / on new http:Listener(port) {

    # Lists shipments, newest first, optionally filtered.
    #
    # + status - Only shipments in this status, for example `IN_TRANSIT`
    # + breached - Only shipments whose SLA flag matches
    # + merchantRef - Only the shipment booked with this merchant reference
    # + customerEmail - Only shipments for this customer
    # + return - The matching shipments
    resource function get shipments(string? status, boolean? breached, string? merchantRef, string? customerEmail)
            returns lc:Shipment[] {
        lc:Shipment[] matches = from lc:Shipment s in allShipments()
            where (status is () || s.status == status)
                && (breached is () || s.slaBreached == breached)
                && (merchantRef is () || s.merchantRef == merchantRef)
                && (customerEmail is () || s.customerEmail.equalsIgnoreCaseAscii(customerEmail))
            order by s.createdAt descending
            select s;
        return matches;
    }

    # Books a shipment. A merchant reference can be booked once; a repeat gets 409.
    #
    # + req - The booking
    # + return - The booked shipment with its tracking id, price and delivery promise
    resource function post shipments(lc:ShipmentRequest req) returns http:Created|http:BadRequest|http:NotFound|http:Conflict {
        lc:Shipment|Rejection booked = book(req, time:utcNow());
        if booked is Rejection {
            return reject(booked);
        }
        return <http:Created>{headers: {"Location": string `/shipments/${booked.trackingId}`}, body: booked};
    }

    # + trackingId - The SwiftShip tracking id, for example `SS10000001`
    # + return - The shipment, or 404
    resource function get shipments/[string trackingId]() returns lc:Shipment|http:NotFound {
        lc:Shipment? shipment = findShipment(trackingId);
        return shipment ?: <http:NotFound>{body: {message: string `no shipment ${trackingId}`}};
    }

    # + trackingId - The SwiftShip tracking id
    # + return - Every scan and status change, oldest first, or 404
    resource function get shipments/[string trackingId]/events() returns lc:TrackingEvent[]|http:NotFound {
        lc:TrackingEvent[]? history = historyOf(trackingId);
        return history ?: <http:NotFound>{body: {message: string `no shipment ${trackingId}`}};
    }

    # Records a scan or status change. A delivered or returned shipment takes no more events (409).
    #
    # + trackingId - The SwiftShip tracking id
    # + event - The scan
    # + return - The updated shipment
    resource function post shipments/[string trackingId]/events(lc:TrackingEvent event)
            returns Updated|http:BadRequest|http:NotFound|http:Conflict {
        lc:Shipment|Rejection updated = recordEvent(trackingId, event);
        return updated is Rejection ? reject(updated) : <Updated>{body: updated};
    }

    # Flags a shipment as past its delivery promise. Idempotent.
    #
    # + trackingId - The SwiftShip tracking id
    # + return - The updated shipment
    resource function post shipments/[string trackingId]/sla\-breach() returns Updated|http:BadRequest|http:NotFound|http:Conflict {
        lc:Shipment|Rejection updated = markSlaBreached(trackingId);
        return updated is Rejection ? reject(updated) : <Updated>{body: updated};
    }

    # Asks for another delivery attempt on a later date.
    #
    # + trackingId - The SwiftShip tracking id
    # + req - The preferred date and any instructions for the driver
    # + return - The updated shipment
    resource function post shipments/[string trackingId]/redelivery(lc:RedeliveryRequest req)
            returns Updated|http:BadRequest|http:NotFound|http:Conflict {
        lc:Shipment|Rejection updated = scheduleRedelivery(trackingId, req);
        return updated is Rejection ? reject(updated) : <Updated>{body: updated};
    }

    # + return - Shipment counts by status, SLA breaches and pending redeliveries
    resource function get summary() returns lc:NetworkSummary => summarize();
}
