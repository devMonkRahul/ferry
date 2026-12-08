# Ferry 2 architecture

Ferry 2 rebuilds Ferry 1 (`../server.py` and `../static/index.html`) as a native Flutter app for Android, iOS, Windows, macOS and Linux.

## What changed from Ferry 1

| | Ferry 1 | Ferry 2 |
|---|---|---|
| Topology | The laptop ran the only server; phones used a browser | Every device runs the same app and is both server and client |
| Pairs | Phone ↔ laptop | Any ↔ any: phone ↔ PC, phone ↔ phone, PC ↔ PC |
| Finding devices | Scan a QR code or type an IP address and code | Automatic: mDNS plus UDP beacons, gateway probe and subnet sweep |
| Connecting | The phone reconnected while its page was open | Paired devices connect, reconnect and resume by themselves; work queued for an offline device goes out when it returns |
| Pairing | 6-digit code typed on the phone | Both screens show the same code; both people confirm once |
| Transport | Plain HTTP over the hotspot's Wi-Fi encryption | TLS 1.3 with identities pinned by Ed25519 key |
| Integrity | Byte counts | SHA-256 per file, checked before a file counts as delivered |
| State | `state.json` | SQLite (Drift); keys in platform secure storage |

## Kept from Ferry 1

- Files and notes in both directions
- Works offline over a phone hotspot or any LAN
- Resumable chunked transfers, with pause, resume and cancel
- Automatic retry after connection loss
- "Saved on X" delivery receipts
- Live speed and ETA
- The ferry lane animation, chat-style slips and v1's palette and fonts
- Image previews
- Drag and drop on desktop, including whole folders
- Open and Show in folder, with programs from other devices revealed rather than launched
- Rename this device
- Forget a paired device
- Clear history, without deleting saved files
- Collision-safe naming: `name (1).ext`
- Free-space check before accepting files
- Sanitized file names

## Layers

```text
lib/
├── main.dart                      wiring: DB, key store, discovery, node, ProviderScope
├── app/                           MaterialApp.router, GoRouter, theme, Riverpod providers
├── features/                      UI only; talks to FerryNode via providers
│   ├── home/                      device list (sidebar on wide screens), help, manual connect
│   ├── conversation/              lane (ferries), feed (slips), composer, drag & drop
│   ├── pairing/                   pairing and incoming-offer dialogs, toasts, wakelock
│   ├── settings/  history/  common/
├── node/ferry_node.dart           application layer: listener, sessions, auto-connect,
│                                  pairing, notes, profile, settings
├── transfer_engine/               TransferManager (send queue, receive, resume, integrity),
│                                  data lanes (lanes.dart), hashing worker, file-name safety
├── networking/
│   ├── protocol/                  framing, ByteReader (backpressure), FrameWriter, messages
│   ├── connection/session.dart    TLS + mutual identity handshake, read loop, keepalive
│   ├── tls/                       SecurityContext setup (TLS 1.3 minimum)
│   └── discovery/                 DiscoveryService, beacons, mDNS (Bonsoir), network heuristics
├── security/                      DeviceIdentity (Ed25519 + TLS cert), pairing math
├── data/database/                 Drift schema, migrations and queries
├── domain/models.dart             SendSource, FileProgress, NodeEvent
└── platform/                      secure key store, device profile, storage folders,
                                   free space, open/reveal, Android network glue
```

Everything under `node/`, `transfer_engine/`, `networking/` (except `mdns_discovery.dart`), `security/` and `data/` is plain Dart with no Flutter imports. The same code runs in the app and in the tests, which start real nodes over loopback.

## Runtime picture

```text
              ┌──────────── FerryNode ────────────┐
discovery ──▶ │ NearbyRegistry ─▶ auto-connect    │
 (mDNS,       │        │                          │
  beacons)    │        ▼                          │
              │ PeerSession (TLS 1.3, Ed25519) ◀─▶ │ ◀── SecureServerSocket (inbound)
              │        │  read loop               │
              │        ▼                          │
              │ pairing / notes / profile         │
              │ TransferManager ─▶ Drift (SQLite) │
              └────────────│──────────────────────┘
                     events, peers, progress streams
                           ▼
                   Riverpod providers ─▶ widgets
```

