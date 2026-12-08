# Ferry wire protocol, version 1

Ferry devices talk to each other over one TLS 1.3 connection per pair of devices, the session. Either device may dial. Once the session is up, both sides can send files and notes at the same time. The bytes of big files may travel on extra TLS connections, the data lanes (section 5.1).

All integers are big-endian (network byte order). Every size is checked against a hard limit before memory is allocated for it.

## 1. Discovery

Discovery is best-effort. Being seen does not mean being reachable: a connection attempt decides that.

### mDNS / DNS-SD

- Service type: `_ferry._tcp.local.`
- Instance name: `<device name> · <first 4 chars of device id>`
- Port: the device's TLS listening port
- TXT record: `v` (protocol version), `id` (device id), `name`, `kind` (`phone`, `tablet` or `computer`), `plat` (`android`, `ios`, `windows`, `macos`, `linux` or `other`)

### UDP beacon (port 48765)

```json
{"ferry":1,"id":"<24 hex>","name":"Pixel 7","kind":"phone","plat":"android","port":48765}
```

- A beacon is at most 1 KiB. Anything malformed is ignored.
- A reply beacon adds `"r":1`. A device answers each beacon it hears with a unicast reply to the sender's address and port, at most once every 2 s per sender. This makes one-way reachability enough for both sides to discover each other.
- Beacons are sent every 3 s to:
  - `255.255.255.255`
  - each local network's `/24` broadcast address (plus `.15` on iPhone hotspots, which are `172.20.10.0/28`)
  - the likely hotspot host (`.1` of each local network)
  - the default gateways from the OS routing table (desktop only)
  - the addresses where paired devices were last reached (unicast, so this also works where broadcast is not allowed)
- Every 20 s, a unicast sweep of the local `/24` covers networks that filter broadcast. It also covers the `/24` of each remembered address that is private and not a local network (at most 4), so a paired device behind another router is found again even if its address changed.
- Advertised data is never sensitive: an opaque id, the name the user chose, the device kind, and the TCP port.
- With **Visible to nearby devices** off, a device sends no beacons and no mDNS. It still answers beacons from devices it is paired with, so they can find it again after a restart. (The id in a beacon is not authenticated, so a stranger who copies a paired device's id learns the hidden device's name and port. It still cannot connect without pairing.)

The device id is the first 24 hex characters of SHA-256(Ed25519 public key). An id therefore cannot be paired with a different key.

## 2. Framing

```text
Control frame: 0x01 | length u32 | UTF-8 JSON object (length ≤ 256 KiB)
Data frame:    0x02 | idLen u16 | fileId (1–64 bytes, [A-Za-z0-9_-]) |
               chunkIndex u64 | offset u64 | payloadLen u32 | payload (≤ 8 MiB)
```

- The sender uses 1 MiB chunks by default.
- A frame with an unknown type, an oversized length, a malformed id, or invalid JSON closes the session, with an `error` message where possible.
- TCP is a byte stream, so readers never assume that one read is one frame.
- Backpressure:
  - The reader pauses the socket whenever it is not asking for bytes.
  - Data frames are written to disk in order. The reader keeps reading while the disk catches up, with at most two chunks waiting for the disk.
  - The writer serializes frames and waits for each flush. The sender reads the next chunk from its disk while the current one is being sent.

## 3. Session handshake

The TLS server presents a self-signed ECDSA P-256 certificate. The client accepts any certificate at the TLS layer, then binds the session to identities as follows:

```text
C → S  hello      {versions:[1], deviceId, key, nonce, name, kind, platform, app, port, lanes?}
S → C  hello_ack  {version, deviceId, key, nonce, name, kind, platform, app, port, lanes?, sig}
C → S  auth       {sig, trusted}
S → C  auth_ok    {trusted}
```

- `key` is the Ed25519 public key (32 bytes, base64). `nonce` is 32 random bytes.
- `lanes` is how many data lanes the device can run (section 5.1). Absent means none: file data then stays on the session.
- `sig` is an Ed25519 signature over the transcript:
  `"ferry/1 server"` (or `"ferry/1 client"`) ‖ SHA-256(server certificate DER) ‖ client key ‖ server key ‖ client nonce ‖ server nonce.
- Because the certificate hash is inside both signatures, a man-in-the-middle that terminates TLS with its own certificate cannot produce valid signatures. A signature also cannot be replayed on another connection.
- Each side rejects the handshake when:
  - `deviceId` is not derived from `key`
  - the peer is itself
  - the device that answers is not the one it meant to dial (pinned id)
  - a signature does not verify
- `trusted` says whether the sender of that message trusts the peer. A session is **paired** only if both sides trust each other. If only one side does, that side drops its trust and the UI offers to pair again.
- Before pairing, only these messages are accepted: `pairing_*`, `unpair`, `profile`, `ping`, `pong`, `error`, `bye`. Anything else, including any data frame, closes the session.

## 4. Pairing: numeric comparison with commitment

