import 'dart:io';

import 'package:dio/dio.dart';

import '../core/network/api_client.dart';
import '../core/network/endpoints.dart';
import '../models/consultation.dart';
import '../models/json.dart';

/// The consultation lifecycle, spoken to the same endpoints the web client
/// uses.
///
/// Every transition is the server's to make. The app asks — accept, reject,
/// cancel, end — and then renders whatever came back. It never advances a
/// session locally and hopes the server agrees, because the money is settled
/// on those transitions.
class ConsultationService {
  ConsultationService(this._api);

  final ApiClient _api;

  // ── Booking ──────────────────────────────────────────────────────────────

  /// Books a consultation on one channel.
  ///
  /// Nothing is charged here. The session opens PENDING at the lawyer's
  /// per-minute rate, and the bill is the minutes it actually runs. The
  /// booking is refused up front only when the wallet cannot cover a single
  /// minute — better to say so now than to cut a client off thirty seconds in.
  ///
  /// Throws [ApiException] with `isInsufficientBalance` when the wallet is too
  /// low, or `isAdvocateOffline` when the lawyer has switched off.
  Future<Consultation> book({
    required String advocateId,
    required ConsultationType type,
  }) async {
    final data = await _api.post(Endpoints.consultationCreate, body: {
      'advocateId': advocateId,
      'type': type.wire,
    });
    return Consultation.fromJson(J.map(J.map(data)['session']));
  }

  /// Reconnects leftover time from an earlier session — free, no new charge.
  /// Each channel only sees its own leftover: phone minutes never come back as
  /// a chat.
  Future<Consultation> resume({
    required String advocateId,
    required String fromSessionId,
  }) async {
    final data = await _api.post(Endpoints.consultationCreate, body: {
      'advocateId': advocateId,
      'resumeFrom': fromSessionId,
    });
    return Consultation.fromJson(J.map(J.map(data)['session']));
  }

  /// Is there leftover time with this lawyer that can be claimed right now?
  Future<ResumableSession?> resumable({
    required String advocateId,
    required ConsultationType type,
  }) async {
    final data = await _api.get(Endpoints.resumable, query: {
      'advocateId': advocateId,
      'type': type.wire,
    });
    final raw = J.map(data)['resumable'];
    if (raw == null) return null;
    return ResumableSession.fromJson(J.map(raw));
  }

  // ── Reading ──────────────────────────────────────────────────────────────

  /// Polls one session — status, clock, and the call's ringing state.
  Future<Consultation> read(String id) async {
    final data = await _api.get(Endpoints.consultation(id));
    return Consultation.fromJson(J.map(J.map(data)['session']));
  }

  /// The lawyer's live inbox — pending requests and anything active.
  ///
  /// Calling this is also the presence heartbeat: a lawyer whose app is
  /// polling is a lawyer who is online. That is why the dashboard keeps it
  /// running rather than fetching once.
  Future<List<Consultation>> inbox() async {
    final data = await _api.get(Endpoints.consultationInbox);
    return J.models(J.map(data)['sessions'], Consultation.fromJson);
  }

  /// The signed-in participant's own consultation history.
  ///
  /// Same route as the inbox with `scope=mine`, which is the server's own
  /// distinction: without it you get the lawyer's live feed, with it you get
  /// whichever history belongs to whoever is signed in.
  Future<List<Consultation>> history() async {
    final data = await _api.get(
      Endpoints.consultationInbox,
      query: Endpoints.consultationHistoryQuery,
    );
    return J.models(J.map(data)['consultations'], Consultation.fromJson);
  }

  /// The saved transcript of an ended session.
  Future<List<ChatMessage>> transcript(String id) async {
    final data = await _api.get(Endpoints.consultationTranscript(id));
    final map = J.map(data);
    return J.models(map['messages'] ?? data, ChatMessage.fromJson);
  }

  // ── Transitions ──────────────────────────────────────────────────────────

