import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/constants.dart';
import '../../networking/discovery/network_info.dart';
import '../../node/ferry_node.dart';
import '../../platform/device_profile.dart';
import '../common/format.dart';
import '../common/widgets.dart';
import '../conversation/conversation.dart';
import '../web_share/web_share_screen.dart';
import 'connect.dart';

/// Wide screens: v1's sidebar (devices, help) next to the conversation.
/// Phones: the device list, and the conversation as its own screen.
class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key, this.selectedId});
  final String? selectedId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final peers = ref.watch(peersProvider).value ?? const <PeerView>[];
    final selected = selectedId ?? (wide ? _firstTrusted(peers) : null);

    if (!wide) {
      if (selectedId != null) {
        return Scaffold(body: ConversationPane(deviceId: selectedId!, standalone: true));
      }
      return Scaffold(
        appBar: AppBar(
          title: const Wordmark(size: 26),
          actions: [
            IconButton(onPressed: () => context.push('/history'), icon: const Icon(Icons.history), tooltip: 'History'),
            IconButton(onPressed: () => context.push('/settings'), icon: const Icon(Icons.settings_outlined), tooltip: 'Settings'),
          ],
        ),
        body: const DeviceList(compact: true),
      );
    }
    final c = context.fc;
    return Scaffold(
      body: Row(children: [
        SizedBox(
          width: 360,
          child: Material(
            color: c.deck,
            shape: Border(right: BorderSide(color: c.line)),
            child: DeviceList(selectedId: selected),
          ),
        ),
        Expanded(
          child: selected == null
              ? const _Welcome()
              : ConversationPane(key: ValueKey(selected), deviceId: selected),
        ),
      ]),
    );
  }

  String? _firstTrusted(List<PeerView> peers) {
    for (final p in peers) {
      if (p.trusted) return p.deviceId;
    }
    return null;
  }
}

class _Welcome extends StatelessWidget {
  const _Welcome();
  @override
  Widget build(BuildContext context) {
    final c = context.fc;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const AppIcon(size: 96),
            const SizedBox(height: 14),
            const Text('Open Ferry on your other device', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            Text(
              'Put both devices on the same Wi-Fi, or turn on a phone’s hotspot and join it. '
              'They find each other automatically. Pair once, and from then on they connect by themselves.',
              textAlign: TextAlign.center,
              style: TextStyle(color: c.ink2, height: 1.45),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Paired devices first, then devices nearby that are not paired yet.
class DeviceList extends ConsumerWidget {
  const DeviceList({super.key, this.selectedId, this.compact = false});
  final String? selectedId;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.fc;
    final node = ref.watch(nodeProvider);
    final peers = ref.watch(peersProvider).value ?? const <PeerView>[];
    final paired = peers.where((p) => p.trusted).toList();
    final nearby = peers.where((p) => !p.trusted && p.nearby).toList();
    final pad = compact ? 16.0 : 28.0;

    return ListView(
      padding: EdgeInsets.fromLTRB(pad, compact ? 16 : 28, pad, 24),
      children: [
        if (!compact) ...[
          const Wordmark(),
          const SizedBox(height: 10),
          Text('Files and notes between your devices. Works without internet.',
              style: TextStyle(color: c.ink2, fontSize: 14.5)),
          const SizedBox(height: 26),
        ],
        _ThisDevice(node: node),
        const SizedBox(height: 10),
        const _WebShareTile(),
        const SizedBox(height: 26),
        if (paired.isNotEmpty) ...[
          const SectionTitle('Your devices'),
          for (final p in paired) _PeerTile(peer: p, selected: p.deviceId == selectedId),
          const SizedBox(height: 22),
        ],
        SectionTitle(paired.isEmpty ? 'Nearby' : 'Other devices nearby'),
        if (nearby.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(children: [
              SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: c.ink3)),
              const SizedBox(width: 12),
              Expanded(
                child: Text('Looking for devices running Ferry on this network…', style: TextStyle(color: c.ink2, fontSize: 14)),
              ),
            ]),
          )
        else
          for (final p in nearby) _PeerTile(peer: p, selected: p.deviceId == selectedId),
        const SizedBox(height: 22),
        const _Help(),
        if (!compact) ...[
          const SizedBox(height: 30),
          Wrap(spacing: 4, runSpacing: 4, children: [
            TextButton.icon(onPressed: () => context.push('/history'), icon: const Icon(Icons.history, size: 18), label: const Text('History')),
            TextButton.icon(onPressed: () => context.push('/settings'), icon: const Icon(Icons.settings_outlined, size: 18), label: const Text('Settings')),
          ]),
          Padding(
            padding: const EdgeInsets.only(left: 12, top: 4),
            child: Text('Ferry $appVersion', style: TextStyle(color: c.ink3, fontSize: 12.5)),
          ),
        ],
      ],
    );
  }
}

class _ThisDevice extends StatelessWidget {
  const _ThisDevice({required this.node});
  final FerryNode node;
  @override
  Widget build(BuildContext context) {
    final c = context.fc;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: c.deck2, borderRadius: BorderRadius.circular(12), border: Border.all(color: c.line)),
      child: Row(children: [
        Icon(deviceIcon(node.kind), color: c.ink2),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('This ${deviceWord(node.kind)}', style: TextStyle(fontSize: 12.5, color: c.ink2)),
            Text(node.settings.deviceName, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
            FutureBuilder(
              future: localNetworks(),
              builder: (context, snap) {
                final nets = snap.data ?? const <LocalNetwork>[];
                final text = !node.settings.visible
                    ? 'Hidden from nearby devices'
                    : nets.isEmpty
                        ? 'Not on a network yet'
                        : 'Visible on ${nets.first.address.address}';
                return Text(text, style: TextStyle(fontSize: 12.5, color: nets.isEmpty ? c.rust : c.ink2));
              },
            ),
          ]),
        ),
      ]),
    );
  }
}

