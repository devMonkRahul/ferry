# Platform permissions and setup checklist

Every OS permission, entitlement, firewall rule and native dependency Ferry needs. A box is ticked only when the item is configured in this repository. Nothing here has been verified on a device yet (see the last section).

## Android

`android/app/src/main/AndroidManifest.xml`, `MainActivity.kt`

- [x] `INTERNET`, `ACCESS_NETWORK_STATE`, `ACCESS_WIFI_STATE`
- [x] `CHANGE_WIFI_MULTICAST_STATE`. `MainActivity` holds a `WifiManager.MulticastLock` while Ferry runs, so UDP broadcast and mDNS packets are delivered.
- [x] `ACCESS_LOCAL_NETWORK`, requested at runtime on Android 17+ (API 37).
  - Without it, UDP fails with `EPERM` and TCP to LAN addresses times out.
  - Apps targeting SDK 36 or lower (Flutter 3.50's default target is 36) get it implicitly with `INTERNET`. The request is in place for when the target moves to 37.
  - Source: <https://developer.android.com/privacy-and-security/local-network-permission>
- [x] `WRITE_EXTERNAL_STORAGE` (maxSdkVersion 28), for saving to `Download/Ferry` on Android 9 and older.
  - Android 11+ needs no permission.
  - On Android 10, Ferry falls back to its own external folder.
- [x] Network change callback restarts discovery right away.
- [x] `usesCleartextTraffic="false"` (Ferry uses only TLS).
- [x] Foreground service `KeepAliveService` (type `connectedDevice`), so connections, transfers and Web share keep going in the background:
  - `FOREGROUND_SERVICE` and `FOREGROUND_SERVICE_CONNECTED_DEVICE`. On Android 14+, type `connectedDevice` also needs one of a few permissions; `CHANGE_WIFI_MULTICAST_STATE` (above) covers it.
  - Started only while Ferry is on screen, since Android 12+ refuses background starts.
  - `stopWithTask`: swiping Ferry away in Recents stops it.
  - Source: <https://developer.android.com/develop/background-work/services/fg-service-types#connected-device>
- [x] `POST_NOTIFICATIONS` (Android 13+), asked once when the service first starts. Without it the service still runs, but its notification is hidden.
- [x] `WAKE_LOCK`: Wi-Fi locks and a partial CPU wake lock while files move.
- [ ] Release signing config (still uses the debug key).

## iOS

`ios/Runner/Info.plist`

- [x] `NSLocalNetworkUsageDescription`. iOS shows a Local Network prompt the first time Ferry browses or connects.
- [x] `NSBonjourServices = [_ferry._tcp]`
- [x] `UIFileSharingEnabled` and `LSSupportsOpeningDocumentsInPlace`. Received files appear in Files under On My iPhone › Ferry.
- [x] `NSPhotoLibraryUsageDescription`, for picking photos and videos.
- [ ] Multicast entitlement (`com.apple.developer.networking.multicast`). It needs Apple's approval and is **not** requested. UDP broadcast is turned off on iOS; Bonjour and unicast beacon replies carry discovery instead.
- [ ] Background transfers. iOS suspends the app soon after it leaves the screen. Ferry resumes on return; it does not promise background operation.
- [ ] Signing team, bundle id (`app.ferry.ferry` is a placeholder), and `ITSAppUsesNonExemptEncryption` for App Store export compliance (TLS only).

## macOS

`macos/Runner/*.entitlements`, `macos/Runner/Info.plist`

- [x] App Sandbox, with:
  - `network.server` (TLS listener)
  - `network.client`
  - `files.user-selected.read-write` (picked and dropped files, a custom receive folder)
  - `files.downloads.read-write` (the default `~/Downloads/Ferry`)
- [x] `NSLocalNetworkUsageDescription` and `NSBonjourServices`. macOS 15+ asks for local network access.
- [x] The key store uses the login keychain, so unsigned and development builds work without a signing team.
- [ ] A custom receive folder outside Downloads needs a security-scoped bookmark to survive restarts in the sandbox. Not implemented; the folder works until the app quits.
- [ ] Developer ID signing and notarization for distribution.
- [ ] Opening files runs `/usr/bin/open` from inside the sandbox. Verify this on a signed build.

## Windows

- [x] Opening and revealing files uses `explorer.exe` directly, never `cmd.exe`. File names come from other devices and may contain shell metacharacters.
- [ ] **Firewall.** The first time Ferry listens, Windows Defender Firewall asks. Users must allow **Private and Public**, because hotspots are usually classed as Public. An installer (MSIX or Inno Setup) should add rules instead:

  ```powershell
  New-NetFirewallRule -DisplayName "Ferry (TCP)" -Direction Inbound -Program "$env:ProgramFiles\Ferry\ferry.exe" -Action Allow -Profile Private,Public
  New-NetFirewallRule -DisplayName "Ferry (UDP discovery)" -Direction Inbound -Protocol UDP -LocalPort 48765 -Action Allow -Profile Private,Public
  ```

  Without them, this PC can still dial out, so pairing started from the PC works.
- [x] Keys are stored in Windows Credential Manager (flutter_secure_storage).
- [ ] Code signing and an installer.

## Linux

- [x] Default receive folder `~/Downloads/Ferry`.
- [ ] Build dependencies (Debian, Ubuntu, Kali):

  ```sh
  sudo apt install cmake ninja-build clang pkg-config libgtk-3-dev libsecret-1-dev
  ```

- [ ] Runtime:
  - `avahi-daemon` for mDNS. It is optional: Ferry falls back to UDP beacons if Avahi is missing.
  - A Secret Service (gnome-keyring or KWallet) for keys. Without one, keys go to an owner-only file and Settings shows a warning.
- [ ] Firewall, if one is active (ufw example):

  ```sh
  sudo ufw allow 48765/tcp && sudo ufw allow 48765/udp
  sudo ufw allow 8080/tcp    # only for Web share
  ```

  Ferry picks another TCP port if 48765 is taken, and advertises it.
- [x] Packaging: AppImage, .deb, .rpm and .tar.gz from `linux/packaging/` (see the README). The .deb was install- and launch-tested on a clean Ubuntu 22.04, with and without a keyring. Flatpak is not done yet.

## Ports

| Port | Protocol | Use |
|---|---|---|
| 48765 (or any free port) | TCP | TLS listener, advertised in beacons and mDNS |
| 48765 | UDP | discovery beacons and replies |
| 5353 | UDP | mDNS, handled by the OS service |
| 8080 (else 8081–8089, else any free port) | TCP | Web share (plain HTTP), only while turned on |

## Verification status (2026-11-26)

| Platform | Built | Tested on hardware |
|---|---|---|
| Dart engine and UI (Linux host VM) | yes | 100 automated tests pass (2026-12-12) |
| Linux desktop | no: cmake, ninja and GTK headers missing on the dev machine | no |
| Android | yes: debug APK (2026-12-12) | Android 17 emulator only (2026-12-12): Web share upload and download, background service, Back, Doze, and a 700 MB transfer from a paired device in the background |
| Windows, macOS, iOS | no: needs those operating systems | no |

Do not claim support for a platform until it has been built and run there, and the device-pair tests in the spec (section 13) pass.
