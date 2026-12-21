import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/profile_service.dart';
import '../theme/app_theme.dart';
import '../widgets/zymo_avatar.dart';

/// My profile, like WhatsApp's: photo, name and "about". Others see them next
/// to my Personal ID.
class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key, required this.personalId});

  final String personalId;

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final ProfileService _profiles = ProfileService.instance;
  late final TextEditingController _name;
  late final TextEditingController _about;
  bool _saving = false;
  bool _photoBusy = false;

  @override
  void initState() {
    super.initState();
    final me = _profiles.profileOf(widget.personalId);
    _name = TextEditingController(text: me?.name ?? '');
    _about = TextEditingController(text: me?.about ?? '');
    // Get the saved values from the server too (another device may have changed them).
    _profiles.refresh([widget.personalId]).then((_) {
      if (!mounted) return;
      final fresh = _profiles.profileOf(widget.personalId);
      if (fresh == null) return;
      if (_name.text.isEmpty) _name.text = fresh.name;
      if (_about.text.isEmpty) _about.text = fresh.about;
      setState(() {});
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _about.dispose();
    super.dispose();
  }

  void _snack(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text), behavior: SnackBarBehavior.floating));
  }

  Future<void> _pickPhoto() async {
    final result = await FilePicker.platform.pickFiles(type: FileType.image, withData: true);
    final bytes = result?.files.firstOrNull?.bytes;
    if (bytes == null) return;
    if (bytes.length > 15 * 1024 * 1024) {
      _snack('This picture is too large.');
      return;
    }
    setState(() => _photoBusy = true);
    final error = await _profiles.setMyPhoto(widget.personalId, bytes);
    if (!mounted) return;
    setState(() => _photoBusy = false);
    _snack(error ?? 'Profile photo updated');
  }

  Future<void> _removePhoto() async {
    setState(() => _photoBusy = true);
    final error = await _profiles.setMyPhoto(widget.personalId, null);
    if (!mounted) return;
    setState(() => _photoBusy = false);
    _snack(error ?? 'Profile photo removed');
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    final error = await _profiles.saveMine(
      widget.personalId,
      name: _name.text,
      about: _about.text,
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (error != null) {
      _snack(error);
      return;
    }
    _snack('Profile saved');
    Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final secondary = isDark ? AppTheme.darkSecondaryText : AppTheme.lightSecondaryText;
    final hasPhoto = _profiles.avatarUrl(widget.personalId) != null;

    return Scaffold(
      appBar: AppBar(title: const Text('Profile')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 24, 20, 32),
        children: [
          Center(
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                ValueListenableBuilder<int>(
                  valueListenable: _profiles.changes,
                  builder: (_, __, ___) => ZymoAvatar(personalId: widget.personalId, radius: 72),
                ),
                if (_photoBusy)
                  const Positioned.fill(
                    child: Center(child: CircularProgressIndicator(color: AppTheme.brandAccent)),
                  ),
                Positioned(
                  right: 0,
                  bottom: 0,
                  child: Material(
                    color: AppTheme.brandAccent,
                    shape: const CircleBorder(),
                    child: PopupMenuButton<String>(
                      tooltip: 'Change photo',
                      icon: const Icon(Icons.photo_camera_rounded, color: Colors.white),
                      onSelected: (v) => v == 'remove' ? _removePhoto() : _pickPhoto(),
                      itemBuilder: (_) => [
                        const PopupMenuItem(value: 'pick', child: Text('Choose photo')),
                        if (hasPhoto) const PopupMenuItem(value: 'remove', child: Text('Remove photo')),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 28),
          TextField(
            controller: _name,
            maxLength: ProfileService.maxNameLength,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(
              labelText: 'Name',
              prefixIcon: Icon(Icons.person_outline_rounded),
            ),
          ),
          Text(
            'People see this name next to your ID. Contacts who saved you see the name they gave you.',
            style: TextStyle(color: secondary, fontSize: 12.5),
          ),
          const SizedBox(height: 18),
          TextField(
            controller: _about,
            maxLength: ProfileService.maxAboutLength,
            minLines: 1,
            maxLines: 3,
            decoration: const InputDecoration(
              labelText: 'About',
              hintText: 'Hey there! I am using Zymo Call.',
              prefixIcon: Icon(Icons.info_outline_rounded),
            ),
          ),
          const SizedBox(height: 18),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.tag_rounded),
            title: Text('ID ${widget.personalId}'),
            subtitle: Text('Your Personal ID', style: TextStyle(color: secondary)),
            trailing: IconButton(
              tooltip: 'Copy',
              icon: const Icon(Icons.copy_rounded),
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: widget.personalId));
                _snack('ID copied');
              },
            ),
          ),
          const SizedBox(height: 18),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: AppTheme.brandAccent,
              foregroundColor: Colors.white,
              minimumSize: const Size.fromHeight(48),
            ),
            onPressed: _saving ? null : _save,
            child: _saving
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Text('Save'),
          ),
          const SizedBox(height: 12),
          Text(
            'Your photo, name and about can be seen by anyone who knows your ID.',
            textAlign: TextAlign.center,
            style: TextStyle(color: secondary, fontSize: 12.5),
          ),
        ],
      ),
    );
  }
}
