import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_info.dart';
import '../widgets/link_widgets.dart';

/// Terms of Use: everyone accepts them before using Zymo Call (Google Play
/// requires it for apps where people send each other messages).
class TermsService {
  TermsService._();

  static const String _key = 'zymo_terms_accepted_v1';

  static Future<bool> accepted() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_key) ?? false;
  }

  static Future<void> accept() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_key, true);
  }

  /// For people who started using the app before the Terms existed: a
  /// dialog that can't be skipped.
  static Future<void> askIfNeeded(BuildContext context) async {
    if (await accepted() || !context.mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: const Text('Terms of Use'),
          content: const TermsText(),
          actions: [
            FilledButton(
              onPressed: () async {
                await accept();
                if (ctx.mounted) Navigator.of(ctx).pop();
              },
              child: const Text('I agree'),
            ),
          ],
        ),
      ),
    );
  }
}

/// "By continuing you agree to the Terms of Use and Privacy Policy" with
/// both opening in the browser.
class TermsText extends StatelessWidget {
  const TermsText({super.key, this.prefix = 'To use Zymo Call, please read and agree to the '});

  final String prefix;

  @override
  Widget build(BuildContext context) {
    final linkStyle = TextStyle(
      color: Theme.of(context).colorScheme.primary,
      decoration: TextDecoration.underline,
    );
    return Wrap(
      children: [
        Text(prefix),
        InkWell(onTap: () => openLink(AppInfo.termsUrl), child: Text('Terms of Use', style: linkStyle)),
        const Text(' and '),
        InkWell(onTap: () => openLink(AppInfo.privacyUrl), child: Text('Privacy Policy', style: linkStyle)),
        const Text('. Harassment, spam, illegal content and any content that exploits children are not allowed; '
            'you can block and report anyone.'),
      ],
    );
  }
}
