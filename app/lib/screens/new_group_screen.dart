import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/contacts_service.dart';
import '../services/group_service.dart';
import '../services/user_identity_service.dart';
import '../theme/app_theme.dart';
import '../widgets/zymo_avatar.dart';

/// Picks people (contacts or typed IDs). Used to make a new group and to add
/// members to one. Returns the chosen Personal IDs.
class MemberPicker extends StatefulWidget {
  const MemberPicker({
    super.key,
    required this.myPersonalId,
    required this.onChanged,
    this.exclude = const {},
  });

  final String myPersonalId;
  final Set<String> exclude;
  final ValueChanged<List<String>> onChanged;

  @override
  State<MemberPicker> createState() => _MemberPickerState();
}

class _MemberPickerState extends State<MemberPicker> {
  final _contacts = ContactsService.instance;
  final _idController = TextEditingController();
  final List<String> _selected = [];
  String? _error;

  @override
  void dispose() {
    _idController.dispose();
    super.dispose();
  }

  void _toggle(String id) {
    setState(() => _selected.contains(id) ? _selected.remove(id) : _selected.add(id));
    widget.onChanged(List.unmodifiable(_selected));
  }

  void _addTyped() {
    final id = _idController.text.trim();
    if (!UserIdentityService.isValidPersonalId(id)) {
      setState(() => _error = 'Enter a 4 to 6 digit Personal ID.');
      return;
    }
    if (id == widget.myPersonalId) {
      setState(() => _error = "That's your own ID.");
      return;
    }
    if (widget.exclude.contains(id) || _selected.contains(id)) {
      setState(() => _error = 'Already added.');
      return;
    }
    _idController.clear();
    setState(() => _error = null);
    _toggle(id);
  }

  @override
  Widget build(BuildContext context) {
    final contacts = _contacts
        .getAll()
        .where((c) => c.personalId != widget.myPersonalId && !widget.exclude.contains(c.personalId))
        .toList();
    final typedOnly = _selected.where((id) => !contacts.any((c) => c.personalId == id)).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: TextField(
            controller: _idController,
            keyboardType: TextInputType.number,
            maxLength: 6,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            onSubmitted: (_) => _addTyped(),
            decoration: InputDecoration(
              hintText: 'Add by Personal ID',
              prefixIcon: const Icon(Icons.dialpad_rounded),
              counterText: '',
              errorText: _error,
              suffixIcon: IconButton(
                tooltip: 'Add',
                icon: const Icon(Icons.add_circle_rounded, color: AppTheme.brandAccent),
                onPressed: _addTyped,
              ),
            ),
          ),
        ),
        if (_selected.isNotEmpty)
          SizedBox(
            height: 86,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                for (final id in _selected)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                    child: InkWell(
                      onTap: () => _toggle(id),
                      borderRadius: BorderRadius.circular(30),
                      child: SizedBox(
                        width: 58,
                        child: Column(
                          children: [
                            Stack(
                              clipBehavior: Clip.none,
                              children: [
                                ZymoAvatar(personalId: id, radius: 22),
                                const Positioned(
                                  right: -4,
                                  bottom: -2,
                                  child: CircleAvatar(
                                    radius: 9,
                                    backgroundColor: Colors.grey,
                                    child: Icon(Icons.close_rounded, size: 12, color: Colors.white),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              _contacts.displayNameFor(id),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 11.5),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        const Divider(height: 1),
        Expanded(
          child: contacts.isEmpty && typedOnly.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'Add people by their Personal ID above.\nSaved contacts show up here.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
                    ),
                  ),
                )
              : ListView(
                  children: [
                    for (final c in contacts)
                      CheckboxListTile(
                        value: _selected.contains(c.personalId),
                        onChanged: (_) => _toggle(c.personalId),
                        activeColor: AppTheme.brandAccent,
                        secondary: ZymoAvatar(personalId: c.personalId),
                        title: Text(c.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Text('ID ${c.personalId}'),
                      ),
                  ],
                ),
        ),
      ],
    );
  }
}

/// New group: name + members (like WhatsApp's "New group").
class NewGroupScreen extends StatefulWidget {
  const NewGroupScreen({super.key, required this.myPersonalId});

  final String myPersonalId;

  @override
  State<NewGroupScreen> createState() => _NewGroupScreenState();
}

class _NewGroupScreenState extends State<NewGroupScreen> {
  final _name = TextEditingController();
  List<String> _members = const [];
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      _snack('Give the group a name.');
      return;
    }
    if (_members.isEmpty) {
      _snack('Add at least one person.');
      return;
    }
    setState(() => _busy = true);
    final res = await GroupService.instance.create(name, _members);
    if (!mounted) return;
    setState(() => _busy = false);
    if (res.error != null) {
      _snack(res.error!);
      return;
    }
    final skipped = _members.length - (res.group!.members.length - 1);
    if (skipped > 0) _snack('$skipped ID(s) were not found and were left out.');
    Navigator.of(context).pop(res.group);
  }

  void _snack(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text), behavior: SnackBarBehavior.floating));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('New group')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _busy ? null : _create,
        backgroundColor: AppTheme.brandAccent,
        foregroundColor: Colors.white,
        icon: _busy
            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
            : const Icon(Icons.check_rounded),
        label: Text(_members.isEmpty ? 'Create' : 'Create (${_members.length + 1})'),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: Row(
              children: [
                const CircleAvatar(
                  radius: 26,
                  backgroundColor: AppTheme.brandAccent,
                  child: Icon(Icons.groups_rounded, color: Colors.white, size: 28),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: TextField(
                    controller: _name,
                    maxLength: 50,
                    autofocus: true,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: const InputDecoration(hintText: 'Group name'),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            child: Text(
              'Members',
              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
          ),
          Expanded(
            child: MemberPicker(
              myPersonalId: widget.myPersonalId,
              onChanged: (ids) => setState(() => _members = ids),
            ),
          ),
        ],
      ),
    );
  }
}
