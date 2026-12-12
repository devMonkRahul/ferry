/// Values shared by every part of Ferry. Protocol limits live here so the
/// sender, the receiver and the tests agree on them.
library;

const String appName = 'Ferry';
const String appVersion = '2.1.0';

/// Wire protocol version. Bump only for incompatible changes.
const int protocolVersion = 1;
const List<int> supportedProtocolVersions = [1];

/// Preferred TCP port for the TLS listener. If it is taken, Ferry binds any
/// free port and advertises that instead.
const int preferredTcpPort = 48765;

/// UDP port for discovery beacons (fixed, so peers can find each other
/// without any prior exchange).
const int beaconPort = 48765;

/// DNS-SD service type advertised over mDNS / Bonjour.
const String mdnsServiceType = '_ferry._tcp';

/// Web share's HTTP server tries these ports in turn (short, easy to type
/// into a browser), then any free port.
const List<int> preferredWebPorts = [8080, 8081, 8082, 8083, 8084, 8085, 8086, 8087, 8088, 8089];

// --- Framing limits ---------------------------------------------------------
/// Chunk size for file data carried on the session itself.
const int defaultChunkSize = 1024 * 1024;
const int maxChunkSize = 8 * 1024 * 1024;
const int maxControlBytes = 256 * 1024;
const int maxFileIdBytes = 64;

// --- Data lanes -------------------------------------------------------------
/// Extra TLS connections that carry the bytes of one big file in parallel,
/// each driven by its own worker isolate. Dart's TLS moves data through 8 KiB
/// buffers with a round trip to the IO thread for each, so one connection on
/// the UI isolate tops out far below what Wi-Fi can do.
const int defaultLanes = 3;
const int maxLanes = 8;
const int laneChunkSize = 1024 * 1024;

/// Files smaller than this go over the session; lanes are not worth their
/// handshakes.
const int defaultLaneMinBytes = 8 * 1024 * 1024;

// --- Transfer limits ----------------------------------------------------------
const int maxFilesPerTransfer = 10000;
const int maxFileSize = 1 << 44; // 16 TiB sanity cap
const int maxNameLength = 255;
const int maxPathDepth = 32;
const int maxNoteChars = 40000; // fits one control frame even when escaped
const int maxDeviceNameChars = 40;

/// Keep this much free space on the receiver after a transfer.
const int minFreeSpaceBytes = 64 * 1024 * 1024;

/// Receiver persists its verified resume offset at least this often.
const int checkpointBytes = 32 * 1024 * 1024;
const Duration checkpointInterval = Duration(seconds: 2);

// --- Timing ---------------------------------------------------------------------
const Duration handshakeTimeout = Duration(seconds: 15);
const Duration pingInterval = Duration(seconds: 5);
const Duration idleTimeout = Duration(seconds: 20);

/// Two sessions with one peer that came up closer together than this were
/// dialed by both sides at once; otherwise the older one is dead.
const Duration simultaneousDialWindow = Duration(seconds: 5);

/// A session that lasted this long counts as healthy: redial at once if it
/// drops. One that drops sooner backs off.
const Duration healthySession = Duration(seconds: 10);
const Duration pairingTimeout = Duration(minutes: 2);
const Duration beaconInterval = Duration(seconds: 3);
const Duration sweepInterval = Duration(seconds: 20);
const Duration peerExpiry = Duration(seconds: 16);

// --- Abuse limits -----------------------------------------------------------------
const int maxPairRequestsPerWindow = 5;
const Duration pairRequestWindow = Duration(minutes: 10);
const int maxConnectionsPerIpPerMinute = 30;
const int maxUntrustedSessions = 8;
const Duration untrustedSessionLifetime = Duration(minutes: 3);

/// File types that Ferry never launches directly after receiving them; it
/// shows them in their folder instead.
const Set<String> riskyExtensions = {
  '.exe', '.bat', '.cmd', '.com', '.msi', '.ps1', '.vbs', '.vbe', '.js', '.jse',
  '.jar', '.scr', '.lnk', '.sh', '.app', '.hta', '.reg', '.dll', '.cpl', '.pif',
  '.wsf', '.command', '.apk', '.appimage', '.deb', '.rpm', '.pkg', '.dmg',
};
