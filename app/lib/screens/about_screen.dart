import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config/app_info.dart';
import '../theme/app_theme.dart';
import '../widgets/zymo_logo.dart';

class AboutScreen extends StatelessWidget {
  const AboutScreen({super.key});

  Future<void> _openSource(BuildContext context) async {
    final opened = await launchUrl(
      Uri.parse(AppInfo.sourceCode),
      mode: LaunchMode.externalApplication,
    );
    if (!opened && context.mounted) {
      await _copy(context, AppInfo.sourceCode, 'Source code link');
    }
  }

  Future<void> _copy(BuildContext context, String value, String label) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('$label copied to clipboard'),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('About'),
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 30, horizontal: 22),
                      child: Column(
                        children: [
                          const ZymoLogo(size: 74, withShadow: true),
                          const SizedBox(height: 16),
                          Text(
                            AppInfo.appName,
                            style: theme.textTheme.headlineSmall?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
                            decoration: BoxDecoration(
                              color: AppTheme.emerald.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              'Version ${AppInfo.version} (Build ${AppInfo.buildNumber})',
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: AppTheme.emerald,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(height: 14),
                          Text(
                            'Private, peer-to-peer messaging, voice calls, and HD video calls across iOS, Android, and Web.',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Card(
                    child: Column(
                      children: [
                        ListTile(
                          leading: const Icon(Icons.person_outline_rounded, color: AppTheme.emerald),
                          title: const Text('Developer'),
                          subtitle: const Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(height: 2),
                              Text(
                                AppInfo.developerNameEn,
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                              Text(AppInfo.developerNameFa),
                            ],
                          ),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          leading: const Icon(Icons.language_rounded, color: AppTheme.emerald),
                          title: const Text('Website'),
                          subtitle: const Text(AppInfo.website),
                          trailing: IconButton(
                            tooltip: 'Copy website',
                            icon: const Icon(Icons.copy_rounded, size: 19),
                            onPressed: () => _copy(context, AppInfo.website, 'Website URL'),
                          ),
                          onTap: () => _copy(context, AppInfo.website, 'Website URL'),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          leading: const Icon(Icons.mail_outline_rounded, color: AppTheme.emerald),
                          title: const Text('Email'),
                          subtitle: const Text(AppInfo.email),
                          trailing: IconButton(
                            tooltip: 'Copy email',
                            icon: const Icon(Icons.copy_rounded, size: 19),
                            onPressed: () => _copy(context, AppInfo.email, 'Email'),
                          ),
                          onTap: () => _copy(context, AppInfo.email, 'Email'),
                        ),
                        const Divider(height: 1),
                        ListTile(
                          leading: const Icon(Icons.code_rounded, color: AppTheme.emerald),
                          title: const Text('Source code'),
                          subtitle: const Text('Free software · ${AppInfo.license}'),
                          trailing: const Icon(Icons.open_in_new_rounded, size: 19),
                          onTap: () => _openSource(context),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
