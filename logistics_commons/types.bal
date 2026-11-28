// Lifecycle of a parcel. `DELIVERED` and `RETURNED` are final.
public enum ShipmentStatus {
    CREATED,
    PICKED_UP,
    IN_TRANSIT,
    OUT_FOR_DELIVERY,
    DELIVERED,
    EXCEPTION,
    RETURNED
}

// Delivery promise bought by the merchant.
public enum ServiceLevel {
    STANDARD,
    EXPRESS,
    SAME_DAY
}

public type Address record {|
    string line1;
    string city;
    string postalCode;
    // ISO 3166-1 alpha-2 country code
    string country;
|};

// What a merchant sends to book a shipment.
public type ShipmentRequest record {|
    // The merchant's own order reference; unique per shipment
    string merchantRef;
    string customerName;
    string customerEmail;
    Address destination;
    decimal weightKg;
    ServiceLevel serviceLevel = STANDARD;
|};

public type Shipment record {|
    string trackingId;
    string merchantRef;
    string customerName;
    string customerEmail;
    Address destination;
    decimal weightKg;
    ServiceLevel serviceLevel;
    string carrier;
    decimal shippingCost;
    ShipmentStatus status;
    // RFC 3339 timestamps
    string createdAt;
    string promisedBy;
    string lastUpdated;
    string lastLocation?;
    boolean slaBreached = false;
    RedeliveryRequest redelivery?;
|};

// One scan or status change in a parcel's history.
public type TrackingEvent record {|
    ShipmentStatus status;
    string location;
    string occurredAt;
    // Who reported it: a carrier code, "intake", "watchdog" or "customer-care"
    string 'source;
    string note?;
|};

public type RedeliveryRequest record {|
    // yyyy-MM-dd
    string preferredDate;
    string instructions?;
|};

public type NetworkSummary record {|
    int total;
    map<int> byStatus;
    int slaBreached;
    int awaitingRedelivery;
|};

public type ErrorBody record {|
    string message;
|};
