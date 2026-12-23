import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../config/webrtc_config.dart';
import 'chat_storage_service.dart';
import 'e2ee_crypto.dart';
import 'e2ee_service.dart';
import 'group_service.dart';
import 'link_preview_service.dart';
import 'signaling_service.dart';

/// Sends and receives chat messages with end-to-end encryption.
///
/// Every message (text, and the details + key of any attachment) is sealed on
/// this device for the recipient's identity key. The server only relays the
/// sealed envelope and can't read it.
class SecureMessaging {
  SecureMessaging._();

  static final E2eeService _e2ee = E2eeService.instance;
  static final SignalingService _signaling = SignalingService.instance;

  /// Encrypts and sends [msg]. Returns null on success, or a message to show
  /// the user explaining why it wasn't sent.
  static Future<String?> send(ChatMessage msg) async => (await sendWithResult(msg)).error;

  /// Like [send], and also says whether the message reached one of the
  /// recipient's open devices right away (for the double tick).
  static Future<({String? error, bool delivered})> sendWithResult(ChatMessage msg) async {
    var delivered = false;
    final error = await _send(msg, (d) => delivered = d);
    return (error: error, delivered: error == null && delivered);
  }

  static Future<String?> _send(ChatMessage msg, void Function(bool delivered) onOk) async {
    if (msg.groupId != null) return _sendGroup(msg, onOk);
    final lookup = await _signaling.fetchIdentityKey(msg.toId);
    if (lookup == null) {
      return 'Not connected. Check your internet and try again.';
    }
    if (!lookup.found) {
      return 'ID ${msg.toId} was not found.';
    }
    final peerKey = lookup.key;
    if (peerKey == null) {
      return 'ID ${msg.toId} needs to update Zymo Call before you can send them messages.';
    }
    final pin = await _e2ee.checkAndPin(msg.toId, peerKey);
    if (pin == KeyPinStatus.changed) {
      await _e2ee.markPending(msg.toId, peerKey);
      return "ID ${msg.toId}'s security code has changed, so the message was not sent. "
          'Tap the shield icon at the top of the chat to review it.';
    }

    final envelope = await E2eeCrypto.seal(
      senderIdentity: await _e2ee.identity,
      fromId: msg.fromId,
      toId: msg.toId,
      recipientKeyB64: peerKey,
      payload: _toPayload(msg),
    );

    final res = await _signaling.sendEncryptedMessage(
      id: msg.id,
      toId: msg.toId,
      timestampMs: msg.timestampMs,
      envelope: envelope,
    );
    if (res == null) return 'Not connected. Check your internet and try again.';
    if (res['ok'] == true) {
      onOk(res['delivered'] == true);
      return null;
    }
    switch (res['error']) {
      case 'RECIPIENT_NOT_UPGRADED':
        return 'ID ${msg.toId} needs to update Zymo Call before you can send them messages.';
      case 'RATE_LIMITED':
        return 'You are sending messages too fast. Please wait a moment.';
      case 'USER_NOT_FOUND':
        return 'ID ${msg.toId} was not found.';
      default:
        return 'Message could not be sent (${res['error'] ?? 'unknown error'}).';
    }
  }