  /// Lawyer accepts a pending request. This is where the clock starts.
  Future<Consultation> accept(String id) => _act(id, 'accept');

  /// Lawyer declines. Nothing is charged.
  Future<Consultation> reject(String id) => _act(id, 'reject');

  /// Client withdraws a request the lawyer has not answered yet.
  Future<Consultation> cancel(String id) => _act(id, 'cancel');

  /// Either side hangs up. The server bills the minutes actually used and
  /// records whatever is left over, which the client can reclaim free for the
  /// next 24 hours.
  Future<Consultation> end(String id) => _act(id, 'end');

  Future<Consultation> _act(String id, String action) async {
    final data = await _api.patch(
      Endpoints.consultation(id),
      body: {'action': action},
    );
    return Consultation.fromJson(J.map(J.map(data)['session']));
  }

  /// Removes the consultation from the caller's own list. The other
  /// participant's history and the money ledger are untouched.
  Future<void> hide(String id) async {
    await _api.delete(Endpoints.consultation(id));
  }

  // ── Chat ─────────────────────────────────────────────────────────────────

  /// Posts a message into a live session and returns the session with it
  /// appended, so the thread stays the server's version rather than a local
  /// guess that might not have landed.
  Future<Consultation> sendMessage(String id, String text) async {
    final data = await _api.post(
      Endpoints.consultationMessages(id),
      body: {'text': text},
    );
    return Consultation.fromJson(J.map(J.map(data)['session']));
  }

  /// Sends a document or photo into a live session's chat and returns the
  /// session with it appended. [onProgress] gets 0.0–1.0 as the bytes go up.
  Future<Consultation> sendAttachment(
    String id, {
    required String path,
    required String name,
    String caption = '',
    void Function(double progress)? onProgress,
  }) async {
    final form = FormData.fromMap({
      'file': await MultipartFile.fromFile(path, filename: name),
      if (caption.trim().isNotEmpty) 'caption': caption.trim(),
    });
    final data = await _api.upload(
      Endpoints.consultationAttachments(id),
      form: form,
      onSendProgress: onProgress == null
          ? null
          : (sent, total) {
              if (total > 0) onProgress(sent / total);
            },
    );
    return Consultation.fromJson(J.map(J.map(data)['session']));
  }

  /// Tells the other side this one is typing. Fire-and-forget: a lost
  /// "typing" is not worth an error.
  Future<void> typing(String id) async {
    await _api.post(Endpoints.consultationTyping(id), body: const {});
  }

  /// Everything received up to [upTo] has been read — the other side's
  /// blue ticks.
  Future<void> markRead(String id, DateTime upTo) async {
    await _api.post(Endpoints.consultationRead(id), body: {'upTo': upTo.toUtc().toIso8601String()});
  }

  // ── Video call signalling ────────────────────────────────────────────────
  // Only the handshake goes through the server. Once the two peers connect,
  // audio and video flow directly between the devices.

  /// Reads the other side's description and any ICE candidates newer than
  /// [since].
  ///
  /// The server nests the call — `{ call: { id, status, offer, answer },
  /// candidates, nextSince }` — and reading it flat left the offer and answer
  /// always empty: the lawyer never answered, the client never connected, and
  /// both sat on "Connecting…". The two halves are merged here.
  ///
  /// `shareFit=contain` tells the server this app shows a shared screen whole
  /// (RemoteVideo) instead of cropping it to fill the phone. The browser then
  /// sends the screen as it is, at full resolution, rather than redrawing it
  /// smaller onto a tall, phone-shaped picture as it does for older app
  /// versions. A server that does not know the flag ignores it.
  Future<CallState> callState(String id, {int since = 0}) async {
    final data = await _api.get(
      Endpoints.consultationCall(id),
      query: {'since': since, 'shareFit': 'contain'},
    );
    final map = J.map(data);
    final call = J.map(map['call']);
    return CallState.fromJson({
      ...call,
      'candidates': map['candidates'] ?? call['candidates'],
      'cursor': map['nextSince'] ?? map['cursor'] ?? since,
    });
  }

