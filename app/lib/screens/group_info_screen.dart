import 'package:flutter/material.dart';

import '../services/contacts_service.dart';
import '../services/group_service.dart';
import '../theme/app_theme.dart';
import '../widgets/zymo_avatar.dart';
import 'new_group_screen.dart';

/// Group info (like WhatsApp's): name, members, admins, add / remove, leave.
class GroupInfoScreen extends StatefulWidget {
  const GroupInfoScreen({super.key, required this.groupId, required this.myPersonalId});

  final String groupId;
  final String myPersonalId;

  @override
  State<GroupInfoScreen> createState() => _GroupInfoScreenState();
}

class _GroupInfoScreenState extends State<GroupInfoScreen> {
  final _groups = GroupService.instance;
  final _contacts = ContactsService.instance;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _groups.changes.addListener(_changed);
  }

  @override
  void dispose() {
    _groups.changes.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _snack(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text), behavior: SnackBarBehavior.floating));
  }

  Future<void> _run(Future<String?> Function() action, {String? done}) async {
    setState(() => _busy = true);
    final error = await action();
    if (!mounted) return;
    setState(() => _busy = false);
    if (error != null) {
      _snack(error);
    } else if (done != null) {
      _snack(done);
    }
  }

  Future<void> _rename(ZymoGroup g) async {
    final controller = TextEditingController(text: g.name);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Group name'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 50,
          textCapitalization: TextCapitalization.sentences,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.isEmpty || name == g.name) return;
    await _run(() => _groups.rename(g.id, name));
  }

  Future<void> _addMembers(ZymoGroup g) async {
    var picked = <String>[];
    final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (ctx) => Scaffold(
        appBar: AppBar(
          title: const Text('Add members'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Add')),
          ],
        ),
        body: MemberPicker(
          myPersonalId: widget.myPersonalId,
          exclude: g.members.toSet(),
          onChanged: (ids) => picked = ids,
        ),
      ),
    ));
    if (ok != true || picked.isEmpty) return;
    setState(() => _busy = true);
    final res = await _groups.addMembers(g.id, picked);
    if (!mounted) return;
    setState(() => _busy = false);
    if (res.error != null) {
      _snack(res.error!);
    } else if (res.notFound.isNotEmpty) {
      _snack('Not found: ${res.notFound.map((e) => 'ID $e').join(', ')}');
    }
  }

  Future<bool> _confirm(String title, String text, String action) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(action),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _memberActions(ZymoGroup g, String id) async {
    final iAmAdmin = g.isAdmin(widget.myPersonalId);
    if (!iAmAdmin || id == widget.myPersonalId) return;
    final name = _contacts.displayNameFor(id);
    final isAdmin = g.isAdmin(id);
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(isAdmin ? Icons.remove_moderator_outlined : Icons.add_moderator_outlined),
              title: Text(isAdmin ? 'Dismiss as admin' : 'Make group admin'),
              onTap: () => Navigator.pop(ctx, isAdmin ? 'unadmin' : 'admin'),
            ),
            ListTile(
              leading: const Icon(Icons.person_remove_outlined, color: Colors.redAccent),
              title: Text('Remove $name', style: const TextStyle(color: Colors.redAccent)),
              onTap: () => Navigator.pop(ctx, 'remove'),
            ),
          ],
        ),
      ),
    );
    if (choice == 'admin') await _run(() => _groups.setAdmin(g.id, id, true));
    if (choice == 'unadmin') await _run(() => _groups.setAdmin(g.id, id, false));
    if (choice == 'remove' &&
        await _confirm('Remove $name?', '$name will no longer get messages from this group.', 'Remove')) {
      await _run(() => _groups.removeMember(g.id, id));
    }
  }

  Future<void> _leave(ZymoGroup g) async {
    if (!await _confirm(
      'Leave "${g.name}"?',
      "You won't get this group's messages any more. The chat stays on this device.",
      'Leave',
    )) {
      return;
    }
    await _run(() => _groups.removeMember(g.id, widget.myPersonalId));
    if (mounted && _groups.byId(g.id) == null) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final g = _groups.byId(widget.groupId);
    if (g == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Group info')),
        body: const Center(child: Text("You're no longer a member of this group.")),
      );
    }
    final iAmAdmin = g.isAdmin(widget.myPersonalId);
    final members = [...g.members]..sort((a, b) {
        if (a == widget.myPersonalId) return -1;
        if (b == widget.myPersonalId) return 1;
        final admin = (g.isAdmin(b) ? 1 : 0) - (g.isAdmin(a) ? 1 : 0);
        if (admin != 0) return admin;
        return _contacts.displayNameFor(a).toLowerCase().compareTo(_contacts.displayNameFor(b).toLowerCase());
      });
    final secondary = Theme.of(context).colorScheme.onSurfaceVariant;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Group info'),
        bottom: _busy
            ? const PreferredSize(preferredSize: Size.fromHeight(2), child: LinearProgressIndicator(minHeight: 2))
            : null,
      ),
      body: ListView(
        children: [
          const SizedBox(height: 20),
          Center(child: ZymoAvatar(personalId: g.key, radius: 48)),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: Text(
                  g.name,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              if (iAmAdmin)
                IconButton(
                  tooltip: 'Change name',
                  icon: const Icon(Icons.edit_outlined, size: 20),
                  onPressed: () => _rename(g),
                ),
            ],
          ),
          Text(
            'Group · ${g.members.length} members',
            textAlign: TextAlign.center,
            style: TextStyle(color: secondary),
          ),
          const SizedBox(height: 6),
          Text(
            '🔒 Messages are end-to-end encrypted.',
            textAlign: TextAlign.center,
            style: TextStyle(color: secondary, fontSize: 12.5),
          ),
          const SizedBox(height: 16),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
            child: Text('${g.members.length} members', style: TextStyle(color: secondary)),
          ),
          if (iAmAdmin)
            ListTile(
              leading: const CircleAvatar(
                backgroundColor: AppTheme.brandAccent,
                child: Icon(Icons.person_add_alt_1_rounded, color: Colors.white),
              ),
              title: const Text('Add members'),
              onTap: _busy ? null : () => _addMembers(g),
            ),
          for (final id in members)
            ListTile(
              leading: ZymoAvatar(personalId: id),
              title: Text(id == widget.myPersonalId ? 'You' : _contacts.displayNameFor(id)),
              subtitle: Text('ID $id'),
              trailing: g.isAdmin(id)
                  ? Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: AppTheme.brandAccent.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Text('Group admin', style: TextStyle(color: AppTheme.brandAccent, fontSize: 11.5)),
                    )
                  : null,
              onTap: _busy ? null : () => _memberActions(g, id),
            ),
          const Divider(height: 24),
          ListTile(
            leading: const Icon(Icons.logout_rounded, color: Colors.redAccent),
            title: const Text('Leave group', style: TextStyle(color: Colors.redAccent)),
            onTap: _busy ? null : () => _leave(g),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
