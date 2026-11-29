import ballerina/ftp;
import ballerina/http;
import ballerina/log;
import ballerina/time;

import swiftship/logistics_commons as lc;

configurable string shipmentsApiUrl = "http://localhost:9090";
// FTP, FTPS or SFTP (any case). SFTP usually listens on port 22.
configurable string ftpProtocol = "FTP";
configurable string ftpHost = "localhost";
configurable int ftpPort = 21;
configurable string ftpUsername = "swiftship";
configurable string ftpPassword = ?;
configurable decimal pollingIntervalSeconds = 30;

// Merchants drop manifests in `incomingDir`; each file is moved to `processedDir` or, when no row
// could be booked, to `failedDir`, so a file is never read twice. Paths are as the FTP server shows
// them after login: a server that does not jail users in their home needs the full path.
configurable string incomingDir = "/manifests/incoming";
configurable string processedDir = "/manifests/processed";
configurable string failedDir = "/manifests/failed";

// One row of a merchant's daily manifest CSV (see samples/).
type ManifestRow record {
    string merchant_ref;
    string customer_name;
    string customer_email;
    string address_line1;
    string city;
    string postal_code;
    string country;
    decimal weight_kg;
    string service_level;
};

type IntakeResult record {|
    int booked = 0;
    int duplicates = 0;
    string[] rejected = [];
|};

final ftp:Protocol protocol = check toProtocol(ftpProtocol);

function toProtocol(string name) returns ftp:Protocol|error {
    match name.trim().toLowerAscii() {
        "ftp" => {
            return ftp:FTP;
        }
        "ftps" => {
            return ftp:FTPS;
        }
        "sftp" => {
            return ftp:SFTP;
        }
    }
    return error(string `ftpProtocol must be FTP, FTPS or SFTP, not '${name}'`);
}

final http:Client shipmentsApi = check new (shipmentsApiUrl, retryConfig = {count: 3, interval: 2, backOffFactor: 2});

listener ftp:Listener manifestDrop = new ({
    protocol,
    host: ftpHost,
    port: ftpPort,
    auth: {credentials: {username: ftpUsername, password: ftpPassword}},
    pollingInterval: pollingIntervalSeconds
});

@ftp:ServiceConfig {
    path: incomingDir,
    fileNamePattern: "(?i).*\\.csv"
}
service on manifestDrop {

    // A file whose rows could not be read as CSV never reaches onFileCsv; the listener moves it.
    @ftp:FunctionConfig {
        afterError: {moveTo: failedDir}
    }
    remote function onFileCsv(ManifestRow[] rows, ftp:FileInfo fileInfo, ftp:Caller caller) returns error? {
        error? outcome = intake(rows, fileInfo);
        if outcome is error {
            log:printError("Manifest failed", outcome, file = fileInfo.name);
        }
        // Merchants re-send manifests under the same name, so each one is archived under a name of
        // its own. A move onto an existing name fails and would leave the file to be read again on
        // every poll.
        string archived = string `${outcome is error ? failedDir : processedDir}/${archiveName(fileInfo.name)}`;
        // fileInfo.path is a URI with the credentials in it; move takes paths on the server.
        check caller->move(string `${incomingDir}/${fileInfo.name}`, archived);
        log:printInfo("Manifest archived", file = fileInfo.name, archivedAs = archived);
    }
}

function intake(ManifestRow[] rows, ftp:FileInfo fileInfo) returns error? {
    log:printInfo("Manifest received", file = fileInfo.name, rows = rows.length());
    IntakeResult result = {};
    foreach int i in 0 ..< rows.length() {
        // Row numbers count the header as row 1, matching what the merchant sees in a spreadsheet.
        string? problem = check bookRow(rows[i], result);
        if problem is string {
            result.rejected.push(string `row ${i + 2} (${rows[i].merchant_ref}): ${problem}`);
        }
    }
    log:printInfo("Manifest processed", file = fileInfo.name, booked = result.booked,
            duplicates = result.duplicates, rejected = result.rejected.length());
    foreach string rejection in result.rejected {
        log:printWarn("Manifest row rejected", file = fileInfo.name, detail = rejection);
    }
    if rows.length() > 0 && result.booked == 0 && result.duplicates == 0 {
        return error(string `no row of ${fileInfo.name} could be booked`);
    }
}

// 20261129T042603123Z-luma.csv: sorts by arrival and stays unique for files arriving a millisecond
// or more apart.
function archiveName(string fileName) returns string {
    time:Civil t = time:utcToCivil(time:utcNow(3));
    decimal seconds = t.second ?: 0d;
    int millis = <int>((seconds * 1000d).floor());
    return string `${t.year}${pad(t.month, 2)}${pad(t.day, 2)}T${pad(t.hour, 2)}${pad(t.minute, 2)}${pad(millis, 5)}Z-${fileName}`;
}

function pad(int n, int width) returns string {
    string s = n.toString();
    while s.length() < width {
        s = "0" + s;
    }
    return s;
}

# Books one manifest row.
#
# + row - The CSV row
# + result - Running totals for the file
# + return - Why the row was rejected, nil when it was booked or already booked, or an error when
# the shipments API cannot be reached
function bookRow(ManifestRow row, IntakeResult result) returns string?|error {
    lc:ServiceLevel|error level = row.service_level.trim().toUpperAscii().ensureType();
    if level is error {
        return string `unknown service level '${row.service_level}'`;
    }
    lc:ShipmentRequest req = {
        merchantRef: row.merchant_ref.trim(),
        customerName: row.customer_name.trim(),
        customerEmail: row.customer_email.trim(),
        destination: {
            line1: row.address_line1.trim(),
            city: row.city.trim(),
            postalCode: row.postal_code.trim(),
            country: row.country.trim().toUpperAscii()
        },
        weightKg: row.weight_kg,
        serviceLevel: level
    };
    http:Response res = check shipmentsApi->post("/shipments", req);
    match res.statusCode {
        201 => {
            result.booked += 1;
            lc:Shipment shipment = check (check res.getJsonPayload()).fromJsonWithType();
            log:printInfo("Shipment booked", merchantRef = req.merchantRef, trackingId = shipment.trackingId);
        }
        409 => {
            // A merchant re-uploading a manifest must not double-book its parcels.
            result.duplicates += 1;
        }
        400 => {
            lc:ErrorBody body = check (check res.getJsonPayload()).fromJsonWithType();
            return body.message;
        }
        _ => {
            return error(string `shipments API answered ${res.statusCode}: ${check res.getTextPayload()}`);
        }
    }
    return ();
}
