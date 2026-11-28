import ballerina/http;
import ballerina/log;
import ballerinax/kafka;

import swiftship/logistics_commons as lc;

configurable string shipmentsApiUrl = "http://localhost:9090";
configurable string bootstrapServers = "localhost:9092";
configurable string topic = "carrier.scans";
configurable string consumerGroup = "swiftship-carrier-events";
// Set both for a managed broker (SASL/PLAIN over TLS, as Confluent Cloud and Aiven use); leave
// both empty for a plaintext local broker.
configurable string kafkaUsername = "";
configurable string kafkaPassword = "";

// A scan as the carriers publish it. Each carrier uses its own scan codes.
type CarrierScan record {
    string carrierCode;
    string trackingId;
    string scanCode;
    string facility;
    string scannedAt;
    string remark?;
};

// Carrier scan codes, normalised to SwiftShip statuses. A code missing here is logged and skipped,
// so a carrier adding codes does not corrupt shipment state.
final readonly & map<lc:ShipmentStatus> scanCodes = {
    "PU": lc:PICKED_UP,
    "PKP": lc:PICKED_UP,
    "AF": lc:IN_TRANSIT,
    "DF": lc:IN_TRANSIT,
    "ARR": lc:IN_TRANSIT,
    "OD": lc:OUT_FOR_DELIVERY,
    "OFD": lc:OUT_FOR_DELIVERY,
    "DL": lc:DELIVERED,
    "POD": lc:DELIVERED,
    "NA": lc:EXCEPTION,
    "DMG": lc:EXCEPTION,
    "RTS": lc:RETURNED
};

final http:Client shipmentsApi = check new (shipmentsApiUrl, retryConfig = {count: 3, interval: 2, backOffFactor: 2});

function consumerConfig() returns kafka:ConsumerConfiguration {
    kafka:ConsumerConfiguration config = {
        groupId: consumerGroup,
        topics: [topic],
        offsetReset: kafka:OFFSET_RESET_EARLIEST,
        pollingInterval: 1
    };
    if kafkaUsername != "" {
        config.auth = {mechanism: kafka:AUTH_SASL_PLAIN, username: kafkaUsername, password: kafkaPassword};
        config.securityProtocol = kafka:PROTOCOL_SASL_SSL;
    }
    return config;
}

listener kafka:Listener carrierScans = new (bootstrapServers, consumerConfig());

service on carrierScans {

    remote function onConsumerRecord(CarrierScan[] scans) {
        foreach CarrierScan scan in scans {
            error? result = apply(scan);
            if result is error {
                log:printError("Carrier scan not applied", result, trackingId = scan.trackingId,
                        carrier = scan.carrierCode, scanCode = scan.scanCode);
            }
        }
    }

    remote function onError(kafka:Error err) {
        log:printError("Could not read a carrier scan", err);
    }
}

function apply(CarrierScan scan) returns error? {
    lc:ShipmentStatus? status = scanCodes[scan.scanCode.toUpperAscii()];
    if status is () {
        log:printWarn("Unknown scan code skipped", carrier = scan.carrierCode, scanCode = scan.scanCode,
                trackingId = scan.trackingId);
        return;
    }
    lc:TrackingEvent event = {
        status,
        location: scan.facility,
        occurredAt: scan.scannedAt,
        'source: scan.carrierCode,
        note: scan.remark
    };
    http:Response res = check shipmentsApi->post(string `/shipments/${scan.trackingId}/events`, event);
    int code = res.statusCode;
    match code {
        _ if code >= 200 && code < 300 => {
            log:printInfo("Scan applied", trackingId = scan.trackingId, status = status, facility = scan.facility);
        }
        404 => {
            log:printWarn("Scan for a parcel SwiftShip does not know", trackingId = scan.trackingId,
                    carrier = scan.carrierCode);
        }
        409 => {
            // Carriers resend scans; one arriving after delivery is expected, not a failure.
            log:printInfo("Late scan ignored for a closed shipment", trackingId = scan.trackingId, scanCode = scan.scanCode);
        }
        _ => {
            return error(string `shipments API answered ${res.statusCode}: ${check res.getTextPayload()}`);
        }
    }
}
