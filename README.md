# SwiftShip Logistics

A parcel-delivery company's integrations, as one Ballerina workspace. Merchants book parcels by
API or drop daily manifests on FTP; carriers stream scans over Kafka; an hourly job flags parcels
past their delivery promise; ops staff ask an operations agent, or their own AI client, over the
read-only Tracking MCP server; customers chat with a care agent that works only through the
customer-facing Customer Care MCP server, which checks ownership itself.

```
 merchants ──REST──┐                                     ┌── tracking_mcp (MCP, ops) ◄── operations_agent ◄── ops staff
 manifests ──FTP───┤                                     │                             ◄── their AI clients
   manifest_intake ┼──► shipments_api (system of record) ◄┼── customer_care_mcp (MCP) ◄── customer_care_agent ◄── customers
 carriers ──Kafka──┤                                     │
    carrier_events ┘                                     └── sla_watchdog (hourly automation) ──► Slack/Teams
```

## Packages and their integration type

| Package | Import as | What it does | Port |
| --- | --- | --- | --- |
| `logistics_commons` | — (library, don't import) | Shared types and business rules: pricing, carrier assignment, delivery promises, validation | — |
| `shipments_api` | **Integration as API** | Books shipments, records tracking events, SLA flags and redeliveries | 9090 |
| `carrier_events` | **Event Integration** (Kafka) | Consumes carrier scans from `carrier.scans`, maps carrier scan codes to statuses | — |
| `manifest_intake` | **File Integration** (FTP) | Books every row of a merchant manifest CSV; moves the file to `processed/` or `failed/` | — |
| `sla_watchdog` | **Automation** (schedule hourly) | Flags open shipments past their promise; posts a digest to a webhook | — |
| `tracking_mcp` | **MCP Server** | Read-only ops tools: track, list by status, SLA breaches, delivery exceptions, everything needing attention, summary | 9091 |
| `customer_care_mcp` | **MCP Server** | Customer tools that check the parcel's email on the server: find, history, redelivery | 9093 |
| `customer_care_agent` | **AI Agent** | Customer chat; uses only `customer_care_mcp`'s tools | 9092 |
| `operations_agent` | **AI Agent** | Staff chat about the network; uses `tracking_mcp`'s read-only tools | 9094 |

The console's workspace import lists every package with `Ballerina.toml` and defaults each to
*Integration as API*: set each type as above and leave `logistics_commons` out.

`shipments_api` keeps its data in memory and seeds five demo parcels at start-up (one already past
its EXPRESS promise, one with a failed delivery). Run it with one replica; a restart resets it.

## Configuration

Every integration except `shipments_api` takes `shipmentsApiUrl` (default `http://localhost:9090`):
on the platform, set it to the API's project URL.

| Package | Configurable | Required | Default |
| --- | --- | --- | --- |
| `shipments_api` | `port` | | `9090` |
| `carrier_events` | `bootstrapServers`, `topic`, `consumerGroup` | | `localhost:9092`, `carrier.scans`, `swiftship-carrier-events` |
| | `kafkaUsername`, `kafkaPassword` | for a managed broker (SASL/PLAIN over TLS) | empty = plaintext |
| `manifest_intake` | `ftpHost`, `ftpPort`, `ftpUsername` | | `localhost`, `21`, `swiftship` |
| | `ftpPassword` | **yes** (secret) | |
| | `incomingDir`, `processedDir`, `failedDir` | | `/manifests/incoming`, `/manifests/processed`, `/manifests/failed` |
| | `pollingIntervalSeconds` | | `30` |
| `sla_watchdog` | `alertWebhookUrl` | | empty = log only |
| `tracking_mcp` | `port` | | `9091` |
| `customer_care_mcp` | `port`, `shipmentsApiKey` | | `9093`, empty |
| `customer_care_agent` | `openAiApiKey` | **yes** (secret) | |
| | `customerCareMcpUrl`, `customerCareMcpKey` | | `http://localhost:9093/mcp`, empty |
| `operations_agent` | `openAiApiKey` | **yes** (secret) | |
| | `trackingMcpUrl`, `trackingMcpKey` | | `http://localhost:9091/mcp`, empty |

The three FTP folders must exist. Their paths are as the server shows them after login: on a
server that does not jail users in their home folder, give the full path (see the FTP example).

## Run locally

```bash
bal build                                   # from the workspace root: builds every package
cd shipments_api && bal run                 # terminal 1
cd sla_watchdog && bal run                  # flags SS10000003 as late
cd tracking_mcp && bal run                  # MCP at http://localhost:9091/mcp
cd customer_care_mcp && bal run             # MCP at http://localhost:9093/mcp
cd customer_care_agent && BAL_CONFIG_DATA='openAiApiKey="sk-..."' bal run
cd operations_agent && BAL_CONFIG_DATA='openAiApiKey="sk-..."' bal run
```

Each agent connects to its MCP server when it starts, so start the server first.

In the cloud an agent runs in a sandbox that reaches only public addresses, so a link to an MCP
server's internal URL does not work for it. Set the agent's MCP URL (`customerCareMcpUrl`,
`trackingMcpUrl`) to the server's gateway URL and its key (`customerCareMcpKey`,
`trackingMcpKey`, a secret) to an API key for it; the agent sends it as `X-API-Key` on every MCP
request.

