import 'package:flutter/material.dart';

import '../services/block_service.dart';
import '../services/contacts_service.dart';
import '../widgets/zymo_avatar.dart';

/// Settings → Blocked contacts: everyone I blocked, with Unblock.
class BlockedScreen extends StatefulWidget {
  const BlockedScreen({super.key});

  @override
  State<BlockedScreen> createState() => _BlockedScreenState();
}

class _BlockedScreenState extends State<BlockedScreen> {
  final _blocks = BlockService.instance;

  @override
  void initState() {
    super.initState();
    _blocks.changes.addListener(_changed);
    _blocks.refresh();
  }

  @override
  void dispose() {
    _blocks.changes.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final ids = _blocks.all;
    final contacts = ContactsService.instance;
    return Scaffold(
      appBar: AppBar(title: const Text('Blocked contacts')),
      body: ids.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  "You haven't blocked anyone.\nTo block someone, open the chat and use ⋮ → Block.",
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ),
            )
          : ListView(
              children: [
                for (final id in ids)
                  ListTile(
                    leading: ZymoAvatar(personalId: id),
                    title: Text(contacts.displayNameFor(id)),
                    subtitle: Text('ID $id'),
                    trailing: TextButton(
                      onPressed: () async {
                        final error = await _blocks.setBlocked(id, false);
                        if (error != null && context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error)));
                        }
                      },
                      child: const Text('Unblock'),
                    ),
                  ),
              ],
            ),
    );
  }
}