/// Web share on/off right on the home screen; tap for addresses, shared
/// files and activity.
class _WebShareTile extends ConsumerWidget {
  const _WebShareTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(webShareStateProvider);
    final web = ref.watch(webShareProvider);
    final c = context.fc;
    final on = web.running;
    final small = TextStyle(fontSize: 12.5, color: c.ink2);
    return Material(
      color: c.deck2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: c.line)),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => context.push('/web'),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
          child: Row(children: [
            Icon(Icons.language, color: on ? c.kelp : c.ink2),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Web share', style: TextStyle(fontWeight: FontWeight.w600)),
                if (!on)
                  Text('Send and receive with any browser', style: small)
                else ...[
                  WebShareAddresses(
                    port: web.port,
                    builder: (_, urls) => Text(urls.isEmpty ? 'Not on a network yet' : urls.first,
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: small.copyWith(color: c.ink)),
                  ),
                  Text('Code ${web.accessCode.substring(0, 3)} ${web.accessCode.substring(3)}', style: small),
                ],
              ]),
            ),
            Switch(value: on, onChanged: (v) => setWebShare(context, web, v)),
          ]),
        ),
      ),
    );
  }
}

class _PeerTile extends ConsumerWidget {
  const _PeerTile({required this.peer, required this.selected});
  final PeerView peer;
  final bool selected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.fc;
    final node = ref.read(nodeProvider);
    final state = peer.ready
        ? 'Connected'
        : peer.connecting
            ? 'Connecting…'
            : peer.trusted
                ? (peer.nearby ? 'Nearby' : 'Last seen ${relTime(peer.lastSeen)}')
                : 'Not paired';
    return Material(
      color: selected ? c.tint : Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => context.go('/device/${peer.deviceId}'),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
          child: Row(children: [
            Icon(deviceIcon(peer.kind), size: 24, color: c.ink2),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(peer.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w500)),
                Row(children: [
                  StatusDot(on: peer.ready, busy: peer.connecting),
                  const SizedBox(width: 6),
                  Flexible(child: Text(state, style: TextStyle(fontSize: 13, color: c.ink2))),
                ]),
              ]),
            ),
            if (!peer.trusted)
              FilledButton(
                onPressed: () => node.pair(peer.deviceId),
                style: FilledButton.styleFrom(minimumSize: const Size(0, 34), padding: const EdgeInsets.symmetric(horizontal: 14)),
                child: const Text('Pair'),
              )
            else if (!peer.connected)
              ConnectButton(peer: peer),
          ]),
        ),
      ),
    );
  }
}

class _Help extends ConsumerWidget {
  const _Help();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.fc;
    final style = TextStyle(fontSize: 14, color: c.ink2, height: 1.45);
    Widget bullet(String t) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('•  ', style: style),
            Expanded(child: Text(t, style: style)),
          ]),
        );
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: EdgeInsets.zero,
        title: const Text('Can’t see your device?', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w500)),
        children: [
          bullet('Open Ferry on both devices and keep it in front while they find each other.'),
          bullet('Both must be on the same Wi-Fi, or one must share a hotspot that the other has joined.'),
          if (Platform.isWindows)
            bullet('Windows may be blocking Ferry. In Windows Security › Firewall & network protection › Allow an app through firewall, '
                'tick Ferry for Private and Public (hotspots are usually Public).'),
          bullet('Guest Wi-Fi and some phones keep devices apart. Try a phone hotspot, or USB tethering.'),
          bullet('Behind different routers (say, a computer on one router’s cable and a phone on another’s Wi-Fi), '
              'they can’t find each other the first time. Connect by address once and pair; after that they '
              'reconnect by themselves.'),
          bullet('On iPhone, allow Local Network for Ferry in Settings › Privacy & Security.'),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: () => showDialog(context: context, builder: (_) => const ManualConnectDialog()),
              icon: const Icon(Icons.lan_outlined, size: 18),
              label: const Text('Connect by address'),
            ),
          ),
        ],
      ),
    );
  }
}

/// Used by the settings screen and tests.
bool get isDesktopUi => DeviceProfile.isDesktop;
