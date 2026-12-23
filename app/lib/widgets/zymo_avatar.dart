import 'package:flutter/material.dart';

import '../services/contacts_service.dart';
import '../services/group_service.dart';
import '../services/profile_service.dart';
import '../theme/app_theme.dart';

/// Round picture of a user: their profile photo, or their initials on a
/// colour of their own when they have none (like WhatsApp).
class ZymoAvatar extends StatelessWidget {
  const ZymoAvatar({super.key, required this.personalId, this.radius = 20});

  final String personalId;
  final double radius;

  @override
  Widget build(BuildContext context) {
    // Group chats: a group icon on the group's own colour.
    if (GroupService.isGroupKey(personalId)) {
      final color = AppTheme.avatarColorFor(personalId);
      return CircleAvatar(
        radius: radius,
        backgroundColor: color.withValues(alpha: 0.18),
        child: Icon(Icons.groups_rounded, color: color, size: radius * 1.1),
      );
    }
    final profiles = ProfileService.instance;
    return ValueListenableBuilder<int>(
      valueListenable: profiles.changes,
      builder: (context, _, __) {
        profiles.ensure(personalId);
        final color = AppTheme.avatarColorFor(personalId);
        final initials = Text(
          ContactsService.instance.avatarLabelFor(personalId),
          style: TextStyle(
            color: color,
            fontWeight: FontWeight.bold,
            fontSize: radius * 0.66,
          ),
        );
        final url = profiles.avatarUrl(personalId);
        return CircleAvatar(
          radius: radius,
          backgroundColor: color.withValues(alpha: 0.18),
          child: url == null
              ? initials
              : ClipOval(
                  child: Image.network(
                    url,
                    width: radius * 2,
                    height: radius * 2,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                    errorBuilder: (_, __, ___) => initials,
                  ),
                ),
        );
      },
    );
  }
}