### Connection management (no manual steps)

1. Every discovery service feeds `NearbyRegistry`. Sightings are merged by device id and expire after 16 s. An inbound connection also registers the peer's advertised port, so it can be dialed back later.
2. Every 2 s, `_autoConnect` dials each nearby **paired** device that has no session:
   - It tries up to 4 endpoints (address and port), freshest first. A device that restarts on a new port shows up as a new endpoint, and an old one (say, still cached by mDNS) ages out instead of replacing it.
   - Failures back off: 2, 4, 8, 15, then 30 s. A session we dialed that the peer drops within 10 s also counts as a failure, so a peer that refuses us is not redialed in a tight loop.
   - The backoff resets when a session that lasted 10 s or more drops, and when the device shows up at a new endpoint (it came back, or moved).
   - The device with the larger id waits 4 s first, so usually only one side dials.
   - Broadcast and mDNS stop at routers. So a paired device also gets dialed, with the same backoff, at the last 4 addresses where a session with it came up (`devices.addresses`), even when discovery cannot see it. For example, a desktop on one router's LAN (`192.168.1.x`) and a phone on another router's Wi-Fi (`192.168.3.x`), both under one parent router. These background dials do not show as "Connecting…". Beacons also go to those addresses, and their `/24` is swept, so the device shows as nearby and is found again if its address changed. The first time, such devices need **Connect with a code** once (protocol section 4.1): one device shows a one-time code, the other types it, dials the addresses in it, and they pair without comparing numbers. If that direction can't dial (NAT, an inbound firewall), the code is typed the other way round. The same dialog also takes a plain address.
   - A **Connect** button on a paired device that is not connected dials it at once, ignoring the backoff. If that fails, it offers to enter an address, filled in with where the device was last reached.
   - A new session replaces an older one with the same device: the older one must be dead, since the peer would not have dialed otherwise. Only two sessions that came up within 5 s of each other are a simultaneous dial; then the one dialed by the smaller id survives.
   - Keepalive: ping every 5 s; a session silent for 20 s is closed. So a peer that vanished without closing is noticed quickly even when it does not come back.
3. When a session becomes paired, the send queue for that device restarts and pending notes are flushed.
4. When a session drops:
   - Waiting operations fail fast.
   - The receiver checkpoints its partial files and keeps their hash state in memory, so a short blip does not mean re-hashing gigabytes.
   - The next session resumes from the receiver's offset.
5. On Android, a network callback, and on every platform a return to the foreground, triggers an immediate new round of discovery and clears every backoff.

### Transfer engine

- Each device has one sequential send loop.
  - A paused file lets the next file go first, as in v1.
  - Transfers queued for an offline device wait in the database.
