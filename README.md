# Ferry

Files and notes between any of your devices (phone ↔ PC, phone ↔ phone, PC ↔ PC) over the same Wi-Fi or a phone hotspot. No internet, no accounts, no cloud. Built with Flutter for Android, iOS, Windows, macOS and Linux.

## Using it

1. Open Ferry on both devices. Put them on the same Wi-Fi, or turn on one phone's hotspot and join it from the other device.
2. They appear in each other's **Nearby** list within a few seconds. Tap **Pair**.
3. Both screens show the same 6-digit code. Tap **The codes match** on both.
4. That's the only setup. From then on the two devices connect, reconnect and resume transfers by themselves. Files and notes sent while the other device is away go out when it comes back.

Send with **Send files** (photos, files, or a folder on desktop), by dragging onto the window, or by writing a note.

On Android, Ferry keeps connections and transfers going when you switch apps or turn off the screen, and shows a notification while it does. You can turn this off in Settings › **Stay connected in the background**.

### Web share: devices without Ferry

Turn on **Web share** on the home screen of any device running Ferry. On the other device, open the address it shows (for example `http://192.168.1.5:8080`) in a web browser and type the 6-digit code. The browser can then send files to this device and download files you add under **Shared with browsers**. Web share uses plain HTTP and is off after every restart, so turn it on only when you need it.

## Developing

You need Flutter 3.50 or newer.

```sh
flutter pub get
dart run build_runner build   # after changing lib/data/database/database.dart
flutter test                  # engine, protocol, security and UI tests
flutter run -d linux          # or windows, macos, android, ios
```

Per-platform prerequisites and permissions are in [docs/PLATFORM_PERMISSIONS.md](docs/PLATFORM_PERMISSIONS.md).

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md): layers, connection management, what changed from Ferry 1.
- [docs/PROTOCOL.md](docs/PROTOCOL.md): discovery, framing, handshake, pairing, transfers, resume.

To try two devices on one machine, run two instances. The second one picks a free TCP port automatically.

## Linux packages

```sh
linux/packaging/build.sh     # release build in an Ubuntu 22.04 container (needs Docker)
linux/packaging/package.sh   # AppImage, .deb, .rpm, .tar.gz and SHA256SUMS in dist/
```

Build in the container, not directly on your machine. A binary only runs on distros whose glibc is at least as new as the one it was built against, so a build from a rolling distro won't start on Ubuntu 22.04 or Debian 12. The container build needs glibc 2.34 or newer, which covers Ubuntu 22.04+, Debian 12+, Fedora 35+, RHEL/Alma/Rocky 9+, Mint 21+, Arch and openSUSE Tumbleweed. `package.sh` prints the minimum glibc and warns if a bundle needs more than 2.35.

The packages use the system's GTK 3, libsecret and EGL. Avahi and a keyring are optional (see [docs/PLATFORM_PERMISSIONS.md](docs/PLATFORM_PERMISSIONS.md)).
