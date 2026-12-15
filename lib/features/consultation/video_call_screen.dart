import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/common.dart';
import '../../core/widgets/states.dart';
import '../../models/consultation.dart';
import '../../services/consultation_service.dart';
import '../../state/auth_controller.dart';
import '../../state/session_controller.dart';
import '../../state/video_call.dart';
import 'chat_thread.dart';
import 'remote_video.dart';
import 'session_shell.dart';

/// A video consultation.
///
/// A view of the running [VideoCall]: the call itself lives outside this
/// screen, so going back — the phone's button or the arrow — leaves it
/// running in a small floating window over the rest of the app
/// (VideoCallBubble), and a tap on that window brings this screen back.
class VideoCallScreen extends StatefulWidget {
  const VideoCallScreen({super.key, required this.consultationId, this.acceptOnOpen = false});

  final String consultationId;

  /// Opened by the lawyer's Accept: the call sends the accept itself, so the
  /// screen shows at once instead of after the server answers.
  final bool acceptOnOpen;

  @override
  State<VideoCallScreen> createState() => _VideoCallScreenState();
}

class _VideoCallScreenState extends State<VideoCallScreen> {
  late final VideoCall _call;

  @override
  void initState() {
    super.initState();
    _call = VideoCall.open(
      context.read<ConsultationService>(),
      widget.consultationId,
      isAdvocate: context.read<AuthController>().isAdvocate,
      acceptOnOpen: widget.acceptOnOpen,
    )..attach();
  }

  @override
  void dispose() {
    // After this frame: the call may close with it (a request still waiting,
    // or a consultation already over), and this tree still listens to it.
    final call = _call;
    WidgetsBinding.instance.addPostFrameCallback((_) => call.detach());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider<SessionController>.value(
      value: _call.session,
      child: ListenableBuilder(
        listenable: _call,
        builder: (context, _) => _VideoCallView(call: _call),
      ),
    );
  }
}

class _VideoCallView extends StatefulWidget {
  const _VideoCallView({required this.call});

  final VideoCall call;

  @override
  State<_VideoCallView> createState() => _VideoCallViewState();
}

class _VideoCallViewState extends State<_VideoCallView> {
  VideoCall get call => widget.call;

  /// Pinch-to-zoom on a wide picture (a shared screen), so small text on it
  /// can be read; a double tap zooms in where it lands, or back out.
  final _zoom = TransformationController();
  Offset? _doubleTapAt;

  /// Turned sideways with the rotate button, so a shared laptop screen
  /// fills the phone. Android only: on iPhone the app is portrait-only.
  bool _landscape = false;

  /// This side's own camera tile: shrunk with a tap, dragged to any corner,
  /// so it does not sit on top of what the other side is sharing.
  bool _selfSmall = false;
  Alignment _selfCorner = Alignment.bottomRight;
  Offset? _selfDrag;

  bool get _canRotate => defaultTargetPlatform == TargetPlatform.android;

  @override
  void dispose() {
    _zoom.dispose();
    if (_landscape) SystemChrome.setPreferredOrientations(const []);
    super.dispose();
  }

  void _setLandscape(bool on) {
    if (on == _landscape || !mounted) return;
    setState(() => _landscape = on);
    _zoom.value = Matrix4.identity();
    SystemChrome.setPreferredOrientations(
      on ? const [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight] : const [],
    );
  }

  void _toggleZoom() {
    if (_zoom.value.getMaxScaleOnAxis() > 1.01) {
      _zoom.value = Matrix4.identity();
      return;
    }
    const scale = 2.5;
    final at = _doubleTapAt ?? Offset.zero;
    _zoom.value = Matrix4.diagonal3Values(scale, scale, 1)
      ..setTranslationRaw(-at.dx * (scale - 1), -at.dy * (scale - 1), 0);
  }

