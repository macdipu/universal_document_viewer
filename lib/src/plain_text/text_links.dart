import '../common/document_links.dart';

/// Longest line [findTextLinks] looks at: longer lines (minified data, a
/// base64 blob) are left as plain text rather than scanned.
const int maxLinkDetectionLineLength = 2000;

/// An address written in a line of text: [start] to [end] (exclusive), to
/// be opened as [target].
typedef TextLink = ({int start, int end, String target});

final _candidate = RegExp(
  r'\b(?:https?://|mailto:|www\.)[^\s<>"]+'
  r'|[A-Za-z0-9._%+\-]+@[A-Za-z0-9\-]+(?:\.[A-Za-z0-9\-]+)*\.[A-Za-z]{2,}',
  caseSensitive: false,
);

/// The web and e-mail addresses in [line] (`http(s)://`, `www.`, `mailto:`
/// and bare e-mail addresses), in order.
///
/// Trailing punctuation that ends a sentence (`.`, `,`, `;`, `:`, `!`, `?`,
/// quotes) and closing brackets without an opening one in the address are
/// left out, so `(see https://x.org/a_(b)).` gives `https://x.org/a_(b)`.
/// Only addresses the viewer would open count. Lines longer than
/// [maxLinkDetectionLineLength] aren't scanned.
List<TextLink> findTextLinks(String line) {
  if (line.length > maxLinkDetectionLineLength) return const [];
  // Every address has one of these; most lines have none and stop here.
  if (!line.contains('://') && !line.contains('@') && !line.contains('www.') && !line.contains('mailto:')) {
    return const [];
  }
  final links = <TextLink>[];
  for (final match in _candidate.allMatches(line)) {
    var end = match.end;
    while (end > match.start) {
      final last = line[end - 1];
      if ('.,;:!?\'"'.contains(last)) {
        end--;
      } else if (last == ')' || last == ']' || last == '}') {
        final open = switch (last) {
          ')' => '(',
          ']' => '[',
          _ => '{',
        };
        final text = line.substring(match.start, end);
        if (open.allMatches(text).length < last.allMatches(text).length) {
          end--;
        } else {
          break;
        }
      } else {
        break;
      }
    }
    final text = line.substring(match.start, end);
    if (normalizeExternalLink(text) == null) continue;
    links.add((start: match.start, end: end, target: text));
  }
  return links;
}
