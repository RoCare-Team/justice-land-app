import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

/// The picture's width over its height, as it is shown (turned upright).
double _aspect(RTCVideoValue value) {
  if (value.width <= 0 || value.height <= 0) return 0;
  final sideways = value.rotation % 180 == 90;
  return sideways ? value.height / value.width : value.width / value.height;
}

/// Whether [value] is wider than it is tall.
bool isWideVideo(RTCVideoValue value) => _aspect(value) > 1.1;

/// Whether the other side's picture should be shown whole rather than
/// filling the phone.
///
/// [sharing] is the server saying the other side is showing their screen.
/// Servers that do not say so yet are covered by the picture itself: wide,
/// and as big as a screen (960 px or more across). The browser's camera is
/// asked for 640×360, so a face from a laptop still fills the phone as before.
bool showVideoWhole(RTCVideoValue value, {required bool sharing}) {
  if (sharing) return true;
  if (!isWideVideo(value)) return false;
  final across = value.width > value.height ? value.width : value.height;
  return across >= 960;
}

/// The other person's video, fitted to what it shows.
///
/// A camera fills the space edge to edge, the way WhatsApp shows a face. A
/// shared screen — above all a laptop's, from the browser — is shown whole,
/// with bars above and below: filling a tall phone screen with a 16:9 screen
/// blows it up about 3.5× and cuts off both sides, which is how a shared
/// page used to arrive as "…fied Lawyers". Switches by itself when the other
/// side starts or stops sharing.
class RemoteVideo extends StatelessWidget {
  const RemoteVideo({super.key, required this.renderer, required this.sharing});

  final RTCVideoRenderer renderer;

  /// The other side says it is sharing its screen.
  final bool sharing;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<RTCVideoValue>(
      valueListenable: renderer,
      builder: (context, value, _) => RTCVideoView(
        renderer,
        objectFit: showVideoWhole(value, sharing: sharing)
            ? RTCVideoViewObjectFit.RTCVideoViewObjectFitContain
            : RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
      ),
    );
  }
}