```text
I → R  pairing_request
R → I  pairing_commit   {commit = SHA-256("ferry/1 pairing-commit" ‖ nR ‖ keyR ‖ keyI)}
I → R  pairing_nonce    {nonce: nI}
R → I  pairing_reveal   {nonce: nR}        I checks the commitment
       both show code = SHA-256("ferry/1 pairing-sas" ‖ certHash ‖ keyI ‖ keyR ‖ nI ‖ nR)[0..4] mod 10^6
each → pairing_response {accepted}         sent after its own user confirms
```

- Trust is stored only when **both** users have confirmed that the codes match.
- R commits to its nonce before it sees nI, so a man-in-the-middle gets one guess in a million per attempt and cannot search for colliding codes.
- Limits:
  - 5 pairing requests per device per 10 minutes
  - 2-minute timeout
  - at most 8 unpaired sessions at a time, each closed after 3 minutes without a pairing in progress
- `unpair` tells the peer that this device no longer trusts it. The peer then drops its trust too.

### 4.1 Pairing with a code

For devices that discovery cannot see: another router's network, Wi-Fi that drops broadcast, a subnet bigger than `/24`. The host H shows a one-time code; the joiner J types it, dials the addresses in it, and both prove they know its secret. No numbers to compare.

The code (`security/join_code.dart`) is Crockford base32 in groups of 4, most significant bit first:

```text
count-1 (2) | per address: tag (2) + host bits | custom port (1) [+ port (16)] | secret (55) | check (4) | zero padding
tag 0: 192.168.0.0/16 (16 bits)   tag 1: 10.0.0.0/8 (24)   tag 2: 172.16.0.0/12 (20)   tag 3: any IPv4 (32)
```

- 1 to 4 IPv4 addresses (the app puts in up to 3: private addresses on real adapters, not VM, container or VPN ones). The port is 48765 unless the flag is set.
- 16 characters for one `192.168.x.y` address on the default port.
- `check` is the first 4 bits of SHA-256(bit count ‖ payload), so 15 in 16 typos are caught before anything is dialed. Decoding ignores case, spaces and dashes, and reads `O` as `0` and `I`/`L` as `1`.

After the usual session handshake (section 3; J does not pin a device id):

```text
J → H  pairing_code_request {nonce: nJ}
H → J  pairing_code_proof   {nonce: nH, mac: P("host")}
     | pairing_response     {accepted:false, reason: no_code | rate_limited}
J → H  pairing_code_proof   {mac: P("joiner")}            only if H's mac checks out
H → J  pairing_response     {accepted:true} | {accepted:false, reason: bad_code | no_code}
P(role) = HMAC-SHA256(secret, "ferry/1 code " ‖ role ‖ certHash ‖ keyJ ‖ keyH ‖ nJ ‖ nH)
```

- Each proof covers the certificate hash and both identity keys, so a machine-in-the-middle, with its own keys and certificate on each side, cannot relay one.
- H proves first, so a device that answers at the wrong address learns nothing from J.
- The secret is 55 bits. Cracking it offline from a captured proof would take weeks on a GPU, against a 2-minute pairing timeout.
- A code works once, for 10 minutes, for at most 3 attempts (requests that got a proof), and only while it is on H's screen.
- Trust is stored when H has checked J's proof (H) and when H's `accepted` arrives (J).
- Versions without code pairing reject `pairing_code_request` as an unknown type; J then says the other device needs a newer Ferry.
- Dialing works in one direction only behind NAT or an inbound firewall. If J cannot reach H, J's user types J's code on H instead.

## 5. Files

```text
S → R  transfer_request {transferId, totalBytes, files:[{fileId, name, size, mime?, path?:[dir,...]}]}
R → S  transfer_accept  {transferId, done:[fileId], cancelled:[fileId]}
     | transfer_reject  {transferId, reason: declined|no_space|invalid|cancelled}
for each unfinished file, in order:
S → R  file_start   {transferId, fileId}
R → S  file_ready   {transferId, fileId, offset, done?}   ← receiver is authoritative
     | file_result  {ok:false, reason}                    (cancelled, unknown, ...)
S → R  data frames from offset (chunkIndex = offset / chunkSize)
R → S  chunk_ack    {fileId, offset}                      after each durable checkpoint
S → R  file_complete {transferId, fileId, sha256}
R → S  file_result  {transferId, fileId, ok, name? | reason}
either pause / resume {transferId, fileId}      (sender-driven; informs the receiver UI)
either cancel {transferId, fileId?, reason?}
```

### 5.1 Data lanes

Dart's TLS moves data through 8 KiB buffers, with a round trip to the IO thread for each one, so a single connection driven from the UI isolate carries far less than Wi-Fi can. Files of 8 MiB and more therefore travel on extra TLS connections (3 by default, at most 8). Each lane is driven by its own worker isolate, which also reads or writes its part of the file.

