import ballerina/http;
import ballerina/log;
import ballerina/time;

import swiftship/logistics_commons as lc;

configurable string shipmentsApiUrl = "http://localhost:9090";
// An incoming-webhook URL (Slack, Teams or Google Chat) for the breach digest. Empty: log only.
configurable string alertWebhookUrl = "";

final http:Client shipmentsApi = check new (shipmentsApiUrl, retryConfig = {count: 3, interval: 2, backOffFactor: 2});

// Run on a schedule (hourly suits the SAME_DAY 12-hour promise). Each run flags open shipments
// that are past their promise and have not been flagged yet, then sends one digest of them.
public function main() returns error? {
    time:Utc now = time:utcNow();
    lc:Shipment[] open = check shipmentsApi->get("/shipments?breached=false");

    lc:Shipment[] newlyLate = [];
    foreach lc:Shipment s in open {
        if lc:isFinal(s.status) || time:utcDiffSeconds(now, check time:utcFromString(s.promisedBy)) <= 0d {
            continue;
        }
        lc:Shipment _ = check shipmentsApi->post(string `/shipments/${s.trackingId}/sla-breach`, ());
        newlyLate.push(s);
        log:printWarn("SLA breached", trackingId = s.trackingId, serviceLevel = s.serviceLevel,
                carrier = s.carrier, status = s.status, promisedBy = s.promisedBy, hoursLate = hoursLate(s, now));
    }

    lc:NetworkSummary summary = check shipmentsApi->get("/summary");
    log:printInfo("SLA watchdog run finished", checked = open.length(), newlyBreached = newlyLate.length(),
            totalBreached = summary.slaBreached, awaitingRedelivery = summary.awaitingRedelivery);

    if newlyLate.length() > 0 && alertWebhookUrl != "" {
        check sendDigest(newlyLate, summary, now);
    }
}

function hoursLate(lc:Shipment s, time:Utc now) returns decimal {
    time:Utc|error promised = time:utcFromString(s.promisedBy);
    return promised is error ? 0d : (time:utcDiffSeconds(now, promised) / 3600d).round(1);
}

function sendDigest(lc:Shipment[] late, lc:NetworkSummary summary, time:Utc now) returns error? {
    string[] lines = from lc:Shipment s in late
        select string `• ${s.trackingId} (${s.merchantRef}, ${s.serviceLevel} via ${s.carrier}) is ${s.status}, ${hoursLate(s, now)} h late`;
    string text = string `:rotating_light: ${late.length()} shipment(s) newly past their delivery promise` + "\n"
        + string:'join("\n", ...lines) + "\n"
        + string `Network: ${summary.total} shipments, ${summary.slaBreached} breached, ${summary.awaitingRedelivery} awaiting redelivery.`;

    http:Client webhook = check new (alertWebhookUrl);
    http:Response res = check webhook->post("", {text});
    if res.statusCode >= 300 {
        return error(string `alert webhook answered ${res.statusCode}`);
    }
}