- Files of 8 MiB and more travel on parallel **data lanes** when both devices support them (`transfer_engine/lanes.dart`, protocol section 5.1):
  - 3 extra TLS connections per file by default, each owned by a worker isolate that does its TLS, its file reads or writes, and its fsyncs. The UI isolate only gets progress messages.
  - This matters because Dart's TLS needs a round trip to the IO thread for every 8 KiB. On loopback on a laptop, one connection on a busy isolate manages about 45 MB/s; a worker isolate, about 85 MB/s. Several lanes also spread the work over several cores.
  - If lanes cannot connect (for example a firewall that only allows Ferry's main port), the file falls back to the session within seconds, and later files on that connection go straight to the session.
- Both paths are pipelined:
  - The sender reads the next chunk while the current one is on the wire.
  - The receiver keeps reading while the disk catches up, at most two chunks behind.
  - Hashing never holds up the network. The sender hashes the source file on a worker. The receiver hashes the partial file, reading it back behind the writes. A resumed file's existing bytes are hashed in the background, so resuming a big file does not stall the session.
- Memory stays bounded:
  - on the session: about two 1 MiB chunks per direction per peer, plus a 256 KiB socket read-ahead
  - per lane: two lane chunks (1 MiB) and a 1 MiB read-ahead
  - hashing reads files in 1 MiB blocks
- The test suite streams a 512 MiB file over 4 lanes with both ends in one process, and peak RSS grows by well under 160 MiB.
- On Android, a low-latency Wi-Fi lock is held while bytes move (with the screen kept on), so Wi-Fi power saving does not throttle the transfer.
- Live progress (bytes and a 4-second rate window) lives in memory and is pushed to the UI 5 times a second. The database is updated only at checkpoints and status changes.

## Data

- **SQLite via Drift** (`ferry.sqlite` in the app support folder):
  - `devices`, `transfers`, `transfer_files`: the schema from the spec, plus `position`, `relative_dir`, `source_path`, `source_modified`, `error` and `created_at`.
  - `notes`, `settings`.
  - Foreign keys are on, indexes are on `transfers(created_at)` and `transfer_files(transfer_id)`, and sizes and offsets are 64-bit.
- **IP addresses are stored only for paired devices:** the last 4 addresses where a session with each came up (`devices.addresses`, added in schema version 2). Without them, devices on networks that discovery cannot cross would never reconnect. Forgetting or unpairing a device erases its addresses.
- **Secure storage** holds the Ed25519 seed and the TLS certificate and key. Where Linux has no Secret Service (headless systems, minimal window managers), the keys go to an owner-only file instead, and Settings shows a warning.

## Dependencies

All were checked on pub.dev for 5-platform support on 2026-11-26.

| Package | Use | Platforms |
|---|---|---|
| flutter_riverpod 3.5, go_router 18.1 | state, navigation | all |
| material_ui 1.11 | Material widgets (`package:flutter/material.dart` is deprecated as of Flutter 3.47) | all |
| drift 2.35, drift_flutter 0.3, sqlite3 3.9 | database; SQLite is bundled by build hooks | all |
| flutter_secure_storage 11.2 | device keys | all (Linux needs libsecret) |
| bonsoir 7.1 | mDNS / DNS-SD | all (Linux needs avahi-daemon) |
| cryptography 2.9 | Ed25519 | all (pure Dart) |
| basic_utils 5.8 | self-signed ECDSA certificate | all (pure Dart) |
| crypto 3.0 | SHA-256 | all |
| file_picker 13.4 | pick files and folders | all |
| desktop_drop 0.8 | drag and drop | desktop (0.9 conflicts with file_picker 13) |
| open_filex 5.0 | open received files | Android, iOS (desktop uses `explorer`, `open` and `xdg-open` directly) |
| device_info_plus 13.3 | default device name | all |
| wakelock_plus 1.8 | keep phones awake during transfers | all |

**Not used, on purpose:** Rust or FFI, WebRTC, any backend or cloud service, Freezed (protocol messages are untrusted input and are parsed by hand-written validators in `networking/protocol/messages.dart`).

## Known limitations

- **Background operation.** Mobile OSes suspend apps in the background. Transfers continue while Ferry is in front; the screen stays on during a transfer on phones. After returning, transfers resume automatically. There is no foreground service on Android and no background session on iOS yet.
- **Android picked files** are `content://` URIs with no seekable path, so Ferry streams a copy into its cache before sending (bounded memory, but extra time and space for very large files). Copies are deleted when they are no longer needed.
- **Hotspot client isolation.** Some phones and guest networks block device-to-device traffic entirely. Nothing in software can fix that; USB tethering or another network is the workaround.
- **Windows firewall.** The first run asks to allow Ferry. If inbound is blocked, the other device cannot dial in, but this device can still dial out. Pairing works when started from the Windows side. Data lanes listen on extra ports chosen at random. The usual per-app firewall rule covers them; a rule that only opens one port does not, and then big files go over the session at a lower speed.
- **Hashing speed.** SHA-256 is pure Dart, about 100 MB/s per core on a laptop and less on phones. It runs alongside the transfer, but on a link faster than that, the receiver finishes hashing a moment after the last byte arrives.
- **No browser fallback.** Ferry 1 let a phone without the app use a browser. A browser cannot discover devices or receive connections, so phone-to-phone requires the app. A compatibility mode that serves v1's web page from desktop builds would be a later addition.
- **QR pairing** is not implemented. Automatic discovery plus numeric comparison replaced it. **Connect with a code** (a typed one-time code, or an address) is the fallback.
- **Two networks that can't dial each other at all** (each behind its own NAT, or AP isolation) can't be joined by a code either; that would need a relay server, which Ferry doesn't have. Use a phone hotspot or a VPN such as Tailscale.
