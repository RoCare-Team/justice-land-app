import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// iPhone screen sharing, as the app sees it.
///
/// iOS shares the whole screen only through a ReplayKit broadcast extension
/// (ios/BroadcastExtension), a separate process the user starts from iOS's
/// own picker. AppDelegate passes on its two signals over
/// `justiceland/broadcast`: "started" — the user tapped Start Broadcast — and
/// "stopped" — sharing ended, perhaps from the red status-bar pill or Control
/// Center rather than from the app.
class ScreenBroadcast {
  ScreenBroadcast._();

  static const _channel = MethodChannel('justiceland/broadcast');
  static final _events = StreamController<String>.broadcast();
  static bool _listening = false;

  /// The wait for the user to start sharing, if one is running.
  static Completer<bool>? _waiting;

  static bool get supported => defaultTargetPlatform == TargetPlatform.iOS;

  static void _listen() {
    if (_listening) return;
    _listening = true;
    _channel.setMethodCallHandler((call) async {
      _events.add(call.method);
    });
  }

  /// "stopped", whenever the broadcast ends.
  static Stream<void> get stopped {
    _listen();
    return _events.stream.where((e) => e == 'stopped');
  }

  /// Waits for the user to tap Start Broadcast in iOS's picker. False if they
  /// close the picker without starting, or [cancelWait] is called.
  ///
  /// iOS says nothing when the picker is closed, so that is read off the app
  /// coming back to the front: starting has a 3-second countdown, so no
  /// "started" a few seconds after that means they did not start.
  static Future<bool> waitForStart() {
    _listen();
    cancelWait();
    final done = Completer<bool>();
    _waiting = done;

    Timer? giveUp;
    StreamSubscription<String>? sub;
    AppLifecycleListener? life;

    void finish(bool started) {
      giveUp?.cancel();
      sub?.cancel();
      life?.dispose();
      if (identical(_waiting, done)) _waiting = null;
      if (!done.isCompleted) done.complete(started);
    }

    sub = _events.stream.listen((e) {
      if (e == 'started') finish(true);
    });
    life = AppLifecycleListener(
      onResume: () {
        giveUp?.cancel();
        giveUp = Timer(const Duration(seconds: 6), () => finish(false));
      },
    );
    giveUp = Timer(const Duration(seconds: 45), () => finish(false));
    // A cancel from cancelWait completes the future directly; tidy up then.
    done.future.then((_) => finish(false));
    return done.future;
  }

  /// Stops waiting (the user tapped the share button again).
  static void cancelWait() {
    final waiting = _waiting;
    _waiting = null;
    if (waiting != null && !waiting.isCompleted) waiting.complete(false);
  }
}
