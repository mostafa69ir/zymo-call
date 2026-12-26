import 'dart:async';
import 'dart:convert';

import 'package:camera/camera.dart' show CameraPreview;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import '../config/webrtc_config.dart';
import '../services/chat_storage_service.dart';
import '../services/contacts_service.dart';
import '../services/e2ee_crypto.dart';
import '../services/e2ee_service.dart';
import '../services/block_service.dart';
import '../services/file_saver_service.dart';
import '../services/group_service.dart';
import '../services/message_notifications.dart';
import '../services/link_preview_service.dart';
import '../services/media/recorded_media.dart';
import '../services/media/video_note_recorder.dart';
import '../services/media/voice_recorder.dart';
import '../services/secure_messaging.dart';
import '../services/signaling_service.dart';
import '../services/profile_service.dart';
import '../theme/app_theme.dart';
import '../widgets/emoji_panel.dart';
import 'group_info_screen.dart';
import '../widgets/link_widgets.dart';
import '../widgets/media_message_bubbles.dart';
import '../widgets/no_browser_menu.dart';
import '../widgets/report_dialog.dart';
import '../widgets/zymo_avatar.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen({
    super.key,
    required this.myPersonalId,
    required this.peerPersonalId,
    required this.onStartCall,
    this.embedded = false,
    this.onBack,
  });

  final String myPersonalId;
  final String peerPersonalId;
  final void Function(String targetId, {required bool isVideo}) onStartCall;
  final bool embedded;

  /// Embedded next to the side rail without the list: back arrow to the list.
  final VoidCallback? onBack;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final TextEditingController _inputController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final ChatStorageService _storage = ChatStorageService.instance;
  final ContactsService _contacts = ContactsService.instance;
  final SignalingService _signaling = SignalingService.instance;
  final Uuid _uuid = const Uuid();

  bool _isUploading = false;
  final E2eeService _e2ee = E2eeService.instance;

  /// The peer's new security code, when it changed and waits for review.
  String? _pendingPeerKey;

  /// Search inside this chat (magnifier in the header), like WhatsApp.
  bool _searching = false;
  String _searchQuery = '';

  /// The message the next one replies to (swipe right or "Reply").
  ChatMessage? _replyTo;

  // "typing…" / "online" / "last seen" of the peer, in the header.
  bool _peerTyping = false;
  bool? _peerOnline;
  int? _peerLastSeenMs;
  Timer? _peerTypingTimer;
  Timer? _presenceTimer;
  StreamSubscription<Map<String, dynamic>>? _typingSub;
  StreamSubscription<Map<String, dynamic>>? _presenceSub;

  // My own "typing…" sent to the peer.
  DateTime _lastTypingSent = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _typingOffTimer;

  static const List<String> _quickReactions = ['👍', '❤️', '😂', '😮', '😢', '🙏'];
  static const int _maxUploadBytes = 10 * 1024 * 1024; // 10 MB
  static const int _maxMediaBytes = 20 * 1024 * 1024; // voice / video messages
  static const Duration _maxVoice = Duration(minutes: 10);
  static const Duration _maxVideoNote = Duration(seconds: 60);

  // Voice and video messages: hold the mic (or camera) button to record,
  // release to send, slide left to cancel, slide up to lock. Tap to switch
  // between voice and video, like WhatsApp.
  bool _hasText = false;
  bool _showEmoji = false;

  // Link preview above the message box while a link is being typed.
  String? _previewUrl; // link the preview belongs to
  LinkPreviewData? _composerPreview;
  bool _previewLoading = false;
  String? _dismissedPreviewUrl;
  Timer? _previewTimer;
  final FocusNode _inputFocus = FocusNode();
  bool _videoMode = false;
  bool _recording = false;
  bool _recStarting = false;
  bool _recLocked = false;
  bool _recAbort = false;
  DateTime? _pressAt;
  Offset? _pressOrigin;
  double _slideX = 0;
  Timer? _holdTimer;
  Timer? _recTimer;
  DateTime? _recStartedAt;
  Duration _recElapsed = Duration.zero;
  VoiceRecorder? _voiceRec;
  VideoNoteRecorder? _videoRec;

  @override
  void initState() {
    super.initState();
    _storage.setActivePeer(widget.peerPersonalId);
    MessageNotifications.clearFor(widget.peerPersonalId);
    _inputController.addListener(_onTextControllerChanged);
    _storage.changes.addListener(_onMessagesChanged);
    _contacts.changes.addListener(_onMessagesChanged);
    ProfileService.instance.changes.addListener(_onMessagesChanged);
    GroupService.instance.changes.addListener(_onMessagesChanged);
    BlockService.instance.changes.addListener(_onMessagesChanged);
    _e2ee.changes.addListener(_refreshPendingKey);
    _refreshPendingKey();
    _typingSub = _signaling.typingEvents.stream.listen(_onPeerTyping);
    _presenceSub = _signaling.presenceEvents.stream.listen(_onPresence);
    _watchPresence();
    // Watching is per connection: renew it now and then (reconnects drop it).
    _presenceTimer = Timer.periodic(const Duration(seconds: 45), (_) => _watchPresence());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollToBottom();
      _sendReadReceipts();
    });
  }

  /// Group chats use the key "g:<groupId>" instead of a Personal ID.
  String? get _groupId => GroupService.idFromKey(widget.peerPersonalId);
  bool get _isGroup => _groupId != null;
  ZymoGroup? get _group => GroupService.instance.byId(_groupId);
  bool get _canSend => !_isGroup || (_group?.hasMember(widget.myPersonalId) ?? false);
  bool get _isBlocked => !_isGroup && BlockService.instance.isBlocked(widget.peerPersonalId);

  Future<void> _toggleBlock() async {
    final name = _contacts.displayNameFor(widget.peerPersonalId);
    final block = !_isBlocked;
    if (block) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Block $name?'),
          content: const Text(
            "Blocked people can't call you or send you messages, and won't see when you're online. "
            "They aren't told that you blocked them.",
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Block'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    final error = await BlockService.instance.setBlocked(widget.peerPersonalId, block);
    if (!mounted) return;
    _showSnack(error ?? (block ? '$name is blocked' : '$name is unblocked'));
  }

  void _report() {
    showReportDialog(
      context,
      target: widget.peerPersonalId,
      name: _contacts.displayNameFor(widget.peerPersonalId),
      recent: _storage.messagesFor(widget.peerPersonalId),
    );
  }

  /// Removes this chat's messages from this device (like WhatsApp's "Clear
  /// chat" / "Delete chat"); the other person keeps theirs.
  Future<void> _deleteChat({required bool close}) async {
    final name = _contacts.displayNameFor(widget.peerPersonalId);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(close ? 'Delete this chat?' : 'Clear this chat?'),
        content: Text(
          close
              ? 'All messages with $name will be removed from this device and the chat leaves your list.'
              : 'All messages with $name will be removed from this device.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(close ? 'Delete chat' : 'Clear chat'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    _attachmentCache.clear();
    await _storage.deleteConversation(widget.peerPersonalId);
    if (!mounted || !close) return;
    if (widget.onBack != null) {
      widget.onBack!();
    } else if (!widget.embedded) {
      Navigator.of(context).maybePop();
    }
  }

  void _openGroupInfo() {
    final id = _groupId;
    if (id == null) return;
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => GroupInfoScreen(groupId: id, myPersonalId: widget.myPersonalId),
    ));
  }

  Future<void> _watchPresence() async {
    if (_isGroup) return;
    final peer = widget.peerPersonalId;
    final res = await _signaling.watchPresence(peer);
    if (res != null && res['ok'] == true) _onPresence(res);
  }

  void _onPresence(Map<String, dynamic> data) {
    if (!mounted || data['personalId']?.toString() != widget.peerPersonalId) return;
    setState(() {
      _peerOnline = data['online'] == true;
      _peerLastSeenMs = (data['lastSeenMs'] as num?)?.toInt();
      if (_peerOnline != true) _peerTyping = false;
    });
  }

  void _onPeerTyping(Map<String, dynamic> data) {
    if (!mounted || data['fromId']?.toString() != widget.peerPersonalId) return;
    final on = data['on'] == true;
    _peerTypingTimer?.cancel();
    // If the "stopped" signal gets lost, stop showing it after a while.
    if (on) _peerTypingTimer = Timer(const Duration(seconds: 6), () => _onPeerTyping({'fromId': widget.peerPersonalId, 'on': false}));
    setState(() {
      _peerTyping = on;
      if (on) _peerOnline = true;
    });
  }

  void _onInputChanged(String text) {
    if (_isGroup) return; // no "typing…" in groups
    final peer = widget.peerPersonalId;
    if (text.trim().isEmpty) {
      _stopTyping();
      return;
    }
    final now = DateTime.now();
    if (now.difference(_lastTypingSent) > const Duration(seconds: 3)) {
      _lastTypingSent = now;
      _signaling.sendTyping(peer, true);
    }
    _typingOffTimer?.cancel();
    _typingOffTimer = Timer(const Duration(seconds: 4), _stopTyping);
  }

  void _stopTyping() {
    _typingOffTimer?.cancel();
    if (_lastTypingSent.millisecondsSinceEpoch == 0) return;
    _lastTypingSent = DateTime.fromMillisecondsSinceEpoch(0);
    if (!_isGroup) _signaling.sendTyping(widget.peerPersonalId, false);
  }

  /// Blue ticks on the other side: tells the peer which of their messages I saw.
  Future<void> _sendReadReceipts() async {
    final peer = widget.peerPersonalId;
    if (_isGroup || _storage.activeOpenPeerId != peer) return;
    final ids = await _storage.takeUnackedIncoming(peer);
    if (ids.isNotEmpty) _signaling.sendReceipt(peer, ids, 'read');
  }

  Future<void> _refreshPendingKey() async {
    if (_isGroup) return;
    final peer = widget.peerPersonalId;
    final pending = await _e2ee.pendingKeyFor(peer);
    if (!mounted || peer != widget.peerPersonalId) return;
    if (pending != _pendingPeerKey) setState(() => _pendingPeerKey = pending);
  }

  @override
  void didUpdateWidget(covariant ChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.peerPersonalId != widget.peerPersonalId) {
      if (!GroupService.isGroupKey(oldWidget.peerPersonalId)) {
        _signaling.sendTyping(oldWidget.peerPersonalId, false);
      }
      _storage.setActivePeer(widget.peerPersonalId);
      MessageNotifications.clearFor(widget.peerPersonalId);
      _pendingPeerKey = null;
      _replyTo = null;
      _peerTyping = false;
      _peerOnline = null;
      _peerLastSeenMs = null;
      _watchPresence();
      WidgetsBinding.instance.addPostFrameCallback((_) => _sendReadReceipts());
      _refreshPendingKey();
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
    }
  }

  @override
  void dispose() {
    if (_storage.activeOpenPeerId == widget.peerPersonalId) {
      _storage.setActivePeer(null);
    }
    _storage.changes.removeListener(_onMessagesChanged);
    _contacts.changes.removeListener(_onMessagesChanged);
    ProfileService.instance.changes.removeListener(_onMessagesChanged);
    GroupService.instance.changes.removeListener(_onMessagesChanged);
    BlockService.instance.changes.removeListener(_onMessagesChanged);
    _e2ee.changes.removeListener(_refreshPendingKey);
    _stopTyping();
    _typingSub?.cancel();
    _presenceSub?.cancel();
    _presenceTimer?.cancel();
    _peerTypingTimer?.cancel();
    _holdTimer?.cancel();
    _recTimer?.cancel();
    _previewTimer?.cancel();
    _voiceRec?.cancel();
    _videoRec?.cancel();
    _inputController.removeListener(_onTextControllerChanged);
    _inputFocus.dispose();
    _inputController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onMessagesChanged() {
    if (!mounted) return;
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollToBottom();
      _sendReadReceipts();
    });
  }

  void _scrollToBottom() {
    if (!_scrollController.hasClients) return;
    _scrollController.animateTo(
      _scrollController.position.maxScrollExtent,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  void _showSnack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(text),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
        ),
      );
  }

  Future<void> _sendMessage() async {
    final text = _inputController.text.trim();
    if (text.isEmpty) return;

    // The preview goes with the message only if its link is still in it.
    final preview = _composerPreview != null &&
            LinkPreviewService.findLinks(text).any((l) => l.url == _composerPreview!.url)
        ? _composerPreview
        : null;
    _inputController.clear();
    _stopTyping();
    final reply = _replyTo;
    setState(() {
      _replyTo = null;
      _composerPreview = null;
      _previewUrl = null;
      _previewLoading = false;
      _dismissedPreviewUrl = null;
    });
    final msg = ChatMessage(
      id: _uuid.v4(),
      fromId: widget.myPersonalId,
      toId: widget.peerPersonalId,
      groupId: _groupId,
      text: text,
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      replyToId: reply?.id,
      replyToText: reply == null ? null : _quoteText(reply),
      replyToFromId: reply?.fromId,
      linkPreview: preview,
    );

    // Encrypted on this device; only the recipient can read it.
    final result = await SecureMessaging.sendWithResult(msg);
    if (result.error != null) {
      if (_inputController.text.isEmpty) _inputController.text = text;
      if (reply != null && mounted) setState(() => _replyTo = reply);
      _showSnack(result.error!);
      return;
    }
    await _storage.addMessage(
      msg.copyWith(status: result.delivered ? 'delivered' : 'sent'),
      myPersonalId: widget.myPersonalId,
    );
  }

  /// Short text of [msg] for a reply quote.
  String _quoteText(ChatMessage msg) {
    final t = msg.previewText.replaceAll('\n', ' ');
    return t.length > 200 ? '${t.substring(0, 200)}…' : t;
  }

  String _nameFor(String personalId) =>
      personalId == widget.myPersonalId ? 'You' : _contacts.displayNameFor(personalId);

  /// Sends a reaction / delete for [target] (encrypted like any message).
  Future<String?> _sendControl(String kind, ChatMessage target, {String? value}) {
    return SecureMessaging.send(ChatMessage(
      id: _uuid.v4(),
      fromId: widget.myPersonalId,
      toId: widget.peerPersonalId,
      groupId: _groupId,
      text: '',
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      kind: kind,
      targetId: target.id,
      value: value,
    ));
  }

  Future<void> _react(ChatMessage msg, String emoji) async {
    final mine = msg.reactions[widget.myPersonalId];
    final next = mine == emoji ? '' : emoji; // the same emoji again removes it
    final error = await _sendControl('reaction', msg, value: next);
    if (error != null) {
      _showSnack(error);
      return;
    }
    await _storage.updateMessage(widget.peerPersonalId, msg.id, (m) {
      final r = Map<String, String>.from(m.reactions);
      if (next.isEmpty) {
        r.remove(widget.myPersonalId);
      } else {
        r[widget.myPersonalId] = next;
      }
      return m.copyWith(reactions: r);
    });
  }

  void _startReply(ChatMessage msg) {
    if (msg.deleted || msg.id.startsWith('call-')) return;
    HapticFeedback.selectionClick();
    setState(() => _replyTo = msg);
  }

  Future<void> _confirmDelete(ChatMessage msg) async {
    final isMe = msg.fromId == widget.myPersonalId;
    final choice = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete message?'),
        actions: [
          if (isMe && !msg.deleted)
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop('everyone'),
              child: const Text('Delete for everyone'),
            ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop('me'),
            child: const Text('Delete for me'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
    if (choice == 'me') {
      await _storage.deleteLocal(widget.peerPersonalId, msg.id);
    } else if (choice == 'everyone') {
      final error = await _sendControl('delete', msg);
      if (error != null) {
        _showSnack(error);
        return;
      }
      await _storage.updateMessage(
          widget.peerPersonalId, msg.id, (m) => m.copyWith(deleted: true));
    }
  }

  Future<void> _forward(ChatMessage msg) async {
    final peers = <String>{
      ..._storage.getSummaries().map((c) => c.peerId),
      ..._contacts.getAll().map((c) => c.personalId),
    }.where((id) =>
            id != widget.myPersonalId &&
            (!GroupService.isGroupKey(id) || GroupService.instance.byKey(id) != null)).toList();
    if (peers.isEmpty) {
      _showSnack('No chats to forward to yet.');
      return;
    }
    final target = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text('Forward to…', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
            ),
            for (final id in peers)
              ListTile(
                leading: ZymoAvatar(personalId: id),
                title: Text(_contacts.displayNameFor(id)),
                subtitle: Text(GroupService.isGroupKey(id) ? 'Group' : 'ID $id'),
                onTap: () => Navigator.of(sheetContext).pop(id),
              ),
          ],
        ),
      ),
    );
    if (target == null) return;
    final copy = ChatMessage(
      id: _uuid.v4(),
      fromId: widget.myPersonalId,
      toId: target,
      groupId: GroupService.idFromKey(target),
      text: msg.text,
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      attachmentUrl: msg.attachmentUrl,
      attachmentName: msg.attachmentName,
      attachmentMime: msg.attachmentMime,
      attachmentSize: msg.attachmentSize,
      attachmentKey: msg.attachmentKey,
      attachmentNonce: msg.attachmentNonce,
      mediaKind: msg.mediaKind,
      durationMs: msg.durationMs,
      linkPreview: msg.linkPreview,
      forwarded: true,
    );
    final result = await SecureMessaging.sendWithResult(copy);
    if (result.error != null) {
      _showSnack(result.error!);
      return;
    }
    await _storage.addMessage(
      copy.copyWith(status: result.delivered ? 'delivered' : 'sent'),
      myPersonalId: widget.myPersonalId,
    );
    _showSnack('Forwarded to ${_contacts.displayNameFor(target)}');
  }

  /// Long press on a message: reactions on top, actions below (like WhatsApp).
  Future<void> _showMessageActions(ChatMessage msg) async {
    if (msg.id.startsWith('call-')) {
      await _confirmDelete(msg);
      return;
    }
    HapticFeedback.mediumImpact();
    final mine = msg.reactions[widget.myPersonalId];
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!msg.deleted)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    for (final e in _quickReactions)
                      InkWell(
                        borderRadius: BorderRadius.circular(24),
                        onTap: () => Navigator.of(sheetContext).pop('react:$e'),
                        child: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: mine == e ? AppTheme.emerald.withValues(alpha: 0.2) : null,
                          ),
                          child: Text(e, style: const TextStyle(fontSize: 26)),
                        ),
                      ),
                  ],
                ),
              ),
            if (!msg.deleted)
              ListTile(
                leading: const Icon(Icons.reply_rounded),
                title: const Text('Reply'),
                onTap: () => Navigator.of(sheetContext).pop('reply'),
              ),
            if (!msg.deleted && msg.text.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.copy_rounded),
                title: const Text('Copy'),
                onTap: () => Navigator.of(sheetContext).pop('copy'),
              ),
            if (!msg.deleted)
              ListTile(
                leading: const Icon(Icons.forward_rounded),
                title: const Text('Forward'),
                onTap: () => Navigator.of(sheetContext).pop('forward'),
              ),
            ListTile(
              leading: const Icon(Icons.delete_outline_rounded, color: Colors.redAccent),
              title: const Text('Delete', style: TextStyle(color: Colors.redAccent)),
              onTap: () => Navigator.of(sheetContext).pop('delete'),
            ),
          ],
        ),
      ),
    );
    if (action == null || !mounted) return;
    if (action.startsWith('react:')) {
      await _react(msg, action.substring(6));
    } else if (action == 'reply') {
      _startReply(msg);
    } else if (action == 'copy') {
      await Clipboard.setData(ClipboardData(text: msg.text));
      _showSnack('Message copied');
    } else if (action == 'forward') {
      await _forward(msg);
    } else if (action == 'delete') {
      await _confirmDelete(msg);
    }
  }

  /// "online", "typing…" or "last seen today at 09:41" for the header.
  /// "You, Sara, Ali" under a group's name (tap for group info).
  String _groupSubtitle() {
    final g = _group;
    if (g == null) return "You're no longer a member";
    final names = [
      for (final id in g.members)
        if (id != widget.myPersonalId) _contacts.displayNameFor(id),
    ];
    return ['You', ...names].join(', ');
  }

  String? _presenceLine() {
    if (_peerTyping) return 'typing…';
    if (_peerOnline == true) return 'online';
    final seen = _peerLastSeenMs;
    if (seen == null) return null;
    final dt = DateTime.fromMillisecondsSinceEpoch(seen);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(dt.year, dt.month, dt.day);
    final time = _formatTime(seen);
    if (day == today) return 'last seen today at $time';
    if (day == today.subtract(const Duration(days: 1))) return 'last seen yesterday at $time';
    return 'last seen ${dt.day.toString().padLeft(2, '0')}/${dt.month.toString().padLeft(2, '0')}/${dt.year}';
  }

  String _guessMimeType(String fileName) {
    final lower = fileName.toLowerCase();
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.gif')) return 'image/gif';
    if (lower.endsWith('.pdf')) return 'application/pdf';
    if (lower.endsWith('.zip')) return 'application/zip';
    if (lower.endsWith('.mp4')) return 'video/mp4';
    if (lower.endsWith('.mp3')) return 'audio/mpeg';
    return 'application/octet-stream';
  }

  Future<void> _pickAndSendAttachment() async {
    if (_isUploading) return;
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.any,
        withData: true,
        allowMultiple: false,
      );
      if (result == null || result.files.isEmpty) return;

      final file = result.files.first;
      final bytes = file.bytes;
      if (bytes == null || bytes.isEmpty) {
        _showSnack('Could not read selected file.');
        return;
      }
      if (bytes.length > _maxUploadBytes) {
        _showSnack('File is too large. Maximum size is 10 MB.');
        return;
      }
      await _uploadAndSend(bytes: bytes, name: file.name, mime: _guessMimeType(file.name));
    } catch (e) {
      _showSnack('Could not send file: $e');
    }
  }

  /// Encrypts [bytes] on this device, uploads the unreadable blob and sends
  /// the message that holds its key. Used for files, voice and video messages.
  Future<void> _uploadAndSend({
    required Uint8List bytes,
    required String name,
    required String mime,
    String? mediaKind,
    int? durationMs,
  }) async {
    if (_isUploading) return;
    setState(() => _isUploading = true);
    try {
      // Encrypt on this device: the server only ever stores an unreadable .enc blob.
      final encrypted = await E2eeCrypto.encryptFile(bytes);
      final uploadUri = Uri.parse('${WebRtcConfig.signalingServerUrl}/api/chat/upload');
      final authHeaders = await SignalingService.instance.authHeaders();
      final response = await http.post(
        uploadUri,
        headers: {'Content-Type': 'application/json', ...authHeaders},
        body: jsonEncode({
          'fileName': '${_uuid.v4()}.enc',
          'mimeType': 'application/octet-stream',
          'base64Data': base64Encode(encrypted.data),
        }),
      );

      if (response.statusCode == 415) {
        _showSnack('This file type is not supported. Try a photo, video, audio, PDF or document.');
        return;
      }
      if (response.statusCode == 413) {
        _showSnack(mediaKind == null ? 'File is too large.' : 'This recording is too long to send.');
        return;
      }
      if (response.statusCode == 429) {
        _showSnack('Too many uploads. Please wait a few minutes.');
        return;
      }
      if (response.statusCode != 200) {
        _showSnack('Upload failed (${response.statusCode}). Please try again.');
        return;
      }

      final json = jsonDecode(response.body) as Map<String, dynamic>;
      if (json['ok'] != true || json['url'] == null) {
        _showSnack('Upload failed. Please try again.');
        return;
      }

      // Voice and video messages never take the typed text as a caption.
      final caption = mediaKind == null ? _inputController.text.trim() : '';
      if (caption.isNotEmpty) {
        _inputController.clear();
      }

      final msg = ChatMessage(
        id: _uuid.v4(),
        fromId: widget.myPersonalId,
        toId: widget.peerPersonalId,
        groupId: _groupId,
        text: caption,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        attachmentUrl: json['url'].toString(),
        attachmentName: name,
        attachmentMime: mime,
        attachmentSize: bytes.length,
        attachmentKey: encrypted.keyB64,
        attachmentNonce: encrypted.nonceB64,
        mediaKind: mediaKind,
        durationMs: durationMs,
        replyToId: _replyTo?.id,
        replyToText: _replyTo == null ? null : _quoteText(_replyTo!),
        replyToFromId: _replyTo?.fromId,
      );

      final sent = await SecureMessaging.sendWithResult(msg);
      final error = sent.error;
      if (error != null) {
        if (caption.isNotEmpty && _inputController.text.isEmpty) {
          _inputController.text = caption;
        }
        _showSnack(error);
        return;
      }
      // Keep what we just sent in memory so it shows (or plays) instantly.
      _attachmentCache[msg.id] = Future.value(bytes);
      if (mounted) setState(() => _replyTo = null);
      await _storage.addMessage(
        msg.copyWith(status: sent.delivered ? 'delivered' : 'sent'),
        myPersonalId: widget.myPersonalId,
      );
    } catch (e) {
      _showSnack('Could not send: $e');
    } finally {
      if (mounted) {
        setState(() => _isUploading = false);
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Voice and video messages
  // ---------------------------------------------------------------------------

  void _onTextControllerChanged() {
    final has = _inputController.text.trim().isNotEmpty;
    if (has != _hasText && mounted) setState(() => _hasText = has);
    _updateLinkPreview();
  }

  /// Looks up a preview for the first link being typed (after a short pause).
  void _updateLinkPreview() {
    final url = LinkPreviewService.firstUrl(_inputController.text);
    if (url == _previewUrl) return;
    _previewTimer?.cancel();
    if (url == null || url == _dismissedPreviewUrl) {
      if (_previewUrl != null && mounted) {
        setState(() {
          _previewUrl = null;
          _composerPreview = null;
          _previewLoading = false;
        });
      }
      return;
    }
    setState(() {
      _previewUrl = url;
      _composerPreview = null;
      _previewLoading = true;
    });
    _previewTimer = Timer(const Duration(milliseconds: 700), () async {
      final data = await LinkPreviewService.instance.fetch(url);
      if (!mounted || _previewUrl != url) return;
      setState(() {
        _composerPreview = data;
        _previewLoading = false;
        // Nothing to show for this link: hide the bar.
        if (data == null) _previewUrl = null;
        if (data == null) _dismissedPreviewUrl = url;
      });
    });
  }

  void _dismissLinkPreview() {
    _previewTimer?.cancel();
    setState(() {
      _dismissedPreviewUrl = _previewUrl;
      _previewUrl = null;
      _composerPreview = null;
      _previewLoading = false;
    });
  }

  /// Emoji button: swaps the phone keyboard for the emoji panel and back.
  void _toggleEmoji() {
    if (_showEmoji) {
      setState(() => _showEmoji = false);
      _inputFocus.requestFocus();
    } else {
      _inputFocus.unfocus();
      setState(() => _showEmoji = true);
    }
  }

  void _onRecordPointerDown(PointerDownEvent e) {
    if (_hasText || _isUploading || _recording) return;
    _pressAt = DateTime.now();
    _pressOrigin = e.position;
    _slideX = 0;
    // A short tap switches voice/video; only a hold records.
    _holdTimer?.cancel();
    _holdTimer = Timer(const Duration(milliseconds: 280), () {
      if (_pressAt != null) _startRecording();
    });
  }

  void _onRecordPointerMove(PointerMoveEvent e) {
    if (!_recording || _recLocked || _pressOrigin == null) return;
    final d = e.position - _pressOrigin!;
    setState(() => _slideX = d.dx.clamp(-160.0, 0.0));
    if (d.dx < -130) {
      _cancelRecording();
    } else if (d.dy < -80) {
      HapticFeedback.mediumImpact();
      setState(() {
        _recLocked = true;
        _slideX = 0;
      });
    }
  }

  void _onRecordPointerUp(PointerEvent e) {
    final wasTap = _holdTimer?.isActive ?? false;
    _holdTimer?.cancel();
    _pressAt = null;
    _pressOrigin = null;
    if (wasTap) {
      setState(() => _videoMode = !_videoMode);
      _showSnack(_videoMode
          ? 'Hold to record a video message, release to send'
          : 'Hold to record a voice message, release to send');
      return;
    }
    if (!_recording || _recLocked) return;
    if (e is PointerCancelEvent) {
      _cancelRecording();
    } else {
      _finishRecording();
    }
  }

  Future<void> _startRecording() async {
    if (_recording) return;
    HapticFeedback.lightImpact();
    _stopTyping();
    setState(() {
      _showEmoji = false;
      _recording = true;
      _recStarting = true;
      _recAbort = false;
      _recLocked = false;
      _recElapsed = Duration.zero;
    });
    String? error;
    try {
      if (_videoMode) {
        _videoRec = VideoNoteRecorder();
        error = await _videoRec!.start();
      } else {
        _voiceRec = VoiceRecorder();
        error = await _voiceRec!.start();
      }
    } catch (e) {
      error = 'Could not start recording.';
    }
    if (!mounted) {
      await _voiceRec?.cancel();
      await _videoRec?.cancel();
      return;
    }
    if (error != null) {
      await _voiceRec?.cancel();
      await _videoRec?.cancel();
      _voiceRec = null;
      _videoRec = null;
      setState(() {
        _recording = false;
        _recStarting = false;
      });
      _showSnack(error);
      return;
    }
    _recStarting = false;
    // Released (or cancelled) while the microphone / camera was starting,
    // for example while the permission question was open.
    if (_recAbort || (_pressAt == null && !_recLocked)) {
      await _cancelRecording(silent: true);
      _showSnack('Hold to record, release to send');
      return;
    }
    _recStartedAt = DateTime.now();
    final max = _videoMode ? _maxVideoNote : _maxVoice;
    _recTimer?.cancel();
    _recTimer = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (!mounted || _recStartedAt == null) return;
      final elapsed = DateTime.now().difference(_recStartedAt!);
      setState(() => _recElapsed = elapsed);
      if (elapsed >= max) _finishRecording();
    });
    setState(() {});
  }

  Future<void> _cancelRecording({bool silent = false}) async {
    if (!_recording) return;
    if (_recStarting) {
      _recAbort = true;
      return;
    }
    _recTimer?.cancel();
    final voice = _voiceRec;
    final video = _videoRec;
    _voiceRec = null;
    _videoRec = null;
    _recStartedAt = null;
    if (mounted) {
      setState(() {
        _recording = false;
        _recLocked = false;
        _slideX = 0;
      });
    }
    if (!silent) HapticFeedback.selectionClick();
    await voice?.cancel();
    await video?.cancel();
  }

  Future<void> _finishRecording() async {
    if (!_recording) return;
    if (_recStarting) {
      _recAbort = true;
      return;
    }
    final elapsed = _recStartedAt == null ? Duration.zero : DateTime.now().difference(_recStartedAt!);
    if (elapsed < const Duration(milliseconds: 800)) {
      await _cancelRecording(silent: true);
      _showSnack('Hold to record, release to send');
      return;
    }
    _recTimer?.cancel();
    final voice = _voiceRec;
    final video = _videoRec;
    _voiceRec = null;
    _videoRec = null;
    _recStartedAt = null;
    setState(() {
      _recording = false;
      _recLocked = false;
      _slideX = 0;
    });
    RecordedMedia? media;
    try {
      media = voice != null ? await voice.stop() : await video?.stop();
    } catch (_) {
      media = null;
    }
    if (media == null || media.bytes.isEmpty) {
      _showSnack('Recording failed. Please try again.');
      return;
    }
    if (media.bytes.length > _maxMediaBytes) {
      _showSnack('This recording is too large to send.');
      return;
    }
    await _uploadAndSend(
      bytes: media.bytes,
      name: media.fileName,
      mime: media.mime,
      mediaKind: voice != null ? 'voice' : 'video_note',
      durationMs: media.durationMs,
    );
  }

  Widget _buildRecordingStrip(bool isDark) {
    final secondary = isDark ? AppTheme.darkSecondaryText : AppTheme.lightSecondaryText;
    final time = formatMediaDuration(_recElapsed);
    final dot = Container(
      width: 10,
      height: 10,
      decoration: BoxDecoration(
        color: (_recElapsed.inMilliseconds ~/ 500).isEven ? Colors.redAccent : Colors.redAccent.withValues(alpha: 0.35),
        shape: BoxShape.circle,
      ),
    );
    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: isDark ? AppTheme.darkElevated : Colors.white,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Row(
        children: [
          if (_recLocked)
            IconButton(
              tooltip: 'Delete recording',
              icon: const Icon(Icons.delete_outline_rounded, color: Colors.redAccent),
              onPressed: () => _cancelRecording(),
            )
          else
            const SizedBox(width: 10),
          dot,
          const SizedBox(width: 8),
          Text(
            _recStarting ? '0:00' : time,
            style: const TextStyle(fontSize: 16, fontFeatures: [FontFeature.tabularFigures()]),
          ),
          const SizedBox(width: 8),
          Icon(_videoMode ? Icons.videocam_rounded : Icons.mic_rounded, size: 18, color: secondary),
          const Spacer(),
          if (!_recLocked)
            Transform.translate(
              offset: Offset(_slideX, 0),
              child: Opacity(
                opacity: (1 + _slideX / 160).clamp(0.2, 1.0),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.chevron_left_rounded, color: secondary),
                    Text('Slide to cancel', style: TextStyle(color: secondary)),
                    const SizedBox(width: 10),
                    Icon(Icons.lock_outline_rounded, size: 16, color: secondary),
                    Icon(Icons.keyboard_arrow_up_rounded, size: 18, color: secondary),
                  ],
                ),
              ),
            ),
          const SizedBox(width: 8),
        ],
      ),
    );
  }

  Widget _buildSendOrRecordButton(bool isDark) {
    final iconColor = isDark ? AppTheme.darkScaffold : Colors.white;
    if (_hasText || (_recording && _recLocked)) {
      return Material(
        color: AppTheme.brandAccent,
        shape: const CircleBorder(),
        child: InkWell(
          onTap: _hasText ? _sendMessage : _finishRecording,
          customBorder: const CircleBorder(),
          child: SizedBox(
            width: 46,
            height: 46,
            child: Icon(Icons.send_rounded, color: iconColor, size: 20),
          ),
        ),
      );
    }
    // No Tooltip here: on phones a tooltip opens on long press, which is
    // exactly the gesture that records.
    return Semantics(
      key: const ValueKey('record-button'),
      button: true,
      label: _videoMode
          ? 'Hold to record a video message. Tap for voice.'
          : 'Hold to record a voice message. Tap for video.',
      child: Listener(
        onPointerDown: _onRecordPointerDown,
        onPointerMove: _onRecordPointerMove,
        onPointerUp: _onRecordPointerUp,
        onPointerCancel: _onRecordPointerUp,
        child: AnimatedScale(
          scale: _recording ? 1.3 : 1,
          duration: const Duration(milliseconds: 150),
          child: Material(
            color: _recording ? Colors.redAccent : AppTheme.brandAccent,
            shape: const CircleBorder(),
            child: SizedBox(
              width: 46,
              height: 46,
              child: Icon(
                _videoMode ? Icons.videocam_rounded : Icons.mic_rounded,
                color: iconColor,
                size: 22,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The round camera preview while a video message is being recorded.
  Widget _buildVideoNoteOverlay() {
    final c = _videoRec?.controller;
    final ready = (c != null && c.value.isInitialized) ? c : null;
    const size = 260.0;
    return Positioned.fill(
      child: IgnorePointer(
        child: Container(
          color: Colors.black.withValues(alpha: 0.55),
          alignment: Alignment.center,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Stack(
                alignment: Alignment.center,
                children: [
                  ClipOval(
                    child: Container(
                      width: size,
                      height: size,
                      color: Colors.black,
                      child: ready != null
                          ? FittedBox(
                              fit: BoxFit.cover,
                              clipBehavior: Clip.hardEdge,
                              child: SizedBox(
                                width: size,
                                // Phones in portrait get the camera picture upright (taller than wide).
                                height: (!kIsWeb && MediaQuery.orientationOf(context) == Orientation.portrait)
                                    ? size * ready.value.aspectRatio
                                    : size / ready.value.aspectRatio,
                                child: CameraPreview(ready),
                              ),
                            )
                          : const Center(child: CircularProgressIndicator(color: Colors.white)),
                    ),
                  ),
                  SizedBox.square(
                    dimension: size + 8,
                    child: CircularProgressIndicator(
                      value: (_recElapsed.inMilliseconds / _maxVideoNote.inMilliseconds).clamp(0.0, 1.0),
                      strokeWidth: 4,
                      color: Colors.redAccent,
                      backgroundColor: Colors.white24,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                '${formatMediaDuration(_recElapsed)} / ${formatMediaDuration(_maxVideoNote)}',
                style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Decrypted attachments, kept in memory while the chat is open.
  static final Map<String, Future<Uint8List>> _attachmentCache = {};

  Future<Uint8List> _loadAttachment(ChatMessage msg) {
    if (_attachmentCache.length > 60) _attachmentCache.clear();
    return _attachmentCache.putIfAbsent(msg.id, () => SecureMessaging.downloadAttachment(msg))
      ..catchError((Object _) {
        _attachmentCache.remove(msg.id);
        return Uint8List(0);
      });
  }

  Future<void> _saveEncryptedFile(ChatMessage msg) async {
    try {
      _showSnack('Decrypting ${msg.attachmentName ?? 'file'}…');
      final bytes = await _loadAttachment(msg);
      if (bytes.isEmpty) throw Exception('empty');
      final saved = await FileSaverService.save(
        bytes,
        msg.attachmentName ?? 'file',
        msg.attachmentMime ?? 'application/octet-stream',
      );
      if (saved) _showSnack('Saved ${msg.attachmentName ?? 'file'}');
    } catch (_) {
      _showSnack('Could not download this file. Please try again.');
    }
  }

  void _openFullScreenMemoryImage(Uint8List bytes, String title) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: Colors.black,
          appBar: AppBar(
            backgroundColor: Colors.black,
            foregroundColor: Colors.white,
            title: Text(title, overflow: TextOverflow.ellipsis),
          ),
          body: Center(
            child: InteractiveViewer(
              minScale: 0.7,
              maxScale: 4.5,
              child: Image.memory(bytes, fit: BoxFit.contain),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showSecurityCodeDialog() async {
    if (_pendingPeerKey != null) return _showKeyChangeDialog();
    final myKey = await E2eeService.instance.ensureIdentity();
    var peerKey = await E2eeService.instance.pinnedKeyFor(widget.peerPersonalId);
    if (peerKey == null) {
      final lookup = await _signaling.fetchIdentityKey(widget.peerPersonalId);
      peerKey = lookup?.key;
      if (peerKey != null) {
        await E2eeService.instance.checkAndPin(widget.peerPersonalId, peerKey);
      }
    }
    if (!mounted) return;
    if (peerKey == null) {
      _showSnack('ID ${widget.peerPersonalId} needs to update Zymo Call first.');
      return;
    }
    final groups = await E2eeCrypto.safetyNumber(
      idA: widget.myPersonalId,
      keyA: myKey,
      idB: widget.peerPersonalId,
      keyB: peerKey,
    );
    if (!mounted) return;
    final rows = [
      for (var i = 0; i < groups.length; i += 4) groups.sublist(i, i + 4).join('   '),
    ];
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Security code'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Messages with ${_contacts.displayNameFor(widget.peerPersonalId)} are end-to-end encrypted. '
              'To be sure nobody is in the middle, compare these numbers with theirs in person '
              'or on a video call. They should be identical.',
            ),
            const SizedBox(height: 16),
            Center(
              child: SelectableText(
                rows.join('\n'),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 17,
                  height: 1.6,
                  letterSpacing: 1.2,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  /// Shown when the peer's security code changed: explains the risk, shows the
  /// new code to compare, and lets the user accept it.
  Future<void> _showKeyChangeDialog() async {
    final peerId = widget.peerPersonalId;
    final newKey = await _e2ee.pendingKeyFor(peerId);
    if (newKey == null || !mounted) return;
    final myKey = await _e2ee.ensureIdentity();
    final groups = await E2eeCrypto.safetyNumber(
      idA: widget.myPersonalId,
      keyA: myKey,
      idB: peerId,
      keyB: newKey,
    );
    if (!mounted) return;
    final name = _contacts.displayNameFor(peerId);
    final rows = [
      for (var i = 0; i < groups.length; i += 4) groups.sublist(i, i + 4).join('   '),
    ];
    final accept = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.gpp_maybe_outlined, color: Colors.orange, size: 32),
        title: const Text('Security code changed'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                "$name's security code is different from before. This can happen if their "
                'Zymo Call data was reset or moved to another device, but it can also mean '
                'someone is trying to read your messages. Only accept after comparing codes.',
              ),
              const SizedBox(height: 10),
              const Text(
                'Before accepting, ask them on a video call or in person to open this chat, '
                'tap the shield icon and read their code. It should match this one:',
              ),
              const SizedBox(height: 14),
              Center(
                child: SelectableText(
                  rows.join('\n'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 17,
                    height: 1.6,
                    letterSpacing: 1.2,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              const Text(
                'Messages they sent with the new code are on hold and will appear after you accept.',
                style: TextStyle(fontSize: 12.5),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Not now'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Codes match, accept'),
          ),
        ],
      ),
    );
    if (accept != true || !mounted) return;
    final released = await SecureMessaging.acceptNewKey(peerId, myId: widget.myPersonalId);
    for (final msg in released) {
      await _storage.addMessage(msg, myPersonalId: widget.myPersonalId);
    }
    _showSnack(released.isEmpty
        ? 'New security code accepted.'
        : 'New security code accepted. ${released.length} held message(s) shown.');
  }

  void _openFullScreenImage(String url, String title) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: Colors.black,
          appBar: AppBar(
            backgroundColor: Colors.black,
            foregroundColor: Colors.white,
            title: Text(title, overflow: TextOverflow.ellipsis),
            actions: [
              IconButton(
                tooltip: 'Copy image link',
                icon: const Icon(Icons.copy_rounded),
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: url));
                  _showSnack('Image link copied');
                },
              ),
            ],
          ),
          body: Center(
            child: InteractiveViewer(
              minScale: 0.7,
              maxScale: 4.5,
              child: Image.network(
                url,
                fit: BoxFit.contain,
                errorBuilder: (_, __, ___) => const Icon(
                  Icons.broken_image_outlined,
                  color: Colors.white54,
                  size: 64,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _formatFileSize(int? bytes) {
    if (bytes == null || bytes <= 0) return '';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  Future<void> _showQuickSaveContactDialog() async {
    final existing = _contacts.getById(widget.peerPersonalId);
    final nameController = TextEditingController(text: existing?.name ?? '');
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: Text(existing != null ? 'Edit Contact Name' : 'Save Contact'),
          content: TextField(
            controller: nameController,
            autofocus: true,
            textCapitalization: TextCapitalization.words,
            decoration: InputDecoration(
              labelText: 'Name for ID ${widget.peerPersonalId}',
              hintText: 'e.g. Ali, Sara',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: AppTheme.brandAccent,
                foregroundColor: Colors.white,
              ),
              onPressed: () async {
                final name = nameController.text.trim();
                if (name.isEmpty) return;
                await _contacts.saveContact(
                  personalId: widget.peerPersonalId,
                  name: name,
                );
                if (dialogContext.mounted) {
                  Navigator.of(dialogContext).pop();
                }
              },
              child: const Text('Save'),
            ),
          ],
        );
      },
    );
    nameController.dispose();
  }

  String _formatTime(int timestampMs) {
    final dt = DateTime.fromMillisecondsSinceEpoch(timestampMs);
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  Widget _buildAttachmentContent(
    ChatMessage msg, {
    required bool isDark,
    required Color textColor,
    required Color metaColor,
  }) {
    if (msg.isVoice) {
      return VoiceMessageBubble(
        key: ValueKey('voice_${msg.id}'),
        messageId: msg.id,
        mime: msg.attachmentMime ?? 'audio/mp4',
        durationMs: msg.durationMs,
        load: () => _loadAttachment(msg),
        textColor: textColor,
        metaColor: metaColor,
      );
    }
    if (msg.isVideoNote) {
      return VideoNoteBubble(
        key: ValueKey('vnote_${msg.id}'),
        messageId: msg.id,
        mime: msg.attachmentMime ?? 'video/mp4',
        durationMs: msg.durationMs,
        load: () => _loadAttachment(msg),
      );
    }
    final url = msg.attachmentUrl!;
    final name = msg.attachmentName ?? 'Attachment';

    if (msg.isEncryptedAttachment && msg.isImageAttachment) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: FutureBuilder<Uint8List>(
          future: _loadAttachment(msg),
          builder: (context, snapshot) {
            final bytes = snapshot.data;
            Widget child;
            if (snapshot.connectionState != ConnectionState.done) {
              child = Container(
                width: 220,
                height: 160,
                color: Colors.black12,
                alignment: Alignment.center,
                child: const CircularProgressIndicator(
                  strokeWidth: 2,
                  color: AppTheme.brandAccent,
                ),
              );
            } else if (bytes == null || bytes.isEmpty) {
              child = Container(
                width: 220,
                height: 120,
                color: Colors.black12,
                alignment: Alignment.center,
                child: const Icon(Icons.broken_image_outlined, size: 36),
              );
            } else {
              child = Image.memory(bytes, fit: BoxFit.cover);
            }
            return GestureDetector(
              onTap: bytes == null || bytes.isEmpty
                  ? null
                  : () => _openFullScreenMemoryImage(bytes, name),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 250, maxHeight: 280),
                  child: child,
                ),
              ),
            );
          },
        ),
      );
    }

    if (msg.isImageAttachment) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: GestureDetector(
          onTap: () => _openFullScreenImage(url, name),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: 250,
                maxHeight: 280,
              ),
              child: Image.network(
                url,
                fit: BoxFit.cover,
                loadingBuilder: (context, child, progress) {
                  if (progress == null) return child;
                  return Container(
                    width: 220,
                    height: 160,
                    color: Colors.black12,
                    alignment: Alignment.center,
                    child: const CircularProgressIndicator(
                      strokeWidth: 2,
                      color: AppTheme.brandAccent,
                    ),
                  );
                },
                errorBuilder: (_, __, ___) => Container(
                  width: 220,
                  height: 120,
                  color: Colors.black12,
                  alignment: Alignment.center,
                  child: const Icon(Icons.broken_image_outlined, size: 36),
                ),
              ),
            ),
          ),
        ),
      );
    }

    // Generic file card (PDF, ZIP, DOC, etc.)
    final sizeStr = _formatFileSize(msg.attachmentSize);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: InkWell(
        onTap: () async {
          if (msg.isEncryptedAttachment) {
            await _saveEncryptedFile(msg);
            return;
          }
          await Clipboard.setData(ClipboardData(text: url));
          _showSnack('Download link copied to clipboard');
        },
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: isDark ? 0.22 : 0.06),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: AppTheme.emerald.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.insert_drive_file_rounded,
                  color: AppTheme.emerald,
                  size: 22,
                ),
              ),
              const SizedBox(width: 10),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: textColor,
                        fontWeight: FontWeight.w600,
                        fontSize: 13.5,
                      ),
                    ),
                    if (sizeStr.isNotEmpty)
                      Text(
                        msg.isEncryptedAttachment ? '$sizeStr • Tap to save' : '$sizeStr • Tap to copy link',
                        style: TextStyle(color: metaColor, fontSize: 11.5),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Icon(Icons.download_rounded, size: 19, color: metaColor),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildReplyBar(bool isDark) {
    final reply = _replyTo!;
    return Container(
      color: isDark ? AppTheme.darkCard : AppTheme.lightScaffold,
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 0),
      child: Container(
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: isDark ? 0.25 : 0.06),
          borderRadius: BorderRadius.circular(10),
          border: const Border(left: BorderSide(color: AppTheme.emerald, width: 4)),
        ),
        padding: const EdgeInsets.fromLTRB(10, 6, 0, 6),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _nameFor(reply.fromId),
                    style: const TextStyle(color: AppTheme.emerald, fontWeight: FontWeight.w600, fontSize: 13),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _quoteText(reply),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Cancel reply',
              icon: const Icon(Icons.close_rounded, size: 20),
              onPressed: () => setState(() => _replyTo = null),
            ),
          ],
        ),
      ),
    );
  }

  bool _sameDay(int a, int b) {
    final x = DateTime.fromMillisecondsSinceEpoch(a);
    final y = DateTime.fromMillisecondsSinceEpoch(b);
    return x.year == y.year && x.month == y.month && x.day == y.day;
  }

  Widget _buildDayLabel(int timestampMs, bool isDark) {
    final dt = DateTime.fromMillisecondsSinceEpoch(timestampMs);
    final now = DateTime.now();
    final daysAgo = DateTime(now.year, now.month, now.day)
        .difference(DateTime(dt.year, dt.month, dt.day))
        .inDays;
    const names = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
    final label = daysAgo <= 0
        ? 'Today'
        : daysAgo == 1
            ? 'Yesterday'
            : daysAgo < 7
                ? names[dt.weekday - 1]
                : '${dt.month}/${dt.day}/${dt.year}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          decoration: BoxDecoration(
            color: isDark ? AppTheme.darkElevated : Colors.white,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
              color: isDark ? AppTheme.darkSecondaryText : AppTheme.lightSecondaryText,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTicks(ChatMessage msg, bool isDark, Color metaColor) {
    // A call's line in the chat was never sent as a message: no ticks.
    if (msg.id.startsWith('call-')) return const SizedBox.shrink();
    final status = msg.status;
    if (status == 'sent') {
      return Icon(Icons.done_rounded, size: 15, color: metaColor);
    }
    if (status == 'read') {
      return const Icon(Icons.done_all_rounded, size: 15, color: Color(0xFF53BDEB));
    }
    // 'delivered', or older messages saved before receipts existed.
    return Icon(Icons.done_all_rounded, size: 15, color: metaColor);
  }

  static final RegExp _emojiOnly =
      RegExp(r'^(?:\p{Extended_Pictographic}|\p{Emoji_Component})+$', unicode: true);
  static final RegExp _hasPictograph =
      RegExp(r'\p{Extended_Pictographic}|\p{Regional_Indicator}', unicode: true);

  /// 1–3 emoji and nothing else: shown big, without a bubble (like WhatsApp).
  /// Returns how many, or 0.
  int _jumboCount(ChatMessage msg) {
    if (msg.deleted || msg.hasAttachment || msg.hasReply || msg.forwarded) return 0;
    final text = msg.text.replaceAll(RegExp(r'\s'), '');
    if (text.isEmpty || !_emojiOnly.hasMatch(text) || !_hasPictograph.hasMatch(text)) return 0;
    final n = text.characters.length;
    return n <= 3 ? n : 0;
  }

  bool _isCompact(ChatMessage msg) =>
      !msg.deleted &&
      msg.linkPreview == null &&
      !msg.hasAttachment &&
      !msg.hasReply &&
      !msg.forwarded &&
      msg.text.isNotEmpty &&
      !msg.text.contains('\n') &&
      msg.text.length <= 40;

  /// In groups, the sender's name (in their colour) above their message.
  Widget _withSender(String? senderId, Widget child) {
    if (senderId == null) return child;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 3, bottom: 2),
          child: Text(
            _contacts.displayNameFor(senderId),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: AppTheme.avatarColorFor(senderId),
              fontWeight: FontWeight.w600,
              fontSize: 13,
            ),
          ),
        ),
        child,
      ],
    );
  }

  Widget _buildMessage(ChatMessage msg, {required bool isDark, bool firstInGroup = true}) {
    final isMe = msg.fromId == widget.myPersonalId;
    final bubbleColor = isMe
        ? (isDark ? AppTheme.darkOutgoingBubble : AppTheme.lightOutgoingBubble)
        : (isDark ? AppTheme.darkIncomingBubble : AppTheme.lightIncomingBubble);
    final textColor = isDark ? const Color(0xFFE6EEEF) : const Color(0xFF111E21);
    final metaColor = isDark ? const Color(0xFF8A9DA0) : const Color(0xFF5F7173);

    // A round video message stands on its own, without a bubble, like WhatsApp.
    final jumbo = _jumboCount(msg);
    final bare = (msg.isVideoNote && !msg.deleted) || jumbo > 0;
    // On a bare message the time sits in a small dark pill, like WhatsApp.
    Widget metaRow() {
      final color = bare ? Colors.white : metaColor;
      final row = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(_formatTime(msg.timestampMs), style: TextStyle(fontSize: 11, color: color)),
          if (isMe && !msg.deleted) ...[
            const SizedBox(width: 4),
            _buildTicks(msg, isDark, color),
          ],
        ],
      );
      if (!bare) return row;
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(color: Colors.black45, borderRadius: BorderRadius.circular(10)),
        child: row,
      );
    }

    final bubble = Container(
      // Messages in a row from the same person sit closer together.
      margin: EdgeInsets.only(top: firstInGroup ? 6 : 1, bottom: msg.reactions.isEmpty ? 1 : 0),
      padding: bare ? const EdgeInsets.fromLTRB(2, 4, 2, 2) : const EdgeInsets.fromLTRB(10, 8, 10, 6),
      constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.78),
      decoration: bare
          ? null
          : BoxDecoration(
        color: bubbleColor,
        // The first message of a run gets a sharp top corner on the
        // sender's side (the "tail").
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(!isMe && firstInGroup ? 3 : 12),
          topRight: Radius.circular(isMe && firstInGroup ? 3 : 12),
          bottomLeft: const Radius.circular(12),
          bottomRight: const Radius.circular(12),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.16 : 0.05),
            blurRadius: 3,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: _withSender(
          _isGroup && !isMe && firstInGroup && jumbo == 0 && !msg.deleted ? msg.fromId : null,
          jumbo > 0
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(msg.text.trim(), style: TextStyle(fontSize: jumbo == 1 ? 52 : (jumbo == 2 ? 44 : 38), height: 1.15)),
                metaRow(),
              ],
            )
          : _isCompact(msg)
          // Short text: the time sits on the same line, like WhatsApp.
          ? Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.end,
              spacing: 10,
              children: [
                Padding(
                  padding: const EdgeInsets.only(left: 3),
                  child: LinkifiedText(msg.text, style: TextStyle(color: textColor, fontSize: 15, height: 1.35)),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 1),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_formatTime(msg.timestampMs), style: TextStyle(fontSize: 11, color: metaColor)),
                      if (isMe) ...[
                        const SizedBox(width: 4),
                        _buildTicks(msg, isDark, metaColor),
                      ],
                    ],
                  ),
                ),
              ],
            )
          : Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (msg.forwarded && !msg.deleted)
            Padding(
              padding: const EdgeInsets.only(bottom: 3),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.forward_rounded, size: 14, color: metaColor),
                  const SizedBox(width: 3),
                  Text('Forwarded', style: TextStyle(fontSize: 12, fontStyle: FontStyle.italic, color: metaColor)),
                ],
              ),
            ),
          if (msg.hasReply)
            Container(
              margin: const EdgeInsets.only(bottom: 5),
              padding: const EdgeInsets.fromLTRB(8, 5, 8, 5),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: isDark ? 0.22 : 0.06),
                borderRadius: BorderRadius.circular(8),
                border: const Border(left: BorderSide(color: AppTheme.emerald, width: 3)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _nameFor(msg.replyToFromId ?? ''),
                    style: const TextStyle(color: AppTheme.emerald, fontWeight: FontWeight.w600, fontSize: 12.5),
                  ),
                  Text(
                    msg.replyToText ?? '',
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: textColor.withValues(alpha: 0.8), fontSize: 13),
                  ),
                ],
              ),
            ),
          if (msg.deleted)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: Text(
                isMe ? '🚫 You deleted this message' : '🚫 This message was deleted',
                style: TextStyle(color: metaColor, fontSize: 14.5, fontStyle: FontStyle.italic),
              ),
            ),
          if (!msg.deleted && msg.hasAttachment)
            _buildAttachmentContent(msg, isDark: isDark, textColor: textColor, metaColor: metaColor),
          if (!msg.deleted && msg.linkPreview != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 5),
              child: LinkPreviewCard(
                data: msg.linkPreview!,
                isDark: isDark,
                textColor: textColor,
                metaColor: metaColor,
              ),
            ),
          if (!msg.deleted && msg.text.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: LinkifiedText(
                msg.text,
                style: TextStyle(color: textColor, fontSize: 15, height: 1.35),
              ),
            ),
          if (bare)
            // Video message: the time pill overlaps the bottom of the circle.
            Transform.translate(offset: const Offset(-10, -30), child: metaRow())
          else ...[
            const SizedBox(height: 3),
            metaRow(),
          ],
        ],
      )),
    );

    // Reactions sit under the bubble, like WhatsApp.
    Widget content = bubble;
    if (msg.reactions.isNotEmpty) {
      final counts = <String, int>{};
      for (final e in msg.reactions.values) {
        counts[e] = (counts[e] ?? 0) + 1;
      }
      content = Column(
        crossAxisAlignment: isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          bubble,
          Transform.translate(
            offset: const Offset(0, -4),
            child: GestureDetector(
              onTap: () => _showMessageActions(msg),
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 8),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: isDark ? AppTheme.darkElevated : Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.black.withValues(alpha: 0.08)),
                ),
                child: Text(
                  counts.entries.map((e) => e.value > 1 ? '${e.key}${e.value}' : e.key).join(' '),
                  style: const TextStyle(fontSize: 13),
                ),
              ),
            ),
          ),
        ],
      );
    }

    final canReply = !msg.deleted && !msg.id.startsWith('call-');
    return Dismissible(
      key: ValueKey('swipe-${msg.id}'),
      direction: canReply ? DismissDirection.startToEnd : DismissDirection.none,
      dismissThresholds: const {DismissDirection.startToEnd: 0.25},
      confirmDismiss: (_) async {
        _startReply(msg);
        return false; // only a gesture: the message stays
      },
      background: const Align(
        alignment: Alignment.centerLeft,
        child: Padding(
          padding: EdgeInsets.only(left: 8),
          child: Icon(Icons.reply_rounded, color: AppTheme.emerald),
        ),
      ),
      child: NoBrowserMenu(
        child: GestureDetector(
          onLongPress: () => _showMessageActions(msg),
          // Right-click on a computer opens the same actions.
          onSecondaryTap: () => _showMessageActions(msg),
          child: Align(
            alignment: isMe ? Alignment.centerRight : Alignment.centerLeft,
            child: content,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final all = _storage.messagesFor(widget.peerPersonalId);
    final query = _searchQuery.trim().toLowerCase();
    final messages = _searching && query.isNotEmpty
        ? all.where((m) => !m.deleted && m.previewText.toLowerCase().contains(query)).toList()
        : all;
    final chatBg = isDark ? AppTheme.darkChatBg : AppTheme.lightChatBg;
    final hasSavedContact = _contacts.hasContact(widget.peerPersonalId);
    final displayName = _contacts.displayNameFor(widget.peerPersonalId);

    final narrowHeader = MediaQuery.sizeOf(context).width < 600;
    // Back closes the emoji panel first, like WhatsApp.
    return PopScope(
      canPop: !_showEmoji,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _showEmoji) setState(() => _showEmoji = false);
      },
      child: Scaffold(
      backgroundColor: chatBg,
      appBar: AppBar(
        automaticallyImplyLeading: !widget.embedded,
        leading: widget.onBack == null
            ? null
            : IconButton(
                tooltip: 'Back',
                icon: const Icon(Icons.arrow_back_rounded),
                onPressed: widget.onBack,
              ),
        titleSpacing: widget.embedded && widget.onBack == null ? 16 : 0,
        backgroundColor: isDark ? AppTheme.darkCard : AppTheme.lightScaffold,
        title: _searching
            ? TextField(
                autofocus: true,
                decoration: const InputDecoration(
                  hintText: 'Search…',
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  filled: false,
                ),
                onChanged: (v) => setState(() => _searchQuery = v),
              )
            : GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _isGroup ? _openGroupInfo : null,
          child: Row(
          children: [
            ZymoAvatar(personalId: widget.peerPersonalId, radius: 19),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    displayName,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  // Shrinks a little instead of cutting off "last seen …".
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      _isGroup
                          ? _groupSubtitle()
                          : _presenceLine() ??
                              (hasSavedContact
                                  ? 'ID ${widget.peerPersonalId} • 🔒 Encrypted'
                                  : '🔒 End-to-end encrypted'),
                      maxLines: 1,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: _peerTyping
                            ? AppTheme.emerald
                            : theme.colorScheme.onSurfaceVariant,
                        fontStyle: _peerTyping ? FontStyle.italic : null,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        ),
        actions: _searching
            ? [
                IconButton(
                  tooltip: 'Close search',
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => setState(() {
                    _searching = false;
                    _searchQuery = '';
                  }),
                ),
              ]
            : [
          // A changed security code stays visible as a warning; otherwise it
          // lives in the menu, so the header has room for "last seen …".
          if (_pendingPeerKey != null && !_isGroup)
            IconButton(
              tooltip: 'Security code changed',
              icon: const Icon(Icons.gpp_maybe_outlined, size: 22, color: Colors.orange),
              onPressed: _showSecurityCodeDialog,
            ),
          if (!_isGroup && !_isBlocked)
          IconButton(
            tooltip: 'Video Call',
            visualDensity: narrowHeader ? VisualDensity.compact : null,
            icon: const Icon(Icons.videocam_outlined),
            onPressed: () {
              if (!widget.embedded) Navigator.of(context).pop();
              widget.onStartCall(widget.peerPersonalId, isVideo: true);
            },
          ),
          if (!_isGroup && !_isBlocked)
          IconButton(
            tooltip: 'Voice Call',
            visualDensity: narrowHeader ? VisualDensity.compact : null,
            icon: const Icon(Icons.call_outlined),
            onPressed: () {
              if (!widget.embedded) Navigator.of(context).pop();
              widget.onStartCall(widget.peerPersonalId, isVideo: false);
            },
          ),
          // On phones Search lives in the ⋮ menu (like WhatsApp), so
          // "last seen today at 07:12" fits next to the name.
          if (!narrowHeader)
            IconButton(
              tooltip: 'Search',
              icon: const Icon(Icons.search_rounded),
              onPressed: () => setState(() => _searching = true),
            ),
          PopupMenuButton<String>(
            tooltip: 'More',
            onSelected: (value) {
              if (value == 'search') setState(() => _searching = true);
              if (value == 'group') _openGroupInfo();
              if (value == 'block') _toggleBlock();
              if (value == 'report') _report();
              if (value == 'clear') _deleteChat(close: false);
              if (value == 'delete') _deleteChat(close: true);
              if (value == 'contact') _showQuickSaveContactDialog();
              if (value == 'security') _showSecurityCodeDialog();
            },
            itemBuilder: (_) => [
              if (narrowHeader)
                const PopupMenuItem(
                  value: 'search',
                  child: Text('Search'),
                ),
              if (_isGroup)
                const PopupMenuItem(
                  value: 'group',
                  child: Text('Group info'),
                )
              else ...[
                PopupMenuItem(
                  value: 'contact',
                  child: Text(hasSavedContact ? 'Edit contact name' : 'Save to contacts'),
                ),
                const PopupMenuItem(
                  value: 'security',
                  child: Text('Verify security code'),
                ),
              ],
              const PopupMenuItem(
                value: 'clear',
                child: Text('Clear chat'),
              ),
              if (!_isGroup)
                PopupMenuItem(
                  value: 'block',
                  child: Text(_isBlocked ? 'Unblock' : 'Block'),
                ),
              const PopupMenuItem(
                value: 'report',
                child: Text('Report'),
              ),
              const PopupMenuItem(
                value: 'delete',
                child: Text('Delete chat', style: TextStyle(color: Colors.redAccent)),
              ),
            ],
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        children: [
          if (_pendingPeerKey != null)
            Material(
              color: Colors.orange.withValues(alpha: isDark ? 0.18 : 0.12),
              child: InkWell(
                onTap: _showKeyChangeDialog,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
                  child: Row(
                    children: [
                      const Icon(Icons.gpp_maybe_outlined, color: Colors.orange, size: 20),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          "$displayName's security code changed. Messages are paused until you review it.",
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                      TextButton(
                        onPressed: _showKeyChangeDialog,
                        child: const Text('Review'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: messages.isEmpty
                ? Center(
                    child: Container(
                      margin: const EdgeInsets.all(24),
                      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                      decoration: BoxDecoration(
                        color: isDark ? AppTheme.darkCard : Colors.white.withValues(alpha: 0.9),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.lock_outline_rounded,
                            size: 22,
                            color: AppTheme.emerald,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            _searching ? 'No messages found' : 'Say hello to $displayName',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            _searching
                                ? 'Try another word.'
                                : 'Send a message, photo, or file below, or start a call above.',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                : ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    itemCount: messages.length,
                    itemBuilder: (context, index) {
                      final msg = messages[index];
                      final prev = index > 0 ? messages[index - 1] : null;
                      final firstInGroup = prev == null ||
                          prev.fromId != msg.fromId ||
                          !_sameDay(prev.timestampMs, msg.timestampMs);
                      final bubble = _buildMessage(msg, isDark: isDark, firstInGroup: firstInGroup);
                      // A day label ("Today", "Yesterday", "Monday", a date)
                      // before the first message of each day, like WhatsApp.
                      if (prev != null && _sameDay(prev.timestampMs, msg.timestampMs)) {
                        return bubble;
                      }
                      return Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [_buildDayLabel(msg.timestampMs, isDark), bubble],
                      );
                    },
                  ),
                ),
                if (_recording && _videoMode) _buildVideoNoteOverlay(),
              ],
            ),
          ),
          if (_previewUrl != null && !_recording)
            ComposerLinkPreview(
              data: _composerPreview,
              loading: _previewLoading,
              isDark: isDark,
              onClose: _dismissLinkPreview,
            ),
          if (_replyTo != null) _buildReplyBar(isDark),
          if (_isBlocked)
            SafeArea(
              top: false,
              child: Material(
                color: isDark ? AppTheme.darkCard : AppTheme.lightScaffold,
                child: InkWell(
                  onTap: _toggleBlock,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      'You blocked ${_contacts.displayNameFor(widget.peerPersonalId)}. Tap to unblock.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: isDark ? AppTheme.darkSecondaryText : AppTheme.lightSecondaryText),
                    ),
                  ),
                ),
              ),
            ),
          if (!_canSend)
            SafeArea(
              top: false,
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                color: isDark ? AppTheme.darkCard : AppTheme.lightScaffold,
                child: Text(
                  "You can't send messages to this group because you're no longer a member.",
                  textAlign: TextAlign.center,
                  style: TextStyle(color: isDark ? AppTheme.darkSecondaryText : AppTheme.lightSecondaryText),
                ),
              ),
            ),
          if (_canSend && !_isBlocked)
          SafeArea(
            top: false,
            // The emoji panel below takes care of the bottom edge.
            bottom: !(_showEmoji && !_recording),
            child: Container(
              padding: const EdgeInsets.fromLTRB(8, 8, 10, 10),
              color: isDark ? AppTheme.darkCard : AppTheme.lightScaffold,
              child: Row(
                children: [
                  if (_recording)
                    Expanded(child: _buildRecordingStrip(isDark))
                  else ...[
                    IconButton(
                      tooltip: 'Attach photo or file (max 10 MB)',
                      onPressed: _isUploading ? null : _pickAndSendAttachment,
                      icon: _isUploading
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: AppTheme.brandAccent,
                              ),
                            )
                          : Icon(
                              MediaQuery.of(context).size.width >= 600
                                  ? Icons.add_rounded
                                  : Icons.attach_file_rounded,
                              color: isDark
                                  ? AppTheme.darkSecondaryText
                                  : AppTheme.lightSecondaryText,
                            ),
                    ),
                    Expanded(
                      child: TextField(
                        controller: _inputController,
                        focusNode: _inputFocus,
                        onTap: () {
                          if (_showEmoji) setState(() => _showEmoji = false);
                        },
                        textInputAction: TextInputAction.send,
                        minLines: 1,
                        maxLines: 4,
                        onSubmitted: (_) => _sendMessage(),
                        onChanged: _onInputChanged,
                        decoration: InputDecoration(
                          hintText: 'Message',
                          prefixIcon: IconButton(
                            tooltip: _showEmoji ? 'Keyboard' : 'Emoji',
                            icon: Icon(
                              _showEmoji ? Icons.keyboard_outlined : Icons.emoji_emotions_outlined,
                              color: isDark ? AppTheme.darkSecondaryText : AppTheme.lightSecondaryText,
                            ),
                            onPressed: _toggleEmoji,
                          ),
                          fillColor: isDark ? AppTheme.darkElevated : Colors.white,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 12,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(24),
                            borderSide: BorderSide.none,
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(24),
                            borderSide: BorderSide.none,
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(24),
                            borderSide: const BorderSide(color: AppTheme.emerald, width: 1.2),
                          ),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 8),
                  _buildSendOrRecordButton(isDark),
                ],
              ),
            ),
          ),
          if (_showEmoji && !_recording && _canSend && !_isBlocked)
            SafeArea(
              top: false,
              child: EmojiPanel(
                controller: _inputController,
                onChanged: _onInputChanged,
                height: MediaQuery.sizeOf(context).height < 640 ? 230 : 290,
              ),
            ),
        ],
      ),
    ),
    );
  }
}
