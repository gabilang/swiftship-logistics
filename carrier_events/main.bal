import ballerina/file;
import ballerina/http;
import ballerina/io;
import ballerina/log;
import ballerinax/kafka;

import swiftship/logistics_commons as lc;

configurable string shipmentsApiUrl = "http://localhost:9090";
configurable string bootstrapServers = "localhost:9092";
configurable string topic = "carrier.scans";
configurable string consumerGroup = "swiftship-carrier-events";
// Set both for a managed broker (SASL over TLS); leave both empty for a plaintext local broker.
configurable string kafkaUsername = "";
configurable string kafkaPassword = "";
// PLAIN for Confluent Cloud; SCRAM-SHA-256 or SCRAM-SHA-512 for Aiven and Redpanda.
configurable kafka:AuthenticationMechanism kafkaSaslMechanism = kafka:AUTH_SASL_PLAIN;
// PEM of the CA that signs the broker's certificate, for brokers whose certificate a public CA does
// not sign (Aiven's ca.pem). Empty trusts the JVM's default CAs.
configurable string kafkaCaCert = "";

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

function consumerConfig() returns kafka:ConsumerConfiguration|error {
    kafka:ConsumerConfiguration config = {
        groupId: consumerGroup,
        topics: [topic],
        offsetReset: kafka:OFFSET_RESET_EARLIEST,
        pollingInterval: 1
    };
    if kafkaUsername != "" {
        config.auth = {mechanism: kafkaSaslMechanism, username: kafkaUsername, password: kafkaPassword};
        config.securityProtocol = kafka:PROTOCOL_SASL_SSL;
        if kafkaCaCert.trim() != "" {
            config.secureSocket = {cert: check writeCaCert(kafkaCaCert)};
        }
    }
    return config;
}

// The Kafka client reads a trusted certificate only from a file. A PEM pasted into a single-line
// field arrives with literal \n sequences, which are turned back into line breaks.
function writeCaCert(string pem) returns string|error {
    string path = check file:createTemp(suffix = ".pem");
    check io:fileWriteString(path, unescapeNewlines(pem.trim()) + "\n");
    return path;
}

function unescapeNewlines(string text) returns string {
    string out = "";
    string rest = text;
    int? i = rest.indexOf("\\n");
    while i is int {
        out += rest.substring(0, i) + "\n";
        rest = rest.substring(i + 2);
        i = rest.indexOf("\\n");
    }
    return out + rest;
}

listener kafka:Listener carrierScans = new (bootstrapServers, check consumerConfig());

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
