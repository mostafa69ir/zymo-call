import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/link_preview_service.dart';
import '../theme/app_theme.dart';

/// Opens [url] in the browser (outside the app).
Future<void> openLink(String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) return;
  await launchUrl(uri, mode: LaunchMode.externalApplication);
}

/// Message text where web links are underlined and open on tap.
class LinkifiedText extends StatefulWidget {
  const LinkifiedText(this.text, {super.key, required this.style, this.linkColor});

  final String text;
  final TextStyle style;
  final Color? linkColor;

  @override
  State<LinkifiedText> createState() => _LinkifiedTextState();
}

class _LinkifiedTextState extends State<LinkifiedText> {
  final List<TapGestureRecognizer> _recognizers = [];

  void _disposeRecognizers() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.text;
    final links = LinkPreviewService.findLinks(text);
    if (links.isEmpty) return Text(text, style: widget.style);

    _disposeRecognizers();
    final spans = <InlineSpan>[];
    var pos = 0;
    for (final link in links) {
      if (link.start > pos) spans.add(TextSpan(text: text.substring(pos, link.start)));
      final r = TapGestureRecognizer()..onTap = () => openLink(link.url);
      _recognizers.add(r);
      spans.add(TextSpan(
        text: text.substring(link.start, link.end),
        style: TextStyle(
          color: widget.linkColor ?? const Color(0xFF53BDEB),
          decoration: TextDecoration.underline,
          decorationColor: (widget.linkColor ?? const Color(0xFF53BDEB)).withValues(alpha: 0.6),
        ),
        recognizer: r,
      ));
      pos = link.end;
    }
    if (pos < text.length) spans.add(TextSpan(text: text.substring(pos)));
    return Text.rich(TextSpan(style: widget.style, children: spans));
  }
}

/// The preview card inside a message bubble: picture, title, text and site.
class LinkPreviewCard extends StatelessWidget {
  const LinkPreviewCard({super.key, required this.data, required this.isDark, required this.textColor, required this.metaColor});

  final LinkPreviewData data;
  final bool isDark;
  final Color textColor;
  final Color metaColor;

  @override
  Widget build(BuildContext context) {
    final image = data.imageUrl;
    return Material(
      color: Colors.black.withValues(alpha: isDark ? 0.22 : 0.06),
      borderRadius: BorderRadius.circular(8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => openLink(data.url),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (image != null)
                Image.network(
                  image,
                  height: 150,
                  width: 320,
                  fit: BoxFit.cover,
                  // No picture (blocked, removed, not an image): just leave it out.
                  errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                  loadingBuilder: (_, child, progress) => progress == null
                      ? child
                      : Container(height: 150, color: Colors.black.withValues(alpha: 0.15)),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      data.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: textColor, fontWeight: FontWeight.w600, fontSize: 14),
                    ),
                    if (data.description.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        data.description,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: metaColor, fontSize: 12.5),
                      ),
                    ],
                    const SizedBox(height: 3),
                    Text(
                      data.siteName.isNotEmpty ? data.siteName : (Uri.tryParse(data.url)?.host ?? ''),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: metaColor.withValues(alpha: 0.85), fontSize: 11.5),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The preview shown above the message box while typing a link; the X
/// sends the message without it (like WhatsApp).
class ComposerLinkPreview extends StatelessWidget {
  const ComposerLinkPreview({
    super.key,
    required this.data,
    required this.loading,
    required this.isDark,
    required this.onClose,
  });

  final LinkPreviewData? data;
  final bool loading;
  final bool isDark;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final secondary = isDark ? AppTheme.darkSecondaryText : AppTheme.lightSecondaryText;
    final d = data;
    final image = d?.imageUrl;
    return Container(
      color: isDark ? AppTheme.darkCard : AppTheme.lightScaffold,
      padding: const EdgeInsets.fromLTRB(10, 8, 4, 0),
      child: Container(
        decoration: BoxDecoration(
          color: isDark ? AppTheme.darkElevated : Colors.white,
          borderRadius: BorderRadius.circular(10),
          border: const Border(left: BorderSide(color: AppTheme.emerald, width: 3)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Row(
          children: [
            if (image != null)
              Image.network(
                image,
                width: 64,
                height: 64,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => const SizedBox(width: 0, height: 64),
              ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
                child: loading || d == null
                    ? Row(
                        children: [
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.brandAccent),
                          ),
                          const SizedBox(width: 10),
                          Text('Getting link preview…', style: TextStyle(color: secondary, fontSize: 13)),
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            d.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
                          ),
                          if (d.description.isNotEmpty)
                            Text(
                              d.description,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: secondary, fontSize: 12),
                            ),
                        ],
                      ),
              ),
            ),
            IconButton(
              tooltip: 'Remove preview',
              icon: Icon(Icons.close_rounded, size: 20, color: secondary),
              onPressed: onClose,
            ),
          ],
        ),
      ),
    );
  }
}
