import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../common/document_controller.dart';
import '../common/reader_contract.dart';
import '../common/text_lines_controller.dart';
import 'markdown_anchors.dart';
import 'markdown_stats.dart';

/// A Markdown document for [MarkdownView]: it loads, decodes and searches the
/// source like plain text ([TextLinesController]) and adds how it is shown.
///
/// [viewMode] picks Preview, Code or Split. Searching from Preview switches to
/// Code, because matches are highlighted in the source. The reading position
/// is one 0..1 ratio shared by every mode, so switching modes, split scrolling
/// and a saved position all agree.
class MarkdownController extends TextLinesController {
  /// Opens a document in [mode] (Preview unless told otherwise).
  MarkdownController({
    super.initialPosition,
    super.onPositionChanged,
    this.baseDirectory,
    MarkdownViewMode mode = MarkdownViewMode.preview,
  }) : viewMode = ValueNotifier(mode),
       _baseFromApp = baseDirectory != null;

  /// The file's headings (`#` to `######` and `===`/`---` underlined,
  /// outside code blocks) as plain text, nested by level; the target is the
  /// line number (from 1). See [markdownOutline].
  @override
  Future<List<OutlineEntry>> outline() async => markdownOutline(lines);

  /// Whether the app passed [baseDirectory]; otherwise each [loadFile] sets it.
  final bool _baseFromApp;

  /// Whether [extension] (with or without the dot) names a Markdown file.
  static bool isMarkdownExtension(String extension) =>
      const {'md', 'markdown'}.contains(extension.toLowerCase().replaceFirst('.', ''));

  /// How the document is shown.
  final ValueNotifier<MarkdownViewMode> viewMode;

  /// Where relative image paths resolve from. Each [loadFile] sets it to that
  /// file's folder, unless one was passed to the constructor.
  String? baseDirectory;

  /// Source-equivalent offset per line in the saved position, so a saved
  /// offset doesn't depend on the font size or the mode it was read in.
  static const double unitsPerLine = 20;

  /// Shows the document in [mode].
  void setViewMode(MarkdownViewMode mode) => viewMode.value = mode;

  @override
  Future<void> loadFile(String path) {
    if (!_baseFromApp) baseDirectory = p.dirname(path);
    return super.loadFile(path);
  }

  @override
  Future<void> loadBytes(Uint8List bytes) async {
    _stats = null;
    await super.loadBytes(bytes);
  }

  MarkdownStats? _stats;

  /// Counts for the loaded source, computed once per load.
  MarkdownStats get stats => _stats ??= MarkdownStats.of(lines);

  /// The whole source, for copying.
  String get source => lines.join('\n');

  /// Finds [query] in the source; from Preview this shows the source first.
  @override
  void search(String query) {
    if (query.isNotEmpty && viewMode.value == MarkdownViewMode.preview) viewMode.value = MarkdownViewMode.code;
    super.search(query);
  }

  @override
  void nextMatch() {
    _showSourceForMatches();
    super.nextMatch();
  }

  @override
  void previousMatch() {
    _showSourceForMatches();
    super.previousMatch();
  }

  void _showSourceForMatches() {
    if (matches.isNotEmpty && viewMode.value == MarkdownViewMode.preview) viewMode.value = MarkdownViewMode.code;
  }

  /// The source view scrolls to the current match itself, as it listens to
  /// this controller.
  @override
  void revealLine(int lineIndex) {}

  // ---- Where the reader is

  double _ratio = -1;

  /// The saved position as a 0..1 ratio of the document.
  double get initialRatio {
    final total = lines.length * unitsPerLine;
    return total <= 0 ? 0 : (initialScrollOffset / total).clamp(0.0, 1.0);
  }

  /// Set by the view: scrolls the source so line [line] (from 0) is at the top.
  @internal
  void Function(int line)? lineJumper;

  /// [MarkdownView] reports every scroll here, as a ratio in 0..1.
  @internal
  void onMarkdownScrolled(double ratio) {
    _ratio = ratio.clamp(0.0, 1.0);
    updateLineLocation(topLine);
    reportPosition();
  }

  @override
  int get topLine => lines.isEmpty || _ratio < 0 ? 0 : (_ratio * (lines.length - 1)).floor();

  @override
  ReadingPosition get position => {
    PositionKeys.scrollOffset: (_ratio < 0 ? initialRatio : _ratio) * lines.length * unitsPerLine,
    if (_ratio >= 0) PositionKeys.line: topLine,
  };

  /// Scrolls line [number] (from 1) to the top of the source, showing it first
  /// when only the preview is up.
  @override
  void goTo(int number) {
    final jump = lineJumper;
    if (lines.isEmpty || jump == null) return deferGoTo(number);
    if (viewMode.value == MarkdownViewMode.preview) viewMode.value = MarkdownViewMode.code;
    jump(number.clamp(1, lines.length) - 1);
  }

  /// Set by the view: scrolls the preview to the [occurrence]-th (from 0)
  /// heading whose plain text is [title]; false when the preview has none.
  @internal
  bool Function(String title, int occurrence)? previewHeadingRevealer;