  /// Group message: sealed separately for every other member (each copy can
  /// only be opened by that member), then sent together.
  static Future<String?> _sendGroup(ChatMessage msg, void Function(bool delivered) onOk) async {
    final group = GroupService.instance.byId(msg.groupId);
    if (group == null || !group.hasMember(msg.fromId)) {
      return "You can't send messages to this group because you're no longer a member.";
    }
    final others = group.members.where((m) => m != msg.fromId).toList();
    if (others.isEmpty) return 'There is nobody else in this group yet.';

    final identity = await _e2ee.identity;
    final payload = _toPayload(msg);
    final envelopes = <String, Map<String, dynamic>>{};
    var skipped = 0;
    var offline = false;
    await Future.wait(others.map((memberId) async {
      final lookup = await _signaling.fetchIdentityKey(memberId);
      if (lookup == null) {
        offline = true;
        return;
      }
      final key = lookup.key;
      if (!lookup.found || key == null) {
        skipped++;
        return;
      }
      // A member whose security code changed doesn't get it until reviewed.
      final pin = await _e2ee.checkAndPin(memberId, key);
      if (pin == KeyPinStatus.changed) {
        await _e2ee.markPending(memberId, key);
        skipped++;
        return;
      }
      envelopes[memberId] = await E2eeCrypto.seal(
        senderIdentity: identity,
        fromId: msg.fromId,
        toId: memberId,
        recipientKeyB64: key,
        payload: payload,
      );
    }));
    if (offline && envelopes.isEmpty) return 'Not connected. Check your internet and try again.';
    if (envelopes.isEmpty) return 'Nobody in this group can receive messages right now.';

    final res = await _signaling.sendGroupMessage(
      groupId: group.id,
      id: msg.id,
      timestampMs: msg.timestampMs,
      envelopes: envelopes,
    );
    if (res == null) return 'Not connected. Check your internet and try again.';
    if (res['ok'] != true) {
      switch (res['error']) {
        case 'RATE_LIMITED':
          return 'You are sending messages too fast. Please wait a moment.';
        case 'NOT_A_MEMBER':
          await GroupService.instance.refresh();
          return "You can't send messages to this group because you're no longer a member.";
        default:
          return 'Message could not be sent (${res['error'] ?? 'unknown error'}).';
      }
    }
    final delivered = (res['delivered'] as num?)?.toInt() ?? 0;
    onOk(skipped == 0 && delivered == others.length);
    return null;
  }

  /// Turns an incoming `new-message` payload into a [ChatMessage].
  /// Messages that fail verification become a visible warning instead.
  /// Returns null when the message is held silently because a warning about
  /// the sender's changed security code is already showing.
  static Future<ChatMessage?> receive(Map<String, dynamic> data, {required String myId}) async {
    final id = '${data['id'] ?? ''}';
    final fromId = '${data['fromId'] ?? ''}';
    final toId = '${data['toId'] ?? myId}';
    final timestampMs =
        (data['timestampMs'] as num?)?.toInt() ?? DateTime.now().millisecondsSinceEpoch;
    final enc = data['enc'];

    // Messages queued before encryption existed.
    if (enc is! Map) return ChatMessage.fromJson(data);

    ChatMessage notice(String text) =>
        ChatMessage(id: id, fromId: fromId, toId: toId, text: text, timestampMs: timestampMs);

    final envelope = Map<String, dynamic>.from(enc);
    final senderKey = '${envelope['spk'] ?? ''}';
    if (senderKey.length != 44) return notice('🔒 This message could not be decrypted.');
    final pin = await _e2ee.checkAndPin(fromId, senderKey);
    if (pin == KeyPinStatus.changed) {
      final isNewWarning =
          await _e2ee.holdMessage(fromId, senderKey, Map<String, dynamic>.from(data));
      if (!isNewWarning) return null;
      return ChatMessage(
        id: 'keychange-$fromId-$senderKey',
        fromId: fromId,
        toId: toId,
        text: "⚠️ ID $fromId's security code has changed. Their messages are on hold "
            'until you review the new code (shield icon at the top of the chat).',
        timestampMs: timestampMs,
      );
    }

    try {
      final payload = await E2eeCrypto.open(
        recipientIdentity: await _e2ee.identity,
        fromId: fromId,
        toId: toId,
        envelope: envelope,
      );
      if (payload['id'] != null && '${payload['id']}' != id) {
        throw const E2eeException('ID_MISMATCH');
      }
      final msg = _fromPayload(payload, id: id, fromId: fromId, toId: toId, timestampMs: timestampMs);
      return _checkGroup(msg, outerGroupId: data['groupId']?.toString());
    } on E2eeException {
      return notice('🔒 This message could not be decrypted.');
    }
  }

  // ---------------------------------------------------------------------------
  // Android notifications (app closed): no socket, no changes to saved keys.
  // ---------------------------------------------------------------------------

