# Hours from booking to the promised delivery time.
#
# + level - The service level bought
# + return - Hours until the delivery promise falls due
public isolated function promiseHours(ServiceLevel level) returns int {
    match level {
        SAME_DAY => {
            return 12;
        }
        EXPRESS => {
            return 48;
        }
    }
    return 120;
}

# Carrier that handles a shipment: same-day stays with the in-house fleet, domestic goes to the
# local partner and cross-border to the international one.
#
# + level - The service level bought
# + country - ISO 3166-1 alpha-2 destination country
# + return - The carrier code
public isolated function assignCarrier(ServiceLevel level, string country) returns string {
    if level == SAME_DAY {
        return "SWIFT-FLEET";
    }
    return country == "LK" ? "ISLAND-EXPRESS" : "GLOBAL-PARCEL";
}

# Price in USD: a base fee per service level plus a per-kg rate, billed on at least 0.5 kg.
#
# + weightKg - Parcel weight
# + level - The service level bought
# + return - The shipping cost, rounded to cents
public isolated function shippingCost(decimal weightKg, ServiceLevel level) returns decimal {
    decimal billable = weightKg < 0.5d ? 0.5d : weightKg;
    [decimal, decimal] [base, perKg] = level == SAME_DAY ? [12.00d, 3.50d]
        : level == EXPRESS ? [8.00d, 2.25d] : [4.50d, 1.20d];
    return (base + billable * perKg).round(2);
}

# Whether a parcel has left the network for good.
#
# + status - The shipment status
# + return - `true` for `DELIVERED` and `RETURNED`
public isolated function isFinal(ShipmentStatus status) returns boolean => status == DELIVERED || status == RETURNED;

# Checks a booking before it is accepted.
#
# + req - The booking
# + return - Why the booking is rejected, or nil when it is valid
public isolated function validateRequest(ShipmentRequest req) returns string? {
    if req.merchantRef.trim() == "" {
        return "merchantRef is required";
    }
    if !req.customerEmail.includes("@") {
        return string `customerEmail '${req.customerEmail}' is not an email address`;
    }
    if req.weightKg <= 0d || req.weightKg > 30d {
        return string `weightKg must be above 0 and at most 30, got ${req.weightKg}`;
    }
    if req.destination.country.length() != 2 {
        return string `country must be a 2-letter ISO code, got '${req.destination.country}'`;
    }
    return ();
}
