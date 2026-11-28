import ballerina/log;
import ballerina/time;

import swiftship/logistics_commons as lc;

// A few parcels in different states, so every other integration has something to work on as soon
// as the API starts. SS10000003 is past its EXPRESS promise, for the SLA watchdog to find.
function seed() returns error? {
    time:Utc now = time:utcNow();
    [lc:ShipmentRequest, decimal, [lc:ShipmentStatus, string][]][] parcels = [
        [
            {merchantRef: "LUMA-1001", customerName: "Nimali Perera", customerEmail: "nimali@example.com", weightKg: 1.2, serviceLevel: lc:STANDARD,
                destination: {line1: "42 Galle Road", city: "Colombo", postalCode: "00300", country: "LK"}},
            -26 * 3600d,
            [[lc:PICKED_UP, "Colombo hub"], [lc:IN_TRANSIT, "Kandy sort centre"]]
        ],
        [
            {merchantRef: "LUMA-1002", customerName: "Arjun Mehta", customerEmail: "arjun@example.com", weightKg: 0.4, serviceLevel: lc:EXPRESS,
                destination: {line1: "18 MG Road", city: "Bengaluru", postalCode: "560001", country: "IN"}},
            -20 * 3600d,
            [[lc:PICKED_UP, "Colombo hub"], [lc:IN_TRANSIT, "BIA air gateway"], [lc:OUT_FOR_DELIVERY, "Bengaluru depot"]]
        ],
        [
            {merchantRef: "KITE-2001", customerName: "Sarah Collins", customerEmail: "sarah@example.com", weightKg: 3.8, serviceLevel: lc:EXPRESS,
                destination: {line1: "9 King Street", city: "London", postalCode: "EC2V 8EA", country: "GB"}},
            -60 * 3600d,
            [[lc:PICKED_UP, "Colombo hub"], [lc:IN_TRANSIT, "Dubai transit"]]
        ],
        [
            {merchantRef: "KITE-2002", customerName: "Kasun Silva", customerEmail: "kasun@example.com", weightKg: 2.0, serviceLevel: lc:STANDARD,
                destination: {line1: "7 Temple Road", city: "Galle", postalCode: "80000", country: "LK"}},
            -70 * 3600d,
            [[lc:PICKED_UP, "Colombo hub"], [lc:IN_TRANSIT, "Galle depot"], [lc:OUT_FOR_DELIVERY, "Galle depot"], [lc:EXCEPTION, "Galle depot"]]
        ],
        [
            {merchantRef: "LUMA-1003", customerName: "Mei Tan", customerEmail: "mei@example.com", weightKg: 0.9, serviceLevel: lc:SAME_DAY,
                destination: {line1: "3 Ward Place", city: "Colombo", postalCode: "00700", country: "LK"}},
            -8 * 3600d,
            [[lc:PICKED_UP, "Colombo hub"], [lc:OUT_FOR_DELIVERY, "Colombo hub"], [lc:DELIVERED, "3 Ward Place"]]
        ]
    ];
    foreach var [req, ageSeconds, scans] in parcels {
        time:Utc bookedAt = time:utcAddSeconds(now, ageSeconds);
        lc:Shipment|Rejection booked = book(req, bookedAt);
        if booked is Rejection {
            return error(string `seed ${req.merchantRef}: ${booked.message}`);
        }
        foreach int i in 0 ..< scans.length() {
            var [status, location] = scans[i];
            // Scans are spread evenly between booking and now.
            decimal offset = (-ageSeconds) * <decimal>(i + 1) / <decimal>(scans.length() + 1);
            lc:Shipment|Rejection scanned = recordEvent(booked.trackingId, {
                status,
                location,
                occurredAt: stamp(time:utcAddSeconds(bookedAt, offset)),
                'source: booked.carrier,
                note: status == lc:EXCEPTION ? "Recipient not available" : ()
            });
            if scanned is Rejection {
                return error(string `seed ${booked.trackingId}: ${scanned.message}`);
            }
        }
    }
    log:printInfo("Seeded demo shipments", count = parcels.length());
}
