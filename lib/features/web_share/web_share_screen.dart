import 'dart:async';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../domain/models.dart';
import '../../networking/discovery/network_info.dart';
import '../../platform/device_profile.dart';
import '../../platform/file_actions.dart';
import '../../platform/storage.dart';
import '../../web_share/web_share_server.dart';
import '../common/format.dart';
import '../common/widgets.dart';

/// Turns Web share on or off; says so if the server can't start.
Future<void> setWebShare(BuildContext context, WebShareServer web, bool on) async {
  final m = ScaffoldMessenger.maybeOf(context);
  try {
    on ? await web.start() : await web.stop();
  } catch (e) {
    if (m != null) showToastOn(m, 'Couldn’t start Web share: $e', error: true);
  }
}

/// The addresses a browser on this network can open, such as
/// `http://192.168.1.5:8080`. Looked up again every few seconds, since
/// phones change networks.
class WebShareAddresses extends StatefulWidget {
  const WebShareAddresses({super.key, required this.port, required this.builder});
  final int port;
  final Widget Function(BuildContext context, List<String> urls) builder;

  @override
  State<WebShareAddresses> createState() => _WebShareAddressesState();
}

class _WebShareAddressesState extends State<WebShareAddresses> {
  List<String> _urls = const [];
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(seconds: 5), (_) => _load());
  }

  @override
  void didUpdateWidget(WebShareAddresses old) {
    super.didUpdateWidget(old);
    if (old.port != widget.port) _load();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final nets = await localNetworks();
    final urls = [for (final n in nets) 'http://${n.address.address}:${widget.port}'];
    if (mounted && urls.join() != _urls.join()) setState(() => _urls = urls);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _urls);
}

/// Web share: any browser on the network can send files to this device and
/// download the files shared here.
class WebShareScreen extends ConsumerStatefulWidget {
  const WebShareScreen({super.key});
  @override
  ConsumerState<WebShareScreen> createState() => _WebShareScreenState();
}

class _WebShareScreenState extends ConsumerState<WebShareScreen> {
  bool _dragging = false;
  bool _adding = false;

  WebShareServer get web => ref.read(webShareProvider);