  /// The client rings — same direction as the booking itself.
  Future<CallState> startCall(String id) => _call(id, {'action': 'start'});

  /// The lawyer answers the ring.
  Future<CallState> answerCall(String id, {required bool accept}) =>
      _call(id, {'action': accept ? 'accept' : 'reject'});

  /// The call's audio/video is really flowing. The server starts the paid clock
  /// from this moment (the first report wins), so the seconds spent ringing and
  /// connecting are not billed. Safe to send from both sides, and again on a
  /// reconnect.
  Future<void> callConnected(String id) => _api.post(Endpoints.consultationCall(id), body: {'action': 'connected'});

  /// Either side hangs up. `failed` distinguishes a connection that never came
  /// up from a deliberate hang-up.
  Future<CallState> endCall(String id, {bool failed = false}) =>
      _call(id, {'action': 'end', 'reason': failed ? 'failed' : 'hangup'});

  /// Pushes one piece of the handshake: an offer, an answer, or a candidate.
  Future<CallState> signal(
    String id, {
    required String callId,
    String? offer,
    String? answer,
    String? candidate,
  }) =>
      _call(id, {
        'action': 'signal',
        'callId': callId,
        if (offer != null) 'offer': offer,
        if (answer != null) 'answer': answer,
        if (candidate != null) 'candidate': candidate,
      });

  /// This side started or stopped showing its screen, so the other side can
  /// show it whole (the browser reads it as `remoteSharing`).
  Future<void> callSharing(String id, {required String callId, required bool sharing}) =>
      _api.post(
        Endpoints.consultationCall(id),
        body: {'action': 'share', 'callId': callId, 'sharing': sharing},
      );

  Future<CallState> _call(String id, Map<String, dynamic> body) async {
    final data = await _api.post(Endpoints.consultationCall(id), body: body);
    final map = J.map(data);
    return CallState.fromJson(J.map(map['call'] ?? map));
  }

  /// STUN/TURN servers for the peer connection. A call across mobile networks
  /// usually needs the TURN relay, so this is fetched rather than hardcoded.
  Future<List<Map<String, dynamic>>> iceServers() async {
    final data = await _api.get(Endpoints.webrtcIce);
    final map = J.map(data);
    final servers = map['iceServers'] ?? map['servers'] ?? data;
    return J.mapList(servers);
  }

  /// How much of a recording goes up in one request. The server is behind a
  /// host that refuses bodies much past 4.5 MB, and a long call's audio is
  /// bigger than that — so it is sent in parts, using the same `startIndex`
  /// protocol the web client streams with.
  static const int _uploadPartBytes = 2 * 1024 * 1024;

  /// Uploads one call attempt's recording. Best-effort by design — a failed
  /// upload must never surface as a failed call, so callers swallow errors
  /// from this rather than showing them.
  Future<void> uploadRecording(
    String consultationId, {
    required String callId,
    required String filePath,
    String mimeType = 'audio/mp4',
  }) async {
    final bytes = await File(filePath).readAsBytes();
    if (bytes.isEmpty) return;

    final path = Endpoints.consultationRecording(consultationId);
    var index = 0;
    for (var at = 0; at < bytes.length; at += _uploadPartBytes) {
      final end = at + _uploadPartBytes < bytes.length ? at + _uploadPartBytes : bytes.length;
      final part = bytes.sublist(at, end);
      final form = FormData.fromMap({
        'callId': callId,
        // The parts of one file, in order: 0 starts it, each later part
        // follows on. The server joins them back into the same recording.
        'startIndex': '$index',
        'chunkCount': '1',
        'file': MultipartFile.fromBytes(
          part,
          filename: '$callId.m4a',
          contentType: DioMediaType.parse(mimeType),
        ),
      });
      await _api.upload(path, form: form);
      index += 1;
    }
  }
}
