import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/constants.dart';
import '../../domain/models.dart';
import '../../node/ferry_node.dart';
import '../../security/join_code.dart';
import '../common/widgets.dart';

/// Connects to a paired device right away, on top of the automatic
/// connection. If it can't be reached, offers to type its address,
/// prefilled with where it was last reached. True once connected.
Future<bool> connectToPeer(BuildContext context, FerryNode node, PeerView peer) async {
  // The widget that asked usually goes away on success (the button hides
  // once the device is connected), so hold on to what the answer needs.
  final messenger = ScaffoldMessenger.maybeOf(context);
  final navigator = Navigator.maybeOf(context);
  final ok = await node.connectNow(peer.deviceId);
  if (messenger == null) return ok;
  if (ok) {
    showToastOn(messenger, 'Connected to ${peer.name}');
    return true;
  }
  final last = node.lastAddressOf(peer.deviceId);
  showToastOn(
    messenger,
    'Couldn’t reach ${peer.name}. Check that Ferry is open on it, or enter its address.',
    error: true,
    action: navigator == null
        ? null
        : SnackBarAction(
            label: 'Enter address',
            onPressed: () {
              if (!navigator.mounted) return;
              showDialog<void>(
                context: navigator.context,
                builder: (_) => ConnectDialog(initialAddress: last),
              );
            },
          ),
  );
  return false;
}

/// "Connect" for a paired device that is not connected right now. The
/// devices still connect by themselves; this is for not waiting.
class ConnectButton extends ConsumerStatefulWidget {
  const ConnectButton({super.key, required this.peer});
  final PeerView peer;

  @override
  ConsumerState<ConnectButton> createState() => _ConnectButtonState();
}

class _ConnectButtonState extends ConsumerState<ConnectButton> {
  bool _busy = false;

  Future<void> _connect() async {
    setState(() => _busy = true);
    try {
      await connectToPeer(context, ref.read(nodeProvider), widget.peer);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final busy = _busy || widget.peer.connecting;
    return Tooltip(
      message: 'Connect to ${widget.peer.name} now',
      child: OutlinedButton(
        onPressed: busy ? null : _connect,
        style: OutlinedButton.styleFrom(minimumSize: const Size(0, 34), padding: const EdgeInsets.symmetric(horizontal: 14)),
        // Same width either way, so the row doesn't jump.
        child: Stack(alignment: Alignment.center, children: [
          Opacity(opacity: busy ? 0 : 1, child: const Text('Connect')),
          if (busy) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
        ]),
      ),
    );
  }
}

/// Opens [ConnectDialog].
Widget connectWithCodeButton(BuildContext context) => OutlinedButton.icon(
      onPressed: () => showDialog<void>(context: context, builder: (_) => const ConnectDialog()),
      icon: const Icon(Icons.key_outlined, size: 18),
      label: const Text('Connect with a code'),
    );

/// For devices discovery can't see (another router's network, Wi-Fi that
/// drops broadcast): shows this device's one-time code to type over there,
/// and takes the other device's code, or its address.
class ConnectDialog extends ConsumerStatefulWidget {
  const ConnectDialog({super.key, this.initialAddress});

  /// Prefills the field, e.g. where a paired device was last reached.
  final String? initialAddress;

  @override
  ConsumerState<ConnectDialog> createState() => _ConnectDialogState();
}

class _ConnectDialogState extends ConsumerState<ConnectDialog> {
  late final _input = TextEditingController(text: widget.initialAddress);
  late final FerryNode _node = ref.read(nodeProvider);
  late final Future<JoinCode> _myCode = _node.startJoinCode();
  StreamSubscription<NodeEvent>? _sub;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // Someone typed this device's code over there: done here too.
    _sub = _node.events.listen((e) {
      if (e is PairingProgressEvent && e.stage == PairingStage.accepted && !_busy && mounted) {
        Navigator.pop(context);
        context.go('/device/${e.deviceId}');
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _myCode.then(_node.stopJoinCode, onError: (_) {});
    _input.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final PeerView peer;
      // Codes never contain dots, colons or brackets; addresses do.
      if (text.contains(RegExp(r'[.:\[]'))) {
        final m = RegExp(r'^\[?([^\]]+?)\]?(?::(\d{1,5}))?$').firstMatch(text);
        if (m == null) throw const JoinCodeException('Enter a code, or an address like 192.168.1.20.');
        peer = await _node.connectManual(m.group(1)!, int.tryParse(m.group(2) ?? '') ?? preferredTcpPort);
        if (!peer.trusted) _node.pair(peer.deviceId);
      } else {
        peer = await _node.joinWithCode(text);
      }
      if (!mounted) return;
      Navigator.pop(context);
      context.go('/device/${peer.deviceId}');
    } on JoinCodeException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Couldn’t connect. Check the address and that Ferry is open there.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.fc;
    final muted = TextStyle(color: c.ink2, height: 1.4);
    return AlertDialog(
      title: const Text('Connect a device'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Type this code on the other device, in Connect with a code:', style: muted),
          const SizedBox(height: 10),
          FutureBuilder<JoinCode>(
            future: _myCode,
            builder: (context, snap) {
              if (snap.hasError) return Text('${snap.error}', style: TextStyle(color: c.rust));
              final code = snap.data;
              if (code == null) {
                return const SizedBox(height: 36, child: Center(child: CircularProgressIndicator(strokeWidth: 2)));
              }
              final text = code.encode();
              return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(
                    child: SelectableText(text,
                        style: const TextStyle(fontFamily: 'monospace', fontSize: 22, fontWeight: FontWeight.w600, letterSpacing: 1)),
                  ),
                  IconButton(
                    tooltip: 'Copy',
                    icon: const Icon(Icons.copy_outlined, size: 20),
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: text));
                      if (context.mounted) showToast(context, 'Copied');
                    },
                  ),
                ]),
                Text(
                  'Works once, for ${joinCodeLifetime.inMinutes} minutes. '
                  'It points to ${code.addresses.map((a) => '${a.address}:${code.port}').join(', ')}.',
                  style: TextStyle(fontSize: 13, color: c.ink2),
                ),
              ]);
            },
          ),
          const SizedBox(height: 22),
          Text('Or type the code shown on the other device:', style: muted),
          const SizedBox(height: 6),
          TextField(
            controller: _input,
            textCapitalization: TextCapitalization.characters,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(hintText: 'XXXX-XXXX-XXXX-XXXX, or an address', errorText: _error, errorMaxLines: 6),
            onSubmitted: (_) => _connect(),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _busy ? null : _connect, child: Text(_busy ? 'Connecting…' : 'Connect')),
      ],
    );
  }
}
