import 'package:flutter/material.dart';

import '../services/block_service.dart';
import '../services/chat_storage_service.dart';
import '../services/group_service.dart';
import '../services/signaling_service.dart';

/// Report a person or group (like WhatsApp's "Report"): a reason, optional
/// details, optionally the last 5 messages (they are end-to-end encrypted, so
/// only sent if the user ticks it), and optionally block them too.
Future<void> showReportDialog(
  BuildContext context, {
  required String target, // Personal ID, or group key "g:…"
  required String name,
  required List<ChatMessage> recent,
}) async {
  const reasons = ['Spam', 'Harassment or bullying', 'Scam or fraud', 'Inappropriate content', 'Child safety', 'Other'];
  final isGroup = GroupService.isGroupKey(target);
  var reason = reasons.first;
  var includeMessages = true;
  var block = !isGroup;
  final details = TextEditingController();
  var sending = false;

  final done = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => AlertDialog(
        title: Text('Report $name'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Why are you reporting?'),
              const SizedBox(height: 4),
              for (final r in reasons)
                RadioListTile<String>(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: r,
                  groupValue: reason,
                  title: Text(r),
                  onChanged: (v) => setState(() => reason = v ?? reason),
                ),
              TextField(
                controller: details,
                maxLength: 1000,
                minLines: 1,
                maxLines: 4,
                decoration: const InputDecoration(labelText: 'Details (optional)'),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: includeMessages,
                onChanged: (v) => setState(() => includeMessages = v ?? false),
                title: const Text('Send the last 5 messages'),
                subtitle: const Text('Messages are end-to-end encrypted. They are only shared if you tick this.'),
              ),
              if (!isGroup)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: block,
                  onChanged: (v) => setState(() => block = v ?? false),
                  title: Text('Also block $name'),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: sending ? null : () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: sending
                ? null
                : () async {
                    setState(() => sending = true);
                    final messages = includeMessages
                        ? recent
                            .where((m) => !m.deleted && m.kind == null)
                            .toList()
                            .reversed
                            .take(5)
                            .toList()
                            .reversed
                            .map((m) => {
                                  'fromId': m.fromId,
                                  'text': m.previewText,
                                  'timestampMs': m.timestampMs,
                                })
                            .toList()
                        : <Map<String, dynamic>>[];
                    final res = await SignalingService.instance.request('report-user', {
                      'target': isGroup ? GroupService.idFromKey(target) : target,
                      'reason': reason,
                      'details': details.text.trim(),
                      'messages': messages,
                    });
                    if (res?['ok'] == true && block && !isGroup) {
                      await BlockService.instance.setBlocked(target, true);
                    }
                    if (ctx.mounted) Navigator.pop(ctx, res?['ok'] == true);
                  },
            child: Text(sending ? 'Sending…' : 'Report'),
          ),
        ],
      ),
    ),
  );
  details.dispose();
  if (done == null || !context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      behavior: SnackBarBehavior.floating,
      content: Text(done ? 'Thanks. Your report was sent.' : 'Could not send the report. Check your internet and try again.'),
    ));
}