  /// Opens a message that came inside a push. Returns null when it can't be
  /// shown safely (no saved key for the sender, or the key changed): the
  /// notification then just says that a message arrived.
  static Future<ChatMessage?> openPushedMessage(Map<String, dynamic> data, {required String myId}) async {
    try {
      final fromId = '${data['fromId'] ?? ''}';
      final raw = data['enc'];
      final enc = raw is String ? jsonDecode(raw) : raw;
      if (enc is! Map) return null;
      final envelope = Map<String, dynamic>.from(enc);
      final pinned = await _e2ee.pinnedKeyFor(fromId);
      if (pinned == null || pinned != envelope['spk']) return null;
      final payload = await E2eeCrypto.open(
        recipientIdentity: await _e2ee.identity,
        fromId: fromId,
        toId: myId,
        envelope: envelope,
      );
      final msg = _fromPayload(
        payload,
        id: '${data['messageId'] ?? data['id'] ?? ''}',
        fromId: fromId,
        toId: myId,
        timestampMs: int.tryParse('${data['timestampMs']}') ?? DateTime.now().millisecondsSinceEpoch,
      );
      final gid = msg.groupId;
      if (gid != null) {
        final group = GroupService.instance.byId(gid);
        final outer = data['groupId']?.toString();
        if (group == null || !group.hasMember(fromId) || (outer != null && outer != gid)) {
          return _withoutGroup(msg);
        }
      }
      return msg;
    } catch (_) {
      return null;
    }
  }

  /// Seals [msg] with saved keys only and sends it over HTTPS
  /// (/api/chat/send). For replies typed into a notification while the app is
  /// closed. Returns an error, or null when sent.
  static Future<String?> sendWithoutSocket(ChatMessage msg, Map<String, String> authHeaders) async {
    try {
      final identity = await _e2ee.identity;
      final payload = _toPayload(msg);
      final Map<String, dynamic> body;
      if (msg.groupId != null) {
        final group = GroupService.instance.byId(msg.groupId);
        if (group == null || !group.hasMember(msg.fromId)) return 'Not in this group any more.';
        final envelopes = <String, Map<String, dynamic>>{};
        for (final member in group.members) {
          if (member == msg.fromId) continue;
          final key = await _e2ee.pinnedKeyFor(member);
          if (key == null) continue;
          envelopes[member] = await E2eeCrypto.seal(
            senderIdentity: identity,
            fromId: msg.fromId,
            toId: member,
            recipientKeyB64: key,
            payload: payload,
          );
        }
        if (envelopes.isEmpty) return 'Open the app to send this message.';
        body = {'groupId': msg.groupId, 'id': msg.id, 'timestampMs': msg.timestampMs, 'envelopes': envelopes};
      } else {
        final key = await _e2ee.pinnedKeyFor(msg.toId);
        if (key == null) return 'Open the app to send this message.';
        body = {
          'toId': msg.toId,
          'id': msg.id,
          'timestampMs': msg.timestampMs,
          'enc': await E2eeCrypto.seal(
            senderIdentity: identity,
            fromId: msg.fromId,
            toId: msg.toId,
            recipientKeyB64: key,
            payload: payload,
          ),
        };
      }
      final res = await http
          .post(
            Uri.parse('${WebRtcConfig.signalingServerUrl}/api/chat/send'),
            headers: {'Content-Type': 'application/json', ...authHeaders},
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) return 'Not sent (${res.statusCode}).';
      final json = jsonDecode(res.body) as Map<String, dynamic>;
      return json['ok'] == true ? null : 'Not sent (${json['error']}).';
    } catch (e) {
      return 'Not sent. Check your internet.';
    }
  }

  /// A group message counts as one only if the sender really is in that
  /// group; otherwise it goes to the direct chat with the sender.
  static Future<ChatMessage> _checkGroup(ChatMessage msg, {String? outerGroupId}) async {
    final gid = msg.groupId;
    if (gid == null) return msg;
    if (outerGroupId != null && outerGroupId.isNotEmpty && outerGroupId != gid) {
      return _withoutGroup(msg);
    }
    final groups = GroupService.instance;
    var group = groups.byId(gid);
    if (group == null || !group.hasMember(msg.fromId)) {
      await groups.refresh(); // maybe I was just added
      group = groups.byId(gid);
    }
    if (group != null && group.hasMember(msg.fromId)) return msg;
    // Left groups keep receiving nothing; unknown senders become direct messages.
    if (groups.hasLeft(gid)) return msg;
    return _withoutGroup(msg);
  }

  static ChatMessage _withoutGroup(ChatMessage m) => ChatMessage.fromJson({
        ...m.toJson(),
        'groupId': null,
      });

  /// Accepts [peerId]'s new security code and decrypts the messages that were
  /// held while it waited for review.
  static Future<List<ChatMessage>> acceptNewKey(String peerId, {required String myId}) async {
    final held = await _e2ee.acceptPendingKey(peerId);
    final out = <ChatMessage>[];
    for (final data in held) {
      final msg = await receive(data, myId: myId);
      if (msg != null) out.add(msg);
    }
    return out;
  }