  /// Moves to [entry]'s heading. With only the preview up, the preview
  /// scrolls to it and stays up; otherwise this is [goTo] with its line.
  @override
  void goToOutlineEntry(OutlineEntry entry) {
    final reveal = previewHeadingRevealer;
    final target = entry.target;
    if (reveal != null && target != null && lines.isNotEmpty && viewMode.value == MarkdownViewMode.preview) {
      // The same title can repeat: find which one this is, matching titles
      // as the preview does (any case). The outline holds the top-level
      // headings, as the preview counts them.
      final key = markdownHeadingKey(entry.title);
      final occurrence = markdownOutline(lines)
          .where((e) => (e.target ?? 0) < target && markdownHeadingKey(e.title) == key)
          .length;
      if (reveal(entry.title, occurrence)) return;
    }
    super.goToOutlineEntry(entry);
  }

  @override
  void dispose() {
    viewMode.dispose();
    super.dispose();
  }
}

/// The headings of Markdown [lines] as outline entries, nested by level
/// (level 0 for `#` and `===`): ATX headings (`#` to `######`) and setext
/// headings (a paragraph underlined with `===` or `---`). Code blocks and a
/// leading YAML front matter block are skipped. A title is plain text:
/// emphasis, code marks, link targets and HTML tags are dropped, an image
/// gives its alt text. The target is the line number (from 1) where the
/// heading's text starts.
List<OutlineEntry> markdownOutline(List<String> lines) {
  final entries = <OutlineEntry>[];
  final atx = RegExp(r'^ {0,3}(#{1,6})(?:[ \t]+(.*?))?[ \t]*$');
  final closingHashes = RegExp(r'(?:^|[ \t]+)#+$');
  final fenceOpen = RegExp(r'^ {0,3}(`{3,}|~{3,})(.*)$');
  final fenceClose = RegExp(r'^ {0,3}(`{3,}|~{3,})[ \t]*$');
  final setext = RegExp(r'^ {0,3}(=+|-+)[ \t]*$');
  final thematicBreak = RegExp(r'^ {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$');
  // Lines that start a block an underline can't turn into a heading: list
  // items, quotes, and HTML blocks that don't start inside a paragraph.
  final container = RegExp(r'^ {0,3}(?:[-+*](?:[ \t]|$)|\d{1,9}[.)](?:[ \t]|$)|>)');
  final htmlBlock = RegExp(r'^ {0,3}<[A-Za-z/!?]');
  final tableDelimiter = RegExp(r'^ {0,3}\|?[ \t]*:?-+:?[ \t]*(?:\|[ \t]*:?-+:?[ \t]*)*\|?[ \t]*$');

  void add(String raw, int level, int line) {
    final title = markdownInlinePlainText(raw);
    if (title.isNotEmpty) entries.add(OutlineEntry(title: title, level: level, target: line + 1));
  }

  String? fence;
  int? paragraph; // first line of the open paragraph
  var inContainer = false; // inside a list item, quote, table or HTML block
  for (var i = markdownFrontMatterEnd(lines); i < lines.length; i++) {
    final line = lines[i];
    if (fence != null) {
      // A closing fence has no info string.
      final close = fenceClose.firstMatch(line)?.group(1);
      if (close != null && close[0] == fence[0] && close.length >= fence.length) fence = null;
      continue;
    }
    // Indented under a list item or quote: part of it, so not a heading.
    final nested = inContainer && (line.startsWith('  ') || line.startsWith('\t'));
    final open = fenceOpen.firstMatch(line);
    if (open != null && !(open.group(1)![0] == '`' && open.group(2)!.contains('`'))) {
      fence = open.group(1);
      paragraph = null;
      // A fence, heading or break at the margin ends a list or quote.
      if (!nested) inContainer = false;
      continue;
    }
    if (line.trim().isEmpty) {
      paragraph = null;
      inContainer = false;
      continue;
    }
    if (nested) continue;
    final underline = setext.firstMatch(line);
    if (paragraph != null && underline != null) {
      add(lines.sublist(paragraph, i).join(' '), underline.group(1)![0] == '=' ? 0 : 1, paragraph);
      paragraph = null;
      continue;
    }
    final heading = atx.firstMatch(line);
    if (heading != null) {
      // A closing `#` run counts only after a space: `# C#` keeps its `#`.
      add((heading.group(2) ?? '').replaceFirst(closingHashes, ''), heading.group(1)!.length - 1, i);
      paragraph = null;
      inContainer = false;
      continue;
    }
    if (thematicBreak.hasMatch(line)) {
      paragraph = null;
      inContainer = false;
      continue;
    }
    if (container.hasMatch(line) ||
        (paragraph == null && htmlBlock.hasMatch(line)) ||
        (paragraph != null && line.contains('|') && tableDelimiter.hasMatch(line))) {
      paragraph = null;
      inContainer = true;
      continue;
    }
    if (inContainer || paragraph != null) continue;
    // Indented code, unless it continues a paragraph.
    if (line.startsWith('    ') || line.startsWith('\t')) continue;
    paragraph = i;
  }
  return entries;
}
