import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

class MarkdownViewerPage extends StatelessWidget {
  final String markdown;
  final String? title;

  const MarkdownViewerPage({super.key, required this.markdown, this.title});

  static const _codeBackground = Color(0xFFEEF0F3);

  /// Strips YAML frontmatter from markdown content.
  /// Frontmatter is delimited by '---' at the start and end.
  String _stripFrontmatter(String content) {
    final trimmed = content.trimLeft();
    if (!trimmed.startsWith('---')) {
      return content;
    }

    // Find the closing '---'
    final endIndex = trimmed.indexOf('---', 3);
    if (endIndex == -1) {
      return content;
    }

    // Return content after the closing '---'
    return trimmed.substring(endIndex + 3).trimLeft();
  }

  Future<void> _onTapLink(String url, String title) async {
    final uri = Uri.tryParse(url);
    if (uri != null && await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strippedMarkdown = _stripFrontmatter(markdown);
    final theme = Theme.of(context);
    final body = theme.textTheme.bodyMedium;
    TextStyle? heading(double fontSize) =>
        body?.copyWith(fontWeight: FontWeight.bold, fontSize: fontSize);

    return Scaffold(
      appBar: AppBar(
        backgroundColor: theme.colorScheme.inversePrimary,
        title: Text(title ?? 'Notes'),
      ),
      body: SelectionArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: GptMarkdownTheme(
            gptThemeData: GptMarkdownThemeData(
              brightness: theme.brightness,
              h1: heading(28),
              h2: heading(22),
              h3: heading(18),
              h4: heading(16),
              h5: heading(14),
              autoAddDividerLineAfterH1: false,
              inlineCode: const InlineCodeStyle(
                fontFamily: 'monospace',
                backgroundColor: _codeBackground,
              ),
              styleSheet: const GptMarkdownStyleSheet(
                codeBlock: CodeBlockStyle(
                  backgroundColor: _codeBackground,
                  borderRadius: Radius.circular(4),
                ),
              ),
            ),
            child: GptMarkdown(
              strippedMarkdown,
              style: body,
              onLinkTap: _onTapLink,
            ),
          ),
        ),
      ),
    );
  }
}