  Future<void> _add(Future<List<SendSource>> Function() pick) async {
    setState(() => _adding = true);
    try {
      final sources = await pick();
      web.share([
        for (final s in sources) SharedFile(path: s.path, name: s.name, size: s.size, relativeDir: s.relativeDir),
      ]);
    } catch (e) {
      if (mounted) showToast(context, 'Couldn’t add the files: $e', error: true);
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  Future<void> _addFiles() => _add(() async => sourcesFromPicked(await FilePicker.pickFiles()));

  Future<void> _addFolder() => _add(() async {
        // ignore: deprecated_member_use
        final dir = await FilePicker.getDirectoryPath(dialogTitle: 'Share a folder with browsers');
        if (dir == null) return const [];
        return sourcesFromPaths([dir]);
      });

  void _unshare(String id) {
    final f = web.unshare(id);
    if (f != null) deleteOutgoingCopy(f.path).ignore();
  }

  void _unshareAll() {
    for (final f in web.unshareAll()) {
      deleteOutgoingCopy(f.path).ignore();
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(webShareStateProvider);
    final c = context.fc;
    final web = ref.watch(webShareProvider);
    final muted = TextStyle(color: c.ink2, fontSize: 14, height: 1.4);

    Widget card(List<Widget> children) => Container(
          margin: const EdgeInsets.only(bottom: 18),
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(color: c.deck, borderRadius: BorderRadius.circular(14), border: Border.all(color: c.line)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
        );

    final activity = web.activity.reversed.toList();
    final list = ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              card(_status(web, muted)),
              card(_shared(web, muted)),
              card(_activity(activity, muted)),
            ]),
          ),
        ),
      ],
    );

    final body = Stack(children: [
      list,
      if (_dragging)
        Positioned.fill(
          child: IgnorePointer(
            child: Container(
              color: c.hull.withValues(alpha: .85),
              alignment: Alignment.center,
              child: const Text('Drop to share with browsers', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
            ),
          ),
        ),
    ]);

    return Scaffold(
      appBar: AppBar(title: const Text('Web share')),
      body: !DeviceProfile.isDesktop
          ? body
          : DropTarget(
              onDragEntered: (_) => setState(() => _dragging = true),
              onDragExited: (_) => setState(() => _dragging = false),
              onDragDone: (d) {
                setState(() => _dragging = false);
                _add(() => sourcesFromDrop(d.files));
              },
              child: body,
            ),
    );
  }

  List<Widget> _status(WebShareServer web, TextStyle muted) {
    final c = context.fc;
    final on = web.running;
    final keeper = ref.read(backgroundProvider);
    return [
      Row(children: [
        Icon(Icons.language, color: on ? c.kelp : c.ink2),
        const SizedBox(width: 12),
        const Expanded(child: Text('Web share', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600))),
        Switch(value: on, onChanged: (v) => setWebShare(context, web, v)),
      ]),
      const SizedBox(height: 6),
      Text(
        'Send and receive files with any phone or computer on this network, using its web browser. '
        'Nothing to install there.',
        style: muted,
      ),
      if (on) ...[
        const SizedBox(height: 18),
        Text('On the other device, open', style: muted),
        const SizedBox(height: 4),
        WebShareAddresses(
          port: web.port,
          builder: (context, urls) => urls.isEmpty
              ? Text('Not on a network yet.', style: TextStyle(color: c.rust))
              : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  for (final url in urls)
                    Row(children: [
                      Flexible(
                        child: SelectableText(url, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
                      ),
                      IconButton(
                        tooltip: 'Copy',
                        icon: const Icon(Icons.copy, size: 18),
                        onPressed: () async {
                          await Clipboard.setData(ClipboardData(text: url));
                          if (context.mounted) showToast(context, 'Address copied');
                        },
                      ),
                    ]),
                ]),
        ),
        const SizedBox(height: 10),
        Text('and enter this code:', style: muted),
        const SizedBox(height: 8),
        CodeDigits(web.accessCode, size: 40),
        const SizedBox(height: 14),
        if (web.browsers > 0)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(children: [
              const StatusDot(on: true),
              const SizedBox(width: 8),
              Text('${web.browsers} browser${web.browsers == 1 ? '' : 's'} connected', style: muted),
            ]),
          ),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.info_outline, size: 18, color: c.ink2),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Anyone on this network who has the code can send files here and download what you share. '
              'Browsers connect without Ferry’s encryption, so turn Web share off when you’re done. '
              'The code changes every time you turn it on.',
              style: TextStyle(color: c.ink2, fontSize: 13, height: 1.4),
            ),
          ),
        ]),
        if (DeviceProfile.isMobile && !keeper.enabled) ...[
          const SizedBox(height: 8),
          Text(
            'Web share pauses when you leave Ferry, because “Stay connected in the background” is off in Settings.',
            style: TextStyle(color: c.rust, fontSize: 13, height: 1.4),
          ),
        ],
      ],
    ];
  }

  List<Widget> _shared(WebShareServer web, TextStyle muted) {
    final c = context.fc;
    final files = web.shared;
    return [
      const SectionTitle('Shared with browsers'),
      Text(
        files.isEmpty
            ? 'Add files here, and browsers can download them while Web share is on.'
            : 'Browsers can download these while Web share is on.',
        style: muted,
      ),
      const SizedBox(height: 12),
      Wrap(spacing: 8, runSpacing: 8, children: [
        FilledButton.icon(
          onPressed: _adding ? null : _addFiles,
          icon: _adding
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.add, size: 18),
          label: const Text('Add files'),
        ),
        if (DeviceProfile.isDesktop)
          OutlinedButton.icon(
            onPressed: _adding ? null : _addFolder,
            icon: const Icon(Icons.create_new_folder_outlined, size: 18),
            label: const Text('Add a folder'),
          ),
        if (files.length > 1) TextButton(onPressed: _unshareAll, child: const Text('Remove all')),
      ]),
      if (files.isNotEmpty) const SizedBox(height: 6),
      for (final f in files)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(fileIcon(null, f.name), color: c.ink2),
          title: Text(f.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(fmtSize(f.size), style: TextStyle(color: c.ink2, fontSize: 13)),
          trailing: IconButton(tooltip: 'Stop sharing', icon: const Icon(Icons.close), onPressed: () => _unshare(f.id)),
        ),
    ];
  }

  List<Widget> _activity(List<WebTransfer> items, TextStyle muted) {
    final config = ref.read(appConfigProvider);
    return [
      Row(children: [
        const Expanded(child: SectionTitle('Activity')),
        if (items.any((t) => !t.active))
          TextButton(onPressed: () => ref.read(webShareProvider).clearActivity(), child: const Text('Clear')),
      ]),
      Text(
        items.isEmpty
            ? 'Files that browsers send here or download show up here. Received files go to ${config.receiveDir}.'
            : 'Received files go to ${config.receiveDir}.',
        style: muted,
      ),
      for (final t in items) _ActivityRow(t: t),
    ];
  }
}

class _ActivityRow extends StatelessWidget {
  const _ActivityRow({required this.t});
  final WebTransfer t;

  @override
  Widget build(BuildContext context) {
    final c = context.fc;
    final received = t.direction == WebDirection.received;
    final who = '${t.client} (${t.address})';
    final String status;
    Color color = c.ink2;
    switch (t.status) {
      case WebTransferStatus.active:
        final rate = t.rate;
        status = '${fmtSize(t.bytes)} of ${fmtSize(t.size)}${rate > 0 ? ' · ${fmtSize(rate)}/s' : ''}';
      case WebTransferStatus.done:
        status = received ? 'Received · ${fmtSize(t.size)}' : 'Downloaded · ${fmtSize(t.size)}';
        color = c.kelp;
      case WebTransferStatus.failed:
        status = t.error ?? 'Failed';
        color = c.rust;
    }
    final path = t.path;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(received ? Icons.south_west : Icons.north_east, size: 20, color: c.ink2),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(t.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w500)),
            Text('${received ? 'From' : 'To'} $who', maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(color: c.ink2, fontSize: 13)),
            Text(status, style: TextStyle(color: color, fontSize: 13)),
            if (t.active)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: LinearProgressIndicator(value: t.size > 0 ? t.bytes / t.size : null, minHeight: 4, borderRadius: BorderRadius.circular(2)),
              ),
          ]),
        ),
        if (received && t.status == WebTransferStatus.done && path != null)
          TextButton(
            onPressed: () async {
              try {
                if (await openReceived(path) && context.mounted) {
                  showToast(context, DeviceProfile.isMobile
                      ? 'Ferry doesn’t open programs from other devices. Find it in your files app.'
                      : 'Programs from other devices open in their folder, not directly.');
                }
              } catch (e) {
                if (context.mounted) showToast(context, 'Couldn’t open it: $e', error: true);
              }
            },
            child: const Text('Open'),
          ),
      ]),
    );
  }
}
