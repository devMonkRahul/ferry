import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/constants.dart';
import '../../networking/discovery/network_info.dart';
import '../../platform/device_profile.dart';
import '../../platform/file_actions.dart';
import '../../security/device_identity.dart';
import '../common/format.dart';
import '../common/widgets.dart';
import '../conversation/conversation.dart' show confirmForget;

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});
  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  late final TextEditingController _name;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: ref.read(nodeProvider).settings.deviceName);
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.fc;
    final node = ref.watch(nodeProvider);
    final config = ref.watch(appConfigProvider);
    final keeper = ref.watch(backgroundProvider);
    final peers = (ref.watch(peersProvider).value ?? const []).where((p) => p.trusted).toList();
    final muted = TextStyle(color: c.ink2, fontSize: 14);

    Widget card(List<Widget> children) => Container(
          margin: const EdgeInsets.only(bottom: 18),
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(color: c.deck, borderRadius: BorderRadius.circular(14), border: Border.all(color: c.line)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
        );

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                card([
                  const SectionTitle('This device'),
                  Text('Other devices see this name next to everything you send.', style: muted),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(child: TextField(controller: _name, maxLength: maxDeviceNameChars, decoration: const InputDecoration(counterText: ''))),
                    const SizedBox(width: 10),
                    FilledButton(
                      onPressed: () async {
                        await node.rename(_name.text);
                        _name.text = node.settings.deviceName;
                        if (context.mounted) showToast(context, 'Renamed to ${node.settings.deviceName}');
                        setState(() {});
                      },
                      child: const Text('Save'),
                    ),
                  ]),
                  const SizedBox(height: 14),
                  Text('Identity fingerprint', style: TextStyle(fontSize: 13, color: c.ink2)),
                  SelectableText(formatFingerprint(node.identity.fingerprint, groups: 16),
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 13)),
                  if (config.keysInFile) ...[
                    const SizedBox(height: 12),
                    Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Icon(Icons.warning_amber_rounded, color: c.rust, size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'No system keyring was found, so this device’s keys are in a file only your account can read. '
                          'Install and unlock a keyring (for example GNOME Keyring or KWallet) for stronger protection.',
                          style: TextStyle(color: c.rust, fontSize: 13.5),
                        ),
                      ),
                    ]),
                  ],
                ]),
                card([
                  const SectionTitle('Receiving'),
                  Text('Received files go to', style: muted),
                  const SizedBox(height: 4),
                  SelectableText(config.receiveDir, style: const TextStyle(fontSize: 13.5)),
                  if (DeviceProfile.isDesktop) ...[
                    const SizedBox(height: 10),
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      OutlinedButton.icon(
                        onPressed: () => openFolder(config.receiveDir),
                        icon: const Icon(Icons.folder_open_outlined, size: 18),
                        label: const Text('Open folder'),
                      ),
                      OutlinedButton(
                        onPressed: () async {
                          // ignore: deprecated_member_use
                          final dir = await FilePicker.getDirectoryPath(dialogTitle: 'Where should received files go?');
                          if (dir == null) return;
                          await config.saveReceiveDir(dir);
                          setState(() {});
                        },
                        child: const Text('Change…'),
                      ),
                    ]),
                  ],
                  const SizedBox(height: 10),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Ask before accepting files'),
                    subtitle: Text('Off: files from your paired devices arrive right away, as in Ferry 1.', style: muted),
                    value: node.settings.askBeforeReceiving,
                    onChanged: (v) async {
                      await node.setAskBeforeReceiving(v);
                      setState(() {});
                    },
                  ),
                ]),
                card([
                  const SectionTitle('Finding devices'),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Visible to nearby devices'),
                    subtitle: Text('When off, this device still connects to devices you’ve paired, but new ones can’t see it.', style: muted),
                    value: node.settings.visible,
                    onChanged: (v) async {
                      await node.setVisible(v);
                      setState(() {});
                    },
                  ),
                  const SizedBox(height: 6),
                  FutureBuilder(
                    future: localNetworks(),
                    builder: (_, snap) {
                      final addrs = (snap.data ?? const <LocalNetwork>[]).map((n) => '${n.address.address}:${node.port}').toList();
                      return Text(
                        addrs.isEmpty ? 'Not on a network.' : 'Address for manual connection: ${addrs.join(', ')}',
                        style: muted,
                      );
                    },
                  ),
                ]),
                if (Platform.isAndroid)
                  card([
                    const SectionTitle('In the background'),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Stay connected in the background'),
                      subtitle: Text(
                        'When you switch apps or turn off the screen, Ferry stays connected to your devices, '
                        'finishes transfers and keeps Web share on. A notification shows while it does. '
                        'Off: everything pauses until you return to Ferry.',
                        style: muted,
                      ),
                      value: keeper.enabled,
                      onChanged: (v) async {
                        keeper.setEnabled(v);
                        await node.db.setSetting('background', '$v');
                        setState(() {});
                      },
                    ),
                  ]),
                card([
                  const SectionTitle('Paired devices'),
                  if (peers.isEmpty) Text('None yet. Devices you pair appear here.', style: muted),
                  for (final p in peers)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(deviceIcon(p.kind)),
                      title: Text(p.name),
                      subtitle: Text(p.fingerprint == null ? '' : formatFingerprint(p.fingerprint!),
                          style: TextStyle(fontFamily: 'monospace', fontSize: 12, color: c.ink2)),
                      trailing: TextButton(
                        onPressed: () async {
                          if (await confirmForget(context, p.name)) await node.forget(p.deviceId);
                        },
                        child: const Text('Forget'),
                      ),
                    ),
                ]),
                card([
                  const SectionTitle('Storage'),
                  Text('Clearing history removes the list on this device only. Files already saved stay where they are.', style: muted),
                  const SizedBox(height: 10),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    OutlinedButton(
                      onPressed: () async {
                        final ok = await showDialog<bool>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: const Text('Clear history?'),
                            content: const Text('Finished transfers and notes disappear from this device’s list. Saved files are not touched.'),
                            actions: [
                              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Clear')),
                            ],
                          ),
                        );
                        if (ok == true) {
                          await node.db.clearHistory();
                          if (context.mounted) showToast(context, 'History cleared');
                        }
                      },
                      child: const Text('Clear history'),
                    ),
                    OutlinedButton(
                      onPressed: () async {
                        final n = await node.transfers.cleanupPartials();
                        if (context.mounted) showToast(context, n == 0 ? 'No leftover partial files' : 'Removed $n partial file${n == 1 ? '' : 's'}');
                      },
                      child: const Text('Remove leftover partial files'),
                    ),
                  ]),
                ]),
                Padding(
                  padding: const EdgeInsets.only(bottom: 24),
                  child: Text('Ferry $appVersion · protocol $protocolVersion · ${node.platform}', style: TextStyle(color: c.ink3, fontSize: 12.5)),
                ),
              ]),
            ),
          ),
        ],
      ),
    );
  }
}
