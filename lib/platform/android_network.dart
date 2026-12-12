import 'dart:io';

import 'package:flutter/services.dart';
import 'package:logging/logging.dart';

final _log = Logger('android');

/// Android-only glue implemented in MainActivity.kt:
///  * requests ACCESS_LOCAL_NETWORK on Android 17+ (target SDK 37), without
///    which UDP fails with EPERM and TCP to LAN addresses times out;
///  * holds a Wi-Fi multicast lock so broadcast/mDNS packets are delivered;
///  * reports connectivity changes so discovery restarts right away;
///  * holds Wi-Fi locks and a CPU wake lock while files move, so power saving
///    does not throttle or pause transfers, on screen or off;
///  * runs a foreground service (KeepAliveService.kt) on request, so Ferry
///    keeps its connections and transfers when it leaves the screen.
class AndroidNetwork {
  static const _channel = MethodChannel('app.ferry/network');

  static Future<bool> prepare({void Function()? onNetworkChanged}) async {
    if (!Platform.isAndroid) return true;
    try {
      if (onNetworkChanged != null) {
        _channel.setMethodCallHandler((call) async {
          if (call.method == 'networkChanged') onNetworkChanged();
        });
      }
      final granted = await _channel.invokeMethod<bool>('requestLocalNetwork') ?? true;
      await _channel.invokeMethod<void>('acquireMulticastLock');
      return granted;
    } on PlatformException catch (e) {
      _log.warning('Android network setup failed: $e');
      return false;
    } on MissingPluginException {
      return true;
    }
  }

  static Future<void> setHighPerformance(bool on) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('setHighPerformance', on);
    } on PlatformException catch (e) {
      _log.fine('Wi-Fi lock unavailable: $e');
    } on MissingPluginException {
      // Older build of the Android side.
    }
  }

  /// Starts, updates or stops the background service and its notification.
  /// True while it runs. Android 12+ refuses to start it while Ferry is in
  /// the background; the caller tries again when Ferry is back on screen.
  static Future<bool> setKeepAlive({required bool on, String title = 'Ferry', String text = ''}) async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('setKeepAlive', {'on': on, 'title': title, 'text': text}) ?? false;
    } on PlatformException catch (e) {
      _log.warning('Background service unavailable: $e');
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
