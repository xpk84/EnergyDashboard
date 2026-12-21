# 0.5.0 RAM handoff protocol

## Transport

- Path: `<agent directory>/.ed-handoff.sock`.
- `AF_UNIX`, `SOCK_STREAM`, owned by the current UID, permission bits exactly `0600`.
- Keep the same socket inode bound for the complete migration. The importer validates the path before and after each connect and verifies the peer with `getpeereid`.
- One connection carries one request and one response, matching `Dashboard.LiveFeed`. Paging therefore uses a new connection for every page.
- Connect, send, and receive are bounded to one second each.
- Frame: 4-byte unsigned big-endian payload length followed by a binary property-list payload.
- Maximum request payload: 1 KiB. Maximum response payload: 2 MiB.

## Paging

The request is wire-compatible with `TelemetryPageRequest`:

```text
generation: UInt64?     # nil on the first request
afterSequence: UInt64?  # nil on the first request
limit: UInt16           # always 256
```

The response is wire-compatible with `TelemetryPageResponse`:

```text
generation: UInt64
reset: Bool
samples: [TelemetryWireSequencedSample]
hasMore: Bool
agentVersion: String?    # optional
```

First response requirements:

- `reset == true`.
- The first sequence is nonzero. If the 0.4 snapshot starts at sequence `0`, the relay must add one constant offset to every sequence; otherwise keep the original sequence values.

Continuation response requirements:

- `generation` is unchanged.
- `reset == false`.
- The request uses the source generation and the last accepted sequence.
- The next sequence is exactly the previous sequence plus one.

If `hasMore == true`, the page must contain at least one sample. The importer continues until `hasMore == false`; it never accepts more samples than the destination buffer capacity (8,640 by default).

## Data validation

The relay must preserve every retained wire field, including the complete TOP CPU/RAM union. The importer rejects the whole migration atomically if any page has:

- zero, repeated, skipped, reversed, or `UInt64.max` sequences;
- a changed generation or invalid reset flag;
- non-increasing/zero continuous timestamps, a timestamp later than `now`, or a history span beyond the destination window;
- zero wall timestamps, unsupported supplies, non-finite numeric values, or inconsistent non-missing power state;
- more than 60 processes per sample, duplicate process identities, invalid PIDs/start identities, names over 48 UTF-8 bytes, or more than 4,096 distinct retained names;
- more than 256 samples in a page, an endless empty continuation, or total history above destination capacity.

No received telemetry is installed until every page validates. On error the preexisting buffer is unchanged.

## Startup order

Use one continuous-time value for import and runtime baseline reset:

```swift
let migrationNow = continuousNanosecondsNow()
let liveSampler = ProcessSampler.live()
let liveBuffer = LiveTelemetryBuffer(generation: UInt64.random(in: .min ... .max))
try liveBuffer.restoreFromHandoff(in: directory, now: migrationNow)
let liveRuntime = LiveRuntime(buffer: liveBuffer, processSample: liveSampler.sample)
liveRuntime.start(migrationNow)
```

`restoreFromHandoff` preserves source sequences when valid, assigns a new local generation, and carries `migrationNow - lastImportedContinuousTime` into the first fresh sample's gap exactly once. `LiveRuntime.start(migrationNow)` performs the required fresh process CPU baseline.

The relay may close and unlink the handoff socket after sending the final `hasMore == false` response. If the socket path is absent, restore is a no-op.
