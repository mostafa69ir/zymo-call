import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../services/chat_storage_service.dart';
import '../services/contacts_service.dart';
import '../services/signaling_service.dart';
import '../theme/app_theme.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen({
    super.key,
    required this.myPersonalId,
    required this.peerPersonalId,
    required this.onStartCall,
    this.embedded = false,
  });

  final String myPersonalId;
  final String peerPersonalId;
  final void Function(String targetId, {required bool isVideo}) onStartCall;
  final bool embedded;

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

  @override
  void initState() {
    super.initState();
    _storage.setActivePeer(widget.peerPersonalId);
    _storage.changes.addListener(_onMessagesChanged);
    _contacts.changes.addListener(_onMessagesChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
  }

  @override
  void didUpdateWidget(covariant ChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.peerPersonalId != widget.peerPersonalId) {
      _storage.setActivePeer(widget.peerPersonalId);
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
    _inputController.dispose();
    _scrollController.dispose();
    super.dispose();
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
                backgroundColor: AppTheme.emerald,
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

  void _onMessagesChanged() {
    if (!mounted) return;
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
  }

  void _scrollToBottom() {
    if (!_scrollController.hasClients) return;
    _scrollController.animateTo(
      _scrollController.position.maxScrollExtent,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  Future<void> _sendMessage() async {
    final text = _inputController.text.trim();
    if (text.isEmpty) return;

    _inputController.clear();
    final msg = ChatMessage(
      id: _uuid.v4(),
      fromId: widget.myPersonalId,
      toId: widget.peerPersonalId,
      text: text,
      timestampMs: DateTime.now().millisecondsSinceEpoch,
    );

    await _storage.addMessage(msg, myPersonalId: widget.myPersonalId);
    _signaling.sendMessage(
      id: msg.id,
      fromId: msg.fromId,
      toId: msg.toId,
      text: msg.text,
      timestampMs: msg.timestampMs,
    );
  }

  String _formatTime(int timestampMs) {
    final dt = DateTime.fromMillisecondsSinceEpoch(timestampMs);
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final messages = _storage.messagesFor(widget.peerPersonalId);
    final avatarColor = AppTheme.avatarColorFor(widget.peerPersonalId);
    final chatBg = isDark ? AppTheme.darkChatBg : AppTheme.lightChatBg;
    final hasSavedContact = _contacts.hasContact(widget.peerPersonalId);
    final displayName = _contacts.displayNameFor(widget.peerPersonalId);

    return Scaffold(
      backgroundColor: chatBg,
      appBar: AppBar(
        automaticallyImplyLeading: !widget.embedded,
        titleSpacing: widget.embedded ? 16 : 0,
        backgroundColor: isDark ? AppTheme.darkCard : AppTheme.lightScaffold,
        title: Row(
          children: [
            CircleAvatar(
              radius: 19,
              backgroundColor: avatarColor.withValues(alpha: 0.16),
              child: Text(
                _contacts.avatarLabelFor(widget.peerPersonalId),
                style: TextStyle(
                  color: avatarColor,
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                ),
              ),
            ),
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
                  Text(
                    hasSavedContact ? 'ID ${widget.peerPersonalId}' : 'Direct P2P Chat',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: hasSavedContact ? 'Edit contact name' : 'Save to Contacts',
            icon: Icon(
              hasSavedContact
                  ? Icons.edit_outlined
                  : Icons.person_add_alt_1_outlined,
              size: 21,
            ),
            onPressed: _showQuickSaveContactDialog,
          ),
          IconButton(
            tooltip: 'Video Call',
            icon: const Icon(Icons.videocam_outlined),
            onPressed: () {
              if (!widget.embedded) Navigator.of(context).pop();
              widget.onStartCall(widget.peerPersonalId, isVideo: true);
            },
          ),
          IconButton(
            tooltip: 'Voice Call',
            icon: const Icon(Icons.call_outlined),
            onPressed: () {
              if (!widget.embedded) Navigator.of(context).pop();
              widget.onStartCall(widget.peerPersonalId, isVideo: false);
            },
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        children: [
          Expanded(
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
                          Icon(
                            Icons.lock_outline_rounded,
                            size: 22,
                            color: AppTheme.emerald,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Say hello to ID ${widget.peerPersonalId}',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Send a message below or start a voice/video call above.',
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
                      final isMe = msg.fromId == widget.myPersonalId;
                      final bubbleColor = isMe
                          ? (isDark
                              ? AppTheme.darkOutgoingBubble
                              : AppTheme.lightOutgoingBubble)
                          : (isDark
                              ? AppTheme.darkIncomingBubble
                              : AppTheme.lightIncomingBubble);
                      final textColor = isDark
                          ? const Color(0xFFE9EDEF)
                          : const Color(0xFF111B21);
                      final metaColor = isDark
                          ? const Color(0xFF8696A0)
                          : const Color(0xFF667781);

                      return Align(
                        alignment: isMe ? Alignment.centerRight : Alignment.centerLeft,
                        child: Container(
                          margin: const EdgeInsets.symmetric(vertical: 3),
                          padding: const EdgeInsets.fromLTRB(13, 8, 13, 6),
                          constraints: BoxConstraints(
                            maxWidth: MediaQuery.of(context).size.width * 0.78,
                          ),
                          decoration: BoxDecoration(
                            color: bubbleColor,
                            borderRadius: BorderRadius.only(
                              topLeft: const Radius.circular(16),
                              topRight: const Radius.circular(16),
                              bottomLeft: Radius.circular(isMe ? 16 : 4),
                              bottomRight: Radius.circular(isMe ? 4 : 16),
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: isDark ? 0.16 : 0.05),
                                blurRadius: 3,
                                offset: const Offset(0, 1),
                              ),
                            ],
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              SelectableText(
                                msg.text,
                                style: TextStyle(
                                  color: textColor,
                                  fontSize: 15,
                                  height: 1.35,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    _formatTime(msg.timestampMs),
                                    style: TextStyle(fontSize: 11, color: metaColor),
                                  ),
                                  if (isMe) ...[
                                    const SizedBox(width: 4),
                                    Icon(
                                      Icons.done_all_rounded,
                                      size: 14,
                                      color: isDark
                                          ? const Color(0xFF53BDEB)
                                          : AppTheme.emerald,
                                    ),
                                  ],
                                ],
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
          SafeArea(
            top: false,
            child: Container(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
              color: isDark ? AppTheme.darkCard : AppTheme.lightScaffold,
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _inputController,
                      textInputAction: TextInputAction.send,
                      minLines: 1,
                      maxLines: 4,
                      onSubmitted: (_) => _sendMessage(),
                      decoration: InputDecoration(
                        hintText: 'Message',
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
                  const SizedBox(width: 8),
                  Material(
                    color: AppTheme.whatsappGreen,
                    shape: const CircleBorder(),
                    child: InkWell(
                      onTap: _sendMessage,
                      customBorder: const CircleBorder(),
                      child: SizedBox(
                        width: 46,
                        height: 46,
                        child: Icon(
                          Icons.send_rounded,
                          color: isDark ? AppTheme.darkScaffold : Colors.white,
                          size: 20,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