  /// The picture went back to a camera (sharing stopped): undo the zoom and
  /// the sideways screen that were only there for it.
  void _settle({required bool whole, required bool rotatable}) {
    final zoomed = _zoom.value.getMaxScaleOnAxis() > 1.01;
    if (!(_landscape && !rotatable) && !(zoomed && !whole)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!whole && _zoom.value.getMaxScaleOnAxis() > 1.01) _zoom.value = Matrix4.identity();
      if (!rotatable && _landscape) _setLandscape(false);
    });
  }

  Future<void> _toggleShare() async {
    if (call.startingShare) {
      // iPhone: the picker was closed and iOS did not say so — let a second
      // tap give up waiting for it.
      call.cancelScreenShareStart();
      return;
    }
    if (call.sharingScreen) {
      await call.stopScreenShare();
      return;
    }
    final problem = await call.startScreenShare();
    if (problem != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(problem)));
    }
  }

  /// Back to wherever the call was opened from; the call carries on in the
  /// floating window. Opened with nothing underneath (a notification, the
  /// lawyer's Accept), home is underneath instead.
  void _leave(BuildContext context) {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go(call.isAdvocate ? '/lawyer' : '/');
    }
  }

  /// The chat, the way WhatsApp does it: the chat screen takes this screen's
  /// place and the call shrinks into the floating window over it (this
  /// screen going away is what puts the call there). Came here from that
  /// chat (its camera button, or the window): just go back down to it.
  void _openChat(BuildContext context) {
    final chat = '/consultation/${call.consultationId}/chat';
    final matches = GoRouter.of(context).routerDelegate.currentConfiguration.matches;
    final below = matches.length > 1 ? matches[matches.length - 2].matchedLocation : '';
    if (below.startsWith(chat) && context.canPop()) {
      context.pop();
    } else {
      context.pushReplacement('$chat?call=1');
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<SessionController>();
    final session = controller.session;
    final isAdvocate = call.isAdvocate;

    if (controller.loading && session == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Video consultation')),
        body: const LoadingView(label: 'Opening the session…'),
      );
    }

    if (session == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Video consultation')),
        body: ErrorView(
          message: controller.error ?? 'This consultation could not be opened.',
          onRetry: controller.reload,
        ),
      );
    }

    if (!session.status.isLive) {
      return Scaffold(
        appBar: AppBar(title: const Text('Video consultation')),
        body: Column(
          children: [
            SessionHeader(session: session, viewerIsAdvocate: isAdvocate),
            Expanded(
              child: session.status.isWaiting
                  ? PendingPanel(
                      session: session,
                      viewerIsAdvocate: isAdvocate,
                      busy: controller.sending,
                      onAccept: controller.accept,
                      onReject: controller.reject,
                      onCancel: () async {
                        await controller.cancel();
                        if (context.mounted) context.pop();
                      },
                    )
                  : EndedPanel(session: session, viewerIsAdvocate: isAdvocate),
            ),
          ],
        ),
      );
    }

    return PopScope(
      // The phone's back button: the same as the arrow, so it can also leave
      // a call that was opened with nothing underneath it.
      canPop: context.canPop(),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave(context);
      },
      child: Scaffold(
        backgroundColor: AppColors.secondary,
        body: SafeArea(
          // Rebuilt when the incoming picture changes shape — the other side
          // starting or stopping a screen share.
          child: ValueListenableBuilder<RTCVideoValue>(
            valueListenable: call.remoteRenderer,
            builder: (context, remote, _) {
              // A shared screen: shown whole and zoomable; turned sideways
              // on request when it is also wide (a laptop's).
              final live = call.ready && call.connected;
              final whole = live && showVideoWhole(remote, sharing: call.remoteSharing);
              final rotatable = whole && isWideVideo(remote);
              _settle(whole: whole, rotatable: rotatable);
              return Stack(
                children: [
                  Positioned.fill(child: _stage(session, isAdvocate, whole)),
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 0,
                    child: _topBar(context, session, isAdvocate, rotatable),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: _controls(context, session, controller),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _stage(Consultation session, bool isAdvocate, bool whole) {
    if (call.error.isNotEmpty) {
      return Container(
        color: AppColors.secondary,
        padding: const EdgeInsets.all(28),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.videocam_off_rounded, size: 46, color: Colors.white54),
              const SizedBox(height: 16),
              Text(
                call.error,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70, height: 1.5),
              ),
            ],
          ),
        ),
      );
    }

    if (!call.ready) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: Colors.white),
            SizedBox(height: 16),
            Text('Preparing camera…', style: TextStyle(color: Colors.white70)),
          ],
        ),
      );
    }

    if (!call.connected && !call.connecting) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Avatar(
                name: isAdvocate ? session.userName : session.advocateName,
                size: 88,
              ),
              const SizedBox(height: 18),
              Text(
                isAdvocate ? session.userName : session.advocateName,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                // Both sides join on their own; nothing to wait on but the line.
                (isAdvocate || call.autoStarted) ? 'Connecting…' : 'Ready when you are.',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white60, height: 1.5),
              ),
              const SizedBox(height: 26),
              if (!isAdvocate && !call.autoStarted)
                FilledButton.icon(
                  onPressed: call.startCall,
                  icon: const Icon(Icons.videocam_rounded),
                  label: const Text('Start video call'),
                )
              else if (session.call?.isRinging ?? false) ...[
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () => call.answer(accept: false),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white70,
                        side: const BorderSide(color: Colors.white24),
                      ),
                      icon: const Icon(Icons.call_end_rounded, size: 18),
                      label: const Text('Decline'),
                    ),
                    const SizedBox(width: 12),
                    FilledButton.icon(
                      onPressed: () => call.answer(accept: true),
                      icon: const Icon(Icons.videocam_rounded),
                      label: const Text('Answer'),
                    ),
                  ],
                ),
              ] else
                const SizedBox(
                  height: 26,
                  width: 26,
                  child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white54),
                ),
            ],
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, box) => Stack(
        children: [
          Positioned.fill(
            child: call.connected
                ? _remote(whole)
                : const Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(color: Colors.white),
                        SizedBox(height: 14),
                        Text('Connecting…', style: TextStyle(color: Colors.white70)),
                      ],
                    ),
                  ),
          ),
          if (call.sharingScreen) _sharingBanner(),
          _selfView(box),
        ],
      ),
    );
  }

  /// The other person. A shared screen is shown whole and can be zoomed.
  Widget _remote(bool whole) {
    if (!whole) {
      return RTCVideoView(
        call.remoteRenderer,
        objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
      );
    }
    return GestureDetector(
      onDoubleTapDown: (d) => _doubleTapAt = d.localPosition,
      onDoubleTap: _toggleZoom,
      child: InteractiveViewer(
        transformationController: _zoom,
        minScale: 1,
        maxScale: 5,
        child: SizedBox.expand(
          child: RTCVideoView(
            call.remoteRenderer,
            objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
          ),
        ),
      ),
    );
  }

  Widget _sharingBanner() {
    return Positioned(
      top: 72,
      left: 0,
      right: 0,
      child: Center(
        child: Material(
          color: Colors.black.withOpacity(0.7),
          borderRadius: BorderRadius.circular(24),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.screen_share_rounded, color: Colors.white, size: 18),
                const SizedBox(width: 8),
                const Text(
                  "You're sharing your screen",
                  style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
                ),
                const SizedBox(width: 4),
                TextButton(
                  onPressed: _toggleShare,
                  style: TextButton.styleFrom(foregroundColor: const Color(0xFFFF8A80)),
                  child: const Text('Stop'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// This side's own camera. Tap to shrink or grow it; drag it to any corner.
  Widget _selfView(BoxConstraints box) {
    final landscape = box.maxWidth > box.maxHeight;
    var size = landscape ? const Size(150, 104) : const Size(112, 160);
    if (_selfSmall) size = size * 0.6;

    const side = 14.0;
    const top = 72.0; // clear of the top bar
    final bottom = landscape ? 96.0 : 122.0; // clear of the buttons
    final minX = side;
    final maxX = (box.maxWidth - size.width - side).clamp(minX, double.infinity);
    final minY = top;
    final maxY = (box.maxHeight - size.height - bottom).clamp(minY, double.infinity);

    Offset clamp(Offset p) => Offset(p.dx.clamp(minX, maxX), p.dy.clamp(minY, maxY));
    final corner = Offset(
      _selfCorner.x < 0 ? minX : maxX,
      _selfCorner.y < 0 ? minY : maxY,
    );
    final at = _selfDrag ?? corner;

    final Widget content;
    if (call.sharingScreen) {
      content = Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.screen_share_rounded, color: Colors.white70, size: 28),
                if (!_selfSmall) ...[
                  const SizedBox(height: 6),
                  const Text(
                    'Sharing\nyour screen',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    } else if (call.cameraOn) {
      content = RTCVideoView(
        call.localRenderer,
        mirror: call.frontCamera,
        objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
      );
    } else {
      content = const Center(child: Icon(Icons.videocam_off_rounded, color: Colors.white54));
    }

    return AnimatedPositioned(
      duration: _selfDrag != null ? Duration.zero : const Duration(milliseconds: 180),
      curve: Curves.easeOut,
      left: at.dx,
      top: at.dy,
      width: size.width,
      height: size.height,
      child: Semantics(
        button: true,
        label: _selfSmall ? 'Your camera. Tap to enlarge.' : 'Your camera. Tap to shrink.',
        child: GestureDetector(
          onTap: () => setState(() => _selfSmall = !_selfSmall),
          onPanStart: (_) => setState(() => _selfDrag = at),
          onPanUpdate: (d) => setState(() => _selfDrag = clamp((_selfDrag ?? at) + d.delta)),
          onPanEnd: (_) {
            final p = _selfDrag ?? at;
            setState(() {
              _selfCorner = Alignment(
                p.dx + size.width / 2 < box.maxWidth / 2 ? -1.0 : 1.0,
                p.dy + size.height / 2 < box.maxHeight / 2 ? -1.0 : 1.0,
              );
              _selfDrag = null;
            });
          },
          child: Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.white24),
              color: Colors.black54,
            ),
            child: content,
          ),
        ),
      ),
    );
  }

  Widget _topBar(BuildContext context, Consultation session, bool isAdvocate, bool rotatable) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.black.withOpacity(0.65), Colors.transparent],
        ),
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Keep the call in a small window',
            onPressed: () => _leave(context),
            icon: const Icon(Icons.keyboard_arrow_down_rounded, color: Colors.white),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isAdvocate ? session.userName : session.advocateName,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  session.awaitingCallClock
                      ? 'Connecting…'
                      : session.isResume
                          ? 'Free resume · ${Fmt.clock(session.elapsed)}'
                          : Fmt.clock(session.elapsed),
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ],
            ),
          ),
          // A shared screen is wide: turn the phone's view sideways to fill it.
          if (rotatable && _canRotate)
            IconButton(
              tooltip: _landscape ? 'Back to portrait' : 'Fill the screen (landscape)',
              onPressed: () => _setLandscape(!_landscape),
              icon: Icon(
                _landscape ? Icons.stay_current_portrait_rounded : Icons.screen_rotation_rounded,
                color: Colors.white,
              ),
            ),
        ],
      ),
    );
  }

  Widget _controls(BuildContext context, Consultation session, SessionController controller) {
    final showShare = call.canShareScreen;
    final showChat = session.status.isLive;
    final count = 5 + (showShare ? 1 : 0) + (showChat ? 1 : 0);

    return Container(
      padding: const EdgeInsets.fromLTRB(8, 20, 8, 26),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [Colors.black.withOpacity(0.75), Colors.transparent],
        ),
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          // Seven buttons have to fit a small phone: shrink them to the width,
          // never past 40 (still a comfortable tap) nor beyond 54.
          final size = (box.maxWidth / (count * 1.2)).clamp(40.0, 54.0);
          return Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              _circleButton(
                size: size,
                icon: call.speakerOn ? Icons.volume_up_rounded : Icons.volume_down_rounded,
                label: call.speakerOn ? 'Speaker on' : 'Speaker off',
                active: call.speakerOn,
                onTap: call.toggleSpeaker,
              ),
              _circleButton(
                size: size,
                icon: call.micOn ? Icons.mic_rounded : Icons.mic_off_rounded,
                label: call.micOn ? 'Mute' : 'Unmute',
                active: call.micOn,
                onTap: call.toggleMic,
              ),
              _circleButton(
                size: size,
                icon: call.cameraOn ? Icons.videocam_rounded : Icons.videocam_off_rounded,
                label: call.cameraOn ? 'Turn camera off' : 'Turn camera on',
                active: call.cameraOn,
                onTap: call.toggleCamera,
              ),
              _circleButton(
                size: size,
                icon: Icons.cameraswitch_rounded,
                label: 'Switch camera',
                active: true,
                onTap: call.switchCamera,
              ),
              if (showShare)
                _circleButton(
                  size: size,
                  icon: call.sharingScreen
                      ? Icons.stop_screen_share_rounded
                      : Icons.screen_share_rounded,
                  label: call.sharingScreen ? 'Stop sharing your screen' : 'Share your screen',
                  active: call.connected,
                  highlight: call.sharingScreen,
                  onTap: _toggleShare,
                ),
              // Chat during the call — send a document without hanging up.
              if (showChat)
                InCallChatButton(
                  viewerIsAdvocate: call.isAdvocate,
                  size: size,
                  onOpen: () => _openChat(context),
                ),
              _circleButton(
                size: size,
                icon: Icons.call_end_rounded,
                label: 'End call',
                active: true,
                danger: true,
                onTap: () async {
                  await call.hangUp();
                  if (!context.mounted) return;
                  // Hanging up the video does not end the consultation — the
                  // session is still live and still billing until someone ends it.
                  if (await confirmEndSession(context, session) && context.mounted) {
                    await endSessionOrExplain(context, controller);
                  }
                },
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _circleButton({
    required IconData icon,
    required String label,
    required bool active,
    required VoidCallback onTap,
    double size = 54,
    bool danger = false,
    bool highlight = false,
  }) {
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        label: label,
        child: Material(
          color: danger
              ? AppColors.danger
              : highlight
                  ? Colors.white
                  : active
                      ? Colors.white24
                      : Colors.white10,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: Container(
              height: size,
              width: size,
              alignment: Alignment.center,
              child: Icon(
                icon,
                color: highlight ? AppColors.secondary : Colors.white,
                size: size * 0.44,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
