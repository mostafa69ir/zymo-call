import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'chat_storage_service.dart';
import 'e2ee_crypto.dart';
import 'e2ee_service.dart';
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
  static Future<String?> send(ChatMessage msg) async {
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
      return "ID ${msg.toId}'s security code has changed, so the message was not sent. "
          'Verify their security code before messaging.';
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
    if (res['ok'] == true) return null;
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

  /// Turns an incoming `new-message` payload into a [ChatMessage].
  /// Messages that fail verification become a visible warning instead.
  static Future<ChatMessage> receive(Map<String, dynamic> data, {required String myId}) async {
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
    final pin = await _e2ee.checkAndPin(fromId, senderKey);
    if (pin == KeyPinStatus.changed) {
      return notice("⚠️ Message blocked: ID $fromId's security code has changed. "
          'Verify their security code before trusting new messages.');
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
      return _fromPayload(payload, id: id, fromId: fromId, toId: toId, timestampMs: timestampMs);
    } on E2eeException {
      return notice('🔒 This message could not be decrypted.');
    }
  }

  /// Downloads and decrypts an encrypted attachment.
  static Future<Uint8List> downloadAttachment(ChatMessage msg) async {
    final response = await http.get(Uri.parse(msg.attachmentUrl!));
    if (response.statusCode != 200) {
      throw Exception('Download failed (${response.statusCode})');
    }
    return E2eeCrypto.decryptFile(response.bodyBytes, msg.attachmentKey!, msg.attachmentNonce!);
  }

  // ---------------------------------------------------------------------------

  static Map<String, dynamic> _toPayload(ChatMessage msg) => {
        'id': msg.id,
        't': msg.text,
        if (msg.hasAttachment)
          'a': {
            'u': msg.attachmentUrl,
            'nm': msg.attachmentName,
            'mt': msg.attachmentMime,
            'sz': msg.attachmentSize,
            if (msg.attachmentKey != null) 'k': msg.attachmentKey,
            if (msg.attachmentNonce != null) 'n': msg.attachmentNonce,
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
    String? url = att?['u']?.toString();
    // Only accept attachments hosted on our own server.
    if (url != null && !url.startsWith('https://call.zymoweb.com/uploads/')) url = null;
    return ChatMessage(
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
    );
  }
}