  /// Downloads and decrypts an encrypted attachment.
  static Future<Uint8List> downloadAttachment(ChatMessage msg) async {
    // Same address the app was opened from (e.g. web.zymoweb.com in Iran), so
    // the download isn't blocked as a cross-site request.
    final url = WebRtcConfig.ownFileUrl(msg.attachmentUrl) ?? msg.attachmentUrl!;
    final response = await http.get(Uri.parse(url));
    if (response.statusCode != 200) {
      throw Exception('Download failed (${response.statusCode})');
    }
    return E2eeCrypto.decryptFile(response.bodyBytes, msg.attachmentKey!, msg.attachmentNonce!);
  }

  // ---------------------------------------------------------------------------

  static Map<String, dynamic> _toPayload(ChatMessage msg) => {
        'id': msg.id,
        't': msg.text,
        if (msg.kind != null) 'kd': msg.kind,
        if (msg.targetId != null) 'tg': msg.targetId,
        if (msg.value != null) 'v': msg.value,
        if (msg.forwarded) 'fw': true,
        if (msg.linkPreview != null) 'lp': msg.linkPreview!.toMap(),
        if (msg.groupId != null) 'g': msg.groupId,
        if (msg.hasReply)
          'rp': {
            'i': msg.replyToId,
            't': msg.replyToText ?? '',
            'f': msg.replyToFromId ?? '',
          },
        if (msg.hasAttachment)
          'a': {
            'u': msg.attachmentUrl,
            'nm': msg.attachmentName,
            'mt': msg.attachmentMime,
            'sz': msg.attachmentSize,
            if (msg.attachmentKey != null) 'k': msg.attachmentKey,
            if (msg.attachmentNonce != null) 'n': msg.attachmentNonce,
            if (msg.mediaKind != null) 'mk': msg.mediaKind,
            if (msg.durationMs != null) 'd': msg.durationMs,
          },
      };

  static ChatMessage _fromPayload(
    Map<String, dynamic> payload, {
    required String id,
    required String fromId,
    required String toId,
    required int timestampMs,
  }) {
    final a = payload['a'];
    final att = a is Map ? Map<String, dynamic>.from(a) : null;
    // Only accept attachments hosted on our own server (main or mirror),
    // pointed at whichever of the two works on this network.
    final String? url = WebRtcConfig.ownFileUrl(att?['u']?.toString());
    final rp = payload['rp'] is Map ? Map<String, dynamic>.from(payload['rp'] as Map) : null;
    final kind = payload['kd']?.toString();
    String? clip(Object? v, int max) {
      final t = v?.toString();
      if (t == null) return null;
      return t.length > max ? t.substring(0, max) : t;
    }
    final g = payload['g']?.toString();
    return ChatMessage(
      groupId: g != null && GroupService.isGroupId(g) ? g : null,
      kind: (kind == 'reaction' || kind == 'delete') ? kind : null,
      targetId: clip(payload['tg'], 64),
      value: clip(payload['v'], 16),
      forwarded: payload['fw'] == true,
      linkPreview: payload['lp'] is Map
          ? LinkPreviewData.fromMap(Map<String, dynamic>.from(payload['lp'] as Map))
          : null,
      replyToId: clip(rp?['i'], 64),
      replyToText: clip(rp?['t'], 300),
      replyToFromId: clip(rp?['f'], 16),
      id: id,
      fromId: fromId,
      toId: toId,
      text: '${payload['t'] ?? ''}',
      timestampMs: timestampMs,
      attachmentUrl: url,
      attachmentName: url == null ? null : att?['nm']?.toString(),
      attachmentMime: url == null ? null : att?['mt']?.toString(),
      attachmentSize: url == null ? null : (att?['sz'] as num?)?.toInt(),
      attachmentKey: url == null ? null : att?['k']?.toString(),
      attachmentNonce: url == null ? null : att?['n']?.toString(),
      mediaKind: url == null
          ? null
          : (att?['mk'] == 'voice' || att?['mk'] == 'video_note')
              ? att!['mk'].toString()
              : null,
      durationMs: url == null ? null : (att?['d'] as num?)?.toInt().clamp(0, 3600000).toInt(),
    );
  }
}
