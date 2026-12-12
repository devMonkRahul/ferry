import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../domain/models.dart';
import '../common/format.dart';
import '../common/widgets.dart';

/// Turns engine events into dialogs and toasts, wherever the user is.
class NodeEventListener extends ConsumerStatefulWidget {
  const NodeEventListener({super.key, required this.navigatorKey, required this.router, required this.child});
  final GlobalKey<NavigatorState> navigatorKey;
  final GoRouter router;
  final Widget child;

  @override
  ConsumerState<NodeEventListener> createState() => _NodeEventListenerState();
}

class _NodeEventListenerState extends ConsumerState<NodeEventListener> {
  StreamSubscription<NodeEvent>? _sub;
  final _openPairing = <String>{};

  @override
  void initState() {
    super.initState();
    final node = ref.read(nodeProvider);
    // Screen, CPU and Wi-Fi locks during transfers: see BackgroundKeeper.
    _sub = node.events.listen(_onEvent);
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  BuildContext? get _ctx => widget.navigatorKey.currentContext;

  void _onEvent(NodeEvent e) {
    final ctx = _ctx;
    if (ctx == null) return;
    switch (e) {
      case PairingPromptEvent():
        _showPairing(e.deviceId, e.deviceName, initiator: false, code: e.code);
      case PairingProgressEvent(stage: PairingStage.connecting):
        _showPairing(e.deviceId, e.deviceName, initiator: true);
      case PairingProgressEvent(stage: PairingStage.accepted):
        if (!_openPairing.contains(e.deviceId)) showToast(ctx, 'Paired with ${e.deviceName}');
      case IncomingOfferEvent():
        _showOffer(e);
      case ToastEvent():
        showToast(ctx, e.message, error: e.isError);
      default:
        break;
    }
  }

  void _showPairing(String deviceId, String name, {required bool initiator, String? code}) {
    if (_openPairing.contains(deviceId)) return;
    _openPairing.add(deviceId);
    showDialog<void>(
      context: _ctx!,
      barrierDismissible: false,
      builder: (_) => PairingDialog(deviceId: deviceId, deviceName: name, initiator: initiator, initialCode: code),
    ).then((_) {
      _openPairing.remove(deviceId);
      final peer = ref.read(nodeProvider).peersNow.where((p) => p.deviceId == deviceId).firstOrNull;
      if (peer != null && peer.trusted) widget.router.go('/device/$deviceId');
    });
  }

  void _showOffer(IncomingOfferEvent e) {
    showDialog<bool>(
      context: _ctx!,
      barrierDismissible: false,
      builder: (ctx) {
        final c = ctx.fc;
        return AlertDialog(
          title: Text('${e.deviceName} wants to send you ${e.files.length == 1 ? 'a file' : '${e.files.length} files'}'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            for (final f in e.files.take(5))
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(children: [
                  Icon(fileIcon(null, f.name), size: 18, color: c.ink2),
                  const SizedBox(width: 8),
                  Expanded(child: Text(f.relativeDir.isEmpty ? f.name : '${f.relativeDir}/${f.name}', maxLines: 1, overflow: TextOverflow.ellipsis)),
                  Text(fmtSize(f.size), style: TextStyle(color: c.ink2, fontSize: 13)),
                ]),
              ),
            if (e.files.length > 5) Text('and ${e.files.length - 5} more', style: TextStyle(color: c.ink2)),
            const SizedBox(height: 8),
            Text('Total ${fmtSize(e.totalBytes)}', style: const TextStyle(fontWeight: FontWeight.w600)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Decline')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Accept')),
          ],
        );
      },
    ).then((ok) {
      if (!e.decision.isCompleted) e.decision.complete(ok ?? false);
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// One dialog for both sides of pairing. Both people compare the code and
/// confirm; only then do the devices trust each other.
class PairingDialog extends ConsumerStatefulWidget {
  const PairingDialog({super.key, required this.deviceId, required this.deviceName, required this.initiator, this.initialCode});
  final String deviceId;
  final String deviceName;
  final bool initiator;
  final String? initialCode;

  @override
  ConsumerState<PairingDialog> createState() => _PairingDialogState();
}

class _PairingDialogState extends ConsumerState<PairingDialog> {
  StreamSubscription<NodeEvent>? _sub;
  String? _code;
  bool _confirmed = false;
  PairingStage _stage = PairingStage.connecting;
  String? _message;

  @override
  void initState() {
    super.initState();
    _code = widget.initialCode;
    if (_code != null) _stage = PairingStage.showCode;
    final last = ref.read(nodeProvider).pairingState(widget.deviceId);
    if (last != null) {
      _stage = last.stage;
      _code = last.code ?? _code;
      _message = last.message;
    }
    _sub = ref.read(nodeProvider).events.listen((e) {
      if (!mounted) return;
      if (e is PairingProgressEvent && e.deviceId == widget.deviceId) {
        setState(() {
          _stage = e.stage;
          _code = e.code ?? _code;
          _message = e.message;
        });
        if (e.stage == PairingStage.accepted) {
          Future<void>.delayed(const Duration(milliseconds: 900), () {
            if (mounted) Navigator.of(context).pop();
          });
        }
      } else if (e is PairingPromptClosedEvent && e.deviceId == widget.deviceId && _stage != PairingStage.accepted) {
        setState(() {
          if (_stage == PairingStage.showCode || _stage == PairingStage.connecting) _stage = PairingStage.failed;
          _message ??= 'Pairing was cancelled.';
        });
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _answer(bool ok) async {
    final node = ref.read(nodeProvider);
    if (ok) {
      setState(() => _confirmed = true);
      await node.answerPairing(widget.deviceId, true);
    } else {
      await node.answerPairing(widget.deviceId, false);
      if (mounted) Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.fc;
    final name = widget.deviceName;
    final List<Widget> body;
    final List<Widget> actions;
    switch (_stage) {
      case PairingStage.connecting:
        body = [
          Row(children: [
            const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: 12),
            Expanded(child: Text('Connecting to $name…')),
          ]),
        ];
        actions = [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel'))];
      case PairingStage.showCode:
        body = [
          Text(
            widget.initiator
                ? 'Check that $name shows this code. Then confirm on both devices.'
                : '$name wants to pair with this ${deviceWord(ref.read(nodeProvider).kind)}. Check that it shows this code.',
            style: TextStyle(color: c.ink2, height: 1.45),
          ),
          const SizedBox(height: 18),
          Center(child: CodeDigits(_code ?? '------')),
          const SizedBox(height: 18),
          if (_confirmed)
            Row(children: [
              const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: 10),
              Expanded(child: Text('Waiting for $name to confirm…', style: TextStyle(color: c.ink2))),
            ]),
        ];
        actions = [
          TextButton(onPressed: () => _answer(false), child: Text(widget.initiator ? 'Cancel' : 'Decline')),
          FilledButton(onPressed: _confirmed ? null : () => _answer(true), child: const Text('The codes match')),
        ];
      case PairingStage.accepted:
        body = [
          Row(children: [
            Icon(Icons.check_circle, color: c.kelp),
            const SizedBox(width: 10),
            Expanded(child: Text('Paired with $name. From now on they connect by themselves.')),
          ]),
        ];
        actions = [FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done'))];
      case PairingStage.declined || PairingStage.failed:
        body = [Text(_message ?? 'Pairing didn’t finish.', style: TextStyle(color: c.ink2))];
        actions = [FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))];
    }
    return AlertDialog(
      title: Text(_stage == PairingStage.accepted ? 'Paired' : 'Pair with $name'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: body),
      ),
      actions: actions,
    );
  }
}