```text
after file_ready {offset}, when both devices advertised lanes:
S → R  lane_offer   {transferId, fileId, lanesId, offset, lanes: n, chunk, token?, ports?}
R → S  lane_accept  {transferId, fileId, token?, ports?}
     | lane_decline {transferId, fileId}
the session's dialer opens n lanes to the other device's lane ports:
       lane_hello   {token, fileId, lane: k}     first frame on lane k
S → R  data frames for chunks k, k+n, k+2n, ... (counted from offset)
R → S  lane_end                                  on the lane, once its chunks are on disk
then file_complete / file_result on the session, as usual
either lane_abort {transferId, fileId, lanesId}  "my lanes for this file failed; stop yours"
```

- The device that **dialed the session** dials the lanes, whichever way the file goes, so lanes work wherever the session works. The device that accepted the session listens: it puts a fresh 32-byte `token` and its lane `ports` in its message (`lane_offer` if it is the sender, `lane_accept` if it is the receiver).
- The dialer pins each lane's TLS certificate to the session's: its SHA-256 must equal the certificate hash that the session handshake signed. A lane therefore reaches the same device as the session.
- The listener admits a connection only with a valid `token` for that file and lane. The token travelled over the authenticated session, so only the paired device can present it. Each token is good for one connection per lane.
- Receivers check that every chunk is the one expected on that lane: offset, length and file id.
- Each receiving lane fsyncs at least every 32 MiB or 2 s and then reports how many of its chunks are durable. The resume offset is the end of the contiguous run of durable chunks from `offset`.
- If a lane fails, both sides stop all lanes for that file. The sender sends `file_start` again, and the receiver answers with the end of the contiguous run of chunks it wrote. After a second lane failure, or if lanes could not connect at all, the rest goes over the session. On that connection, later files skip lanes from the start.
- `lane_offer` is sent only to a device that advertised `lanes` in its handshake, so older versions never see these messages.

### Validation on the receiver

- Ids must match `[A-Za-z0-9_-]{1,64}`.
- At most 10,000 files, each at most 16 TiB.
- Names are reduced to their last path component and sanitized: no separators, control characters, Windows-reserved names or characters, or trailing dots or spaces.
- A folder `path` containing `..`, a separator or a drive letter rejects the whole offer.
- The final path is resolved inside the receive folder and checked again.
- The sender never chooses where files are written.
- Existing files are never overwritten: `name (1).ext`, `name (2).ext`, and so on.
- When the free space is known, an offer that would leave less than 64 MiB free is rejected up front. Running out of space during a write is caught, and the partial file is removed.

### Resume

- The receiver writes each file to `<receive folder>/.ferry-partial/<fileId>.part`.
- Durability policy: at least every 32 MiB or 2 s, the receiver fsyncs the partial file, *then* persists its offset, *then* acknowledges. (With lanes, each lane fsyncs on that schedule; see 5.1.)
- On `file_start`, the receiver answers with the smaller of its persisted offset and the length actually on disk.
- The sender never decides the offset.
- On a reconnect, the sender sends the same `transfer_request` again. The receiver recognizes the `transferId` and answers without asking the user a second time.
- If the source file's size or modification time changed after it was queued, the sender fails that file rather than send a mix of old and new contents.

### Integrity

- Both sides hash the whole file with SHA-256, off the network's critical path:
  - The sender hashes the source file on a worker while the bytes go out.
  - The receiver hashes what is in the partial file, reading it back a little behind the writes. So the digest covers exactly what is on disk.
- After a resume, the bytes already on disk are re-hashed, in the background.
- Files over 16 MiB are hashed on a worker isolate.
- The sender sends its digest in `file_complete`. A file is reported as delivered only after the receiver's digest matches and the file has been atomically renamed into place.
- On a mismatch, the receiver deletes the partial file and the sender restarts the file once. A second mismatch fails the file.
- The digest is sent at the end, not in `transfer_request`. Sending it up front would mean reading a multi-gigabyte file twice before the first byte moves.

## 6. Notes, profile, housekeeping

```text
note     {noteId, text (≤ 40,000 chars), created}  →  note_ack {noteId}
profile  {name, kind}           sent when a device is renamed
ping / pong                     every 5 s; a session silent for 20 s is closed
                                (time spent handling a frame does not count as silence)
bye      {reason}               polite close (shutdown, duplicate, unpaired, busy, idle)
error    {code, message}
```

- Notes to an offline device wait in the sender's database and go out when the device reconnects.
- A device dials only when it has no session with the other device. So when a new session arrives while an older one is still registered, the older one is dead and nobody has noticed yet: the peer restarted, slept or lost Wi-Fi without closing it. The new session replaces it, and the old one is closed with `bye {reason: replaced}`.
- Only if the two sessions came up within 5 s of each other did both devices dial at the same moment. Then the session dialed by the device with the smaller id is kept, and the other is closed with `bye {reason: duplicate}`.

## 7. Versioning

- `hello.versions` lists the versions the client supports. The server picks the highest one it shares, or replies with `error {code: version}`.
- Message types outside the known set are rejected.
- Add fields compatibly (optional, ignored when unknown). Bump the protocol version for anything else.
