import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Shows a recovery code with a copy button and clear instructions.
/// When [requireConfirm] is true the user must tick "I saved it" to close.
Future<void> showRecoveryCodeDialog(
  BuildContext context, {
  required String personalId,
  required String code,
  bool requireConfirm = false,
  VoidCallback? onCreateNew,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: !requireConfirm,
    builder: (dialogContext) {
      var saved = !requireConfirm;
      return StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          icon: const Icon(Icons.key_rounded, size: 30),
          title: const Text('Your recovery code'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'If you reinstall Zymo Call, change phones, or your browser clears its data, '
                  'enter ID $personalId and this code to get your account back with the same '
                  'security code.',
                ),
                const SizedBox(height: 16),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 10),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: SelectableText(
                    code,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1.2,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Center(
                  child: TextButton.icon(
                    icon: const Icon(Icons.copy_rounded, size: 18),
                    label: const Text('Copy code'),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: 'Zymo Call ID $personalId\nRecovery code: $code'));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Copied. Save it in your notes or password manager.'),
                          behavior: SnackBarBehavior.floating,
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Keep it somewhere safe and private: a password manager, a note, or on paper. '
                  'Anyone with this code and your ID can take over your account. '
                  'Zymo Call cannot recover it for you.',
                  style: TextStyle(fontSize: 12.5),
                ),
                if (requireConfirm) ...[
                  const SizedBox(height: 8),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: saved,
                    onChanged: (v) => setState(() => saved = v ?? false),
                    title: const Text('I saved my recovery code'),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            if (onCreateNew != null)
              TextButton(
                onPressed: () {
                  Navigator.of(dialogContext).pop();
                  onCreateNew();
                },
                child: const Text('Create new code'),
              ),
            FilledButton(
              onPressed: saved ? () => Navigator.of(dialogContext).pop() : null,
              child: const Text('Done'),
            ),
          ],
        ),
      );
    },
  );
}
