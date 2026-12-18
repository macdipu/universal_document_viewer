// Internal to the Markdown viewer: not exported.

import 'package:markdown/markdown.dart' as md;

/// Matches an inline HTML tag such as `<b>`, `</span>` or `<img src="x"/>`.
final _htmlTag = RegExp(r'</?[A-Za-z][A-Za-z0-9-]*(?:\s[^<>]*)?/?>');

/// The readable text of inline Markdown [nodes]: emphasis and code marks,
/// link targets and HTML tags dropped; an image gives its alt text unless
/// [imageAlt] is false. Whitespace is trimmed, and each run of it collapsed
/// to one space unless [collapseWhitespace] is false (a slug keeps a `-`
/// per space, as GitHub's does).
String markdownPlainText(Iterable<md.Node>? nodes, {bool imageAlt = true, bool collapseWhitespace = true}) {
  final out = StringBuffer();
  void walk(Iterable<md.Node>? nodes, {required bool code}) {
    for (final node in nodes ?? const <md.Node>[]) {
      if (node is md.Text) {
        out.write(code ? node.text : node.text.replaceAll(_htmlTag, ''));
      } else if (node is md.Element) {
        switch (node.tag) {
          case 'img':
            if (imageAlt) out.write(node.attributes['alt'] ?? '');
          case 'br':
            out.write(' ');
          default:
            walk(node.children, code: code || node.tag == 'code');
        }
      }
    }
  }

  walk(nodes, code: false);
  final text = out.toString();
  return (collapseWhitespace ? text.replaceAll(RegExp(r'\s+'), ' ') : text).trim();
}

/// The readable text of one line of inline Markdown [source], as
/// [markdownPlainText] gives it: `**Setup** [docs](x)` is `Setup docs`.
String markdownInlinePlainText(String source) {
  try {
    final nodes = md.Document(extensionSet: md.ExtensionSet.gitHubFlavored, encodeHtml: false).parseInline(source);
    return markdownPlainText(nodes);
  } catch (_) {
    return source.trim();
  }
}

/// GitHub's anchor for a heading whose text is [text]: lower case, with
/// punctuation and symbols removed (except `-` and `_`) and each space
/// turned into `-`. [MarkdownSlugger] adds the suffix for repeats.
String markdownSlug(String text) =>
    text.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{M}\p{N}\p{Pc}\- ]', unicode: true), '').replaceAll(' ', '-');

/// Gives each heading of one document its GitHub anchor: the second
/// `Intro` is `intro-1`, the third `intro-2`, and so on.
class MarkdownSlugger {
  final _seen = <String, int>{};

  /// The anchor of the next heading, whose text is [text].
  String slug(String text) {
    final base = markdownSlug(text);
    var slug = base;
    while (_seen.containsKey(slug)) {
      final n = _seen[base]! + 1;
      _seen[base] = n;
      slug = '$base-$n';
    }
    _seen[slug] = 0;
    return slug;
  }
}

/// How a heading's plain-text [title] is matched between the outline and
/// the preview: whitespace collapsed, trimmed, lower case.
String markdownHeadingKey(String title) => title.replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();

/// The index of the first line after a YAML front matter block, or 0 when
/// [lines] has none. Front matter is `---` on the first line up to a
/// closing `---` or `...`, holding at least one `key:` line, where every
/// other line is blank, a `#comment`, a `- item` or indented; a line that
/// would be a Markdown heading (`# Title`) means it isn't front matter, but
/// a thematic break and what follows.
int markdownFrontMatterEnd(List<String> lines) {
  if (lines.isEmpty || lines.first.trimRight() != '---') return 0;
  final key = RegExp(r'''^[A-Za-z0-9_"'][^:]*:(?:[ \t]|$)''');
  final item = RegExp(r'^[ \t]*-(?:[ \t]|$)');
  final atxHeading = RegExp(r'^ {0,3}#{1,6}(?:[ \t]|$)');
  var hasKey = false;
  for (var i = 1; i < lines.length; i++) {
    final line = lines[i].trimRight();
    if (line == '---' || line == '...') return hasKey ? i + 1 : 0;
    if (line.trim().isEmpty) continue;
    if (atxHeading.hasMatch(line)) return 0;
    if (key.hasMatch(line)) {
      hasKey = true;
    } else if (!(line.startsWith('#') || item.hasMatch(line) || line.startsWith(' ') || line.startsWith('\t'))) {
      return 0;
    }
  }
  return 0;
}

/// How an anchor written in a link (`#Some%20Heading`) is looked up: percent
/// decoded, lower case, without GitHub's `user-content-` prefix.
String normalizeMarkdownAnchor(String fragment) {
  var text = fragment.startsWith('#') ? fragment.substring(1) : fragment;
  try {
    text = Uri.decodeComponent(text);
  } catch (_) {
    // Not valid percent-encoding: use it as written.
  }
  text = text.trim().toLowerCase();
  const prefix = 'user-content-';
  if (text.startsWith(prefix)) text = text.substring(prefix.length);
  return text;
}
