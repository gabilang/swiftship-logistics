import ballerina/http;
import ballerina/mcp;

import swiftship/logistics_commons as lc;

configurable string shipmentsApiUrl = "http://localhost:9090";
configurable int port = 9091;

final http:Client shipmentsApi = check new (shipmentsApiUrl);

listener mcp:StreamableHttpListener mcpListener = check new (port);

// Read-only operations view of the SwiftShip network, for ops staff working from an AI client.
// Changes to shipments go through the shipments API and the customer care agent, not this server.
@mcp:StreamableHttpServiceConfig {
    info: {name: "SwiftShip Tracking", version: "0.1.0"},
    sessionMode: mcp:STATELESS
}
service mcp:StreamableHttpService /mcp on mcpListener {

    # Looks up one shipment and its full tracking history.
    #
    # + trackingId - SwiftShip tracking id, for example SS10000001
    # + return - The shipment and its events, oldest first
    @mcp:Tool
    remote function trackShipment(string trackingId) returns record {|lc:Shipment shipment; lc:TrackingEvent[] events;|}|error {
        lc:Shipment shipment = check shipmentsApi->get(string `/shipments/${trackingId}`);
        lc:TrackingEvent[] events = check shipmentsApi->get(string `/shipments/${trackingId}/events`);
        return {shipment, events};
    }

    # Lists shipments in one status, newest first.
    #
    # + status - One of CREATED, PICKED_UP, IN_TRANSIT, OUT_FOR_DELIVERY, DELIVERED, EXCEPTION, RETURNED
    # + return - The matching shipments
    @mcp:Tool
    remote function listShipmentsByStatus(lc:ShipmentStatus status) returns lc:Shipment[]|error {
        return shipmentsApi->get(string `/shipments?status=${status}`);
    }

    # Lists every shipment the SLA watchdog has flagged as past its delivery promise.
    #
    # + return - The breached shipments
    @mcp:Tool
    remote function listSlaBreaches() returns lc:Shipment[]|error {
        return shipmentsApi->get("/shipments?breached=true");
    }

    # Lists shipments where delivery failed (status EXCEPTION) or a redelivery is pending.
    #
    # + return - The shipments needing attention from the delivery team
    @mcp:Tool
    remote function listDeliveryExceptions() returns lc:Shipment[]|error {
        lc:Shipment[] all = check shipmentsApi->get("/shipments");
        return from lc:Shipment s in all
            where s.status == lc:EXCEPTION || s.redelivery is lc:RedeliveryRequest
            select s;
    }

    # Network health: shipment counts by status, SLA breaches and pending redeliveries.
    #
    # + return - The summary
    @mcp:Tool
    remote function getNetworkSummary() returns lc:NetworkSummary|error {
        return shipmentsApi->get("/summary");
    }
}
