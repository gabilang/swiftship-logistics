import ballerina/time;

import swiftship/logistics_commons as lc;

// In-memory so the API runs with no database to provision. Each replica holds its own data,
// so run one replica, and expect a restart to bring back only the seed data.
isolated map<Entry> store = {};
isolated int nextTrackingNumber = 10000001;

type Entry record {|
    lc:Shipment shipment;
    lc:TrackingEvent[] history;
|};

type Rejection record {|
    int status;
    string message;
|};

isolated function stamp(time:Utc at) returns string => time:utcToString(at);

isolated function book(lc:ShipmentRequest req, time:Utc at) returns lc:Shipment|Rejection {
    string? invalid = lc:validateRequest(req);
    if invalid is string {
        return {status: 400, message: invalid};
    }
    string trackingId;
    lock {
        trackingId = string `SS${nextTrackingNumber}`;
        nextTrackingNumber += 1;
    }
    string created = stamp(at);
    lc:Shipment shipment = {
        trackingId,
        merchantRef: req.merchantRef,
        customerName: req.customerName,
        customerEmail: req.customerEmail,
        destination: req.destination,
        weightKg: req.weightKg,
        serviceLevel: req.serviceLevel,
        carrier: lc:assignCarrier(req.serviceLevel, req.destination.country),
        shippingCost: lc:shippingCost(req.weightKg, req.serviceLevel),
        status: lc:CREATED,
        createdAt: created,
        promisedBy: stamp(time:utcAddSeconds(at, <decimal>(lc:promiseHours(req.serviceLevel) * 3600))),
        lastUpdated: created
    };
    lc:TrackingEvent booked = {status: lc:CREATED, location: "SwiftShip booking", occurredAt: created, 'source: "shipments-api"};
    lock {
        foreach Entry existing in store {
            if existing.shipment.merchantRef == req.merchantRef {
                return {status: 409, message: string `merchantRef ${req.merchantRef} is already booked as ${existing.shipment.trackingId}`};
            }
        }
        store[trackingId] = {shipment: shipment.clone(), history: [booked.clone()]};
    }
    return shipment;
}

isolated function findShipment(string trackingId) returns lc:Shipment? {
    lock {
        return store[trackingId]?.shipment.clone();
    }
}

isolated function allShipments() returns lc:Shipment[] {
    lock {
        return store.toArray().map(e => e.shipment).clone();
    }
}

isolated function historyOf(string trackingId) returns lc:TrackingEvent[]? {
    lock {
        return store[trackingId]?.history.clone();
    }
}

isolated function recordEvent(string trackingId, lc:TrackingEvent event) returns lc:Shipment|Rejection {
    lock {
        Entry? entry = store[trackingId];
        if entry is () {
            return {status: 404, message: string `no shipment ${trackingId}`};
        }
        lc:Shipment current = entry.shipment;
        if lc:isFinal(current.status) {
            return {status: 409, message: string `${trackingId} is already ${current.status}`};
        }
        current.status = event.status;
        current.lastLocation = event.location;
        current.lastUpdated = event.occurredAt;
        if event.status == lc:DELIVERED {
            _ = current.removeIfHasKey("redelivery");
        }
        entry.history.push(event.clone());
        return current.clone();
    }
}

isolated function markSlaBreached(string trackingId) returns lc:Shipment|Rejection {
    lock {
        Entry? entry = store[trackingId];
        if entry is () {
            return {status: 404, message: string `no shipment ${trackingId}`};
        }
        lc:Shipment current = entry.shipment;
        current.slaBreached = true;
        return current.clone();
    }
}

isolated function scheduleRedelivery(string trackingId, lc:RedeliveryRequest req) returns lc:Shipment|Rejection {
    if !re `\d{4}-\d{2}-\d{2}`.isFullMatch(req.preferredDate) {
        return {status: 400, message: string `preferredDate must be yyyy-MM-dd, got '${req.preferredDate}'`};
    }
    string today = stamp(time:utcNow()).substring(0, 10);
    if req.preferredDate <= today {
        return {status: 400, message: string `preferredDate must be after ${today}`};
    }
    lock {
        Entry? entry = store[trackingId];
        if entry is () {
            return {status: 404, message: string `no shipment ${trackingId}`};
        }
        lc:Shipment current = entry.shipment;
        if lc:isFinal(current.status) {
            return {status: 409, message: string `${trackingId} is already ${current.status}`};
        }
        current.redelivery = req.clone();
        string? instructions = req.instructions;
        entry.history.push({
            status: current.status,
            location: current.lastLocation ?: "SwiftShip booking",
            occurredAt: stamp(time:utcNow()),
            'source: "customer-care",
            note: string `Redelivery requested for ${req.preferredDate}` + (instructions is string ? string `: ${instructions}` : "")
        });
        return current.clone();
    }
}

isolated function summarize() returns lc:NetworkSummary {
    lc:Shipment[] all = allShipments();
    map<int> byStatus = {};
    int breached = 0;
    int redelivery = 0;
    foreach lc:Shipment s in all {
        byStatus[s.status] = (byStatus[s.status] ?: 0) + 1;
        breached += s.slaBreached ? 1 : 0;
        redelivery += s.redelivery is lc:RedeliveryRequest ? 1 : 0;
    }
    return {total: all.length(), byStatus, slaBreached: breached, awaitingRedelivery: redelivery};
}