Try the agents:

```bash
curl -s localhost:9092/customerCare/chat -H 'content-type: application/json' \
  -d '{"sessionId":"demo","message":"My parcel KITE-2002 was not delivered, email kasun@example.com. Can it come next Tuesday?"}'
```

```bash
curl -s localhost:9094/operations/chat -H 'content-type: application/json' \
  -d '{"sessionId":"ops","message":"Which parcels need attention today?"}'
```

### Kafka and FTP

#### Kafka

```bash
docker run -d --name kafka -p 9092:9092 apache/kafka:3.9.0
docker exec kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:9092 --create --topic carrier.scans
cd carrier_events && bal run
echo '{"carrierCode":"GLOBAL-PARCEL","trackingId":"SS10000003","scanCode":"OFD","facility":"London Heathrow depot","scannedAt":"2026-11-28T06:00:00Z"}' \
  | docker exec -i kafka /opt/kafka/bin/kafka-console-producer.sh --bootstrap-server localhost:9092 --topic carrier.scans
```

A managed broker takes SASL over TLS. Set these in `carrier_events/Config.toml`, or as the
integration's configurables:

| Configurable | Confluent Cloud | Aiven | Redpanda Serverless |
| --- | --- | --- | --- |
| `bootstrapServers` | bootstrap server | host and SASL port | bootstrap server |
| `kafkaUsername` / `kafkaPassword` | API key / secret | `avnadmin` / password | SCRAM user / password |
| `kafkaSaslMechanism` | `PLAIN` (default) | `SCRAM-SHA-256` | `SCRAM-SHA-256` |
| `kafkaCaCert` | leave empty | contents of `ca.pem` | leave empty |

Aiven needs SASL turned on (`kafka_authentication_methods.sasl` in the service's advanced
configuration), which opens a separate SASL port. `kafkaCaCert` takes the PEM either on several
lines or on one line with `\n` between them.

Scan codes: `PU`/`PKP` picked up, `AF`/`DF`/`ARR` in transit, `OD`/`OFD` out for delivery,
`DL`/`POD` delivered, `NA`/`DMG` exception, `RTS` returned. Unknown codes are logged and skipped.

#### FTP

```bash
docker run -d --name ftp -p 21:21 -p 21000-21010:21000-21010 \
  -e USERS="swiftship|swiftship" -e ADDRESS=localhost delfer/alpine-ftp-server
curl -s ftp://swiftship:swiftship@localhost/ -Q "MKD manifests" -Q "MKD manifests/incoming" -Q "MKD manifests/processed" -Q "MKD manifests/failed"
```

This image does not jail users, so the folders sit under the user's home, `/ftp/swiftship`.
Put this in `manifest_intake/Config.toml`:

```toml
ftpPassword = "swiftship"
incomingDir = "/ftp/swiftship/manifests/incoming"
processedDir = "/ftp/swiftship/manifests/processed"
failedDir = "/ftp/swiftship/manifests/failed"
pollingIntervalSeconds = 5
```

```bash
cd manifest_intake && bal run
curl -T samples/luma-manifest-2026-11-28.csv ftp://swiftship:swiftship@localhost/manifests/incoming/
```

The sample manifest books four parcels and rejects three rows on purpose (bad email, 45 kg,
unknown service level), then moves to `processed/` under a timestamped name such as
`20261129T045342364Z-luma-manifest-2026-11-28.csv`, so a file sent again under the same name is
archived beside the first one. Uploading it again books nothing new: merchant references are unique.
A file where no row can be booked moves to `failed/` the same way.

For SFTP, set `ftpProtocol = "SFTP"` and `ftpPort = 22`. A server that jails each user in their
home folder, such as `atmoz/sftp`, shows the folders as `/manifests/...`:

```bash
docker run -d --name sftp -p 2222:22 atmoz/sftp \
  swiftship:swiftship:1001::manifests/incoming,manifests/processed,manifests/failed
```

```toml
ftpProtocol = "SFTP"
ftpPort = 2222
ftpPassword = "swiftship"
incomingDir = "/manifests/incoming"
processedDir = "/manifests/processed"
failedDir = "/manifests/failed"
```
