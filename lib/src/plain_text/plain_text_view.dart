import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../common/document_links.dart';
import '../common/document_selection_area.dart';
import '../common/document_viewer_theme.dart';
import '../common/link_spans.dart';
import '../common/match_spans.dart';
import 'plain_text_controller.dart';
import 'text_line_metrics.dart';
import 'text_links.dart';

/// Shows a [PlainTextController]'s document as scrolling lines.
///
/// Long lines wrap or scroll sideways ([PlainTextController.wrap]); the
/// text is [fontSize] times [PlainTextController.zoom]. Search matches are
/// highlighted, the current one apart from the rest. Reopens at
/// [PlainTextController.initialScrollOffset] and reports scrolling back to
/// the controller.
///
/// Web and e-mail addresses in the text (`https://...`, `www....`,
/// `mailto:...`, `name@example.com`) are drawn as links and open outside
/// the app when tapped, unless [detectLinks] is false.
class PlainTextView extends StatefulWidget {
  /// Shows [controller]'s document, at [fontSize] before zoom.
  const PlainTextView({super.key, required this.controller, this.fontSize = 16, this.detectLinks = true});

  /// The document to show.
  final PlainTextController controller;

  /// The text size at zoom 1, in logical pixels.
  final double fontSize;

  /// Whether addresses in the text are tappable links. Only lines on
  /// screen are scanned, and very long lines are left as plain text.
  final bool detectLinks;

  @override
  State<PlainTextView> createState() => _PlainTextViewState();
}

class _PlainTextViewState extends State<PlainTextView> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _restoreInitialOffset());
    widget.controller.scrollController.addListener(_onScroll);
  }

  void _onScroll() => widget.controller.onScrolled(widget.controller.scrollController.offset);

  void _restoreInitialOffset() {
    final controller = widget.controller;
    if (controller.scrollController.hasClients && controller.initialScrollOffset > 0) {
      final max = controller.scrollController.position.maxScrollExtent;
      controller.scrollController.jumpTo(controller.initialScrollOffset.clamp(0.0, max));
    }
  }

  @override
  void didUpdateWidget(PlainTextView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == widget.controller) return;
    oldWidget.controller.scrollController.removeListener(_onScroll);
    oldWidget.controller.lineOffsetResolver = null;
    oldWidget.controller.lineAtOffsetResolver = null;
    widget.controller.scrollController.addListener(_onScroll);
    _metrics = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _restoreInitialOffset();
    });
  }

  @override
  void dispose() {
    widget.controller.scrollController.removeListener(_onScroll);
    widget.controller.lineOffsetResolver = null;
    widget.controller.lineAtOffsetResolver = null;
    super.dispose();
  }

  static const _rowPadding = EdgeInsets.symmetric(horizontal: 20, vertical: 2);

  TextLineMetrics? _metrics;

  /// Keeps the controller's jump-to-match offsets measured against what is
  /// actually laid out; re-measured only when an input changes.
  void _attachMetrics(BuildContext context, double width, double fontSize, bool wrap) {
    final lines = widget.controller.lines;
    // No bold-text merge: jumps only happen with a search query, when rows
    // render via `Text.rich` with this explicit-weight style, which the
    // system bold-text setting doesn't override.
    final style = DefaultTextStyle.of(context).style.merge(_TextLine.styleFor(context, fontSize));
    final textScaler = MediaQuery.textScalerOf(context);
    final contentWidth = width - _rowPadding.horizontal;
    final current = _metrics;
    if (current == null ||
        !current.matches(lines: lines, style: style, textScaler: textScaler, contentWidth: contentWidth, wrap: wrap)) {
      _metrics = TextLineMetrics(
        lines: lines,
        style: style,
        textScaler: textScaler,
        contentWidth: contentWidth,
        wrap: wrap,
        verticalPadding: _rowPadding.vertical,
      );
    }
    widget.controller
      ..lineOffsetResolver = _metrics!.offsetOf
      ..lineAtOffsetResolver = _metrics!.lineAt;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        // A go-to asked for before the lines were laid out.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) widget.controller.applyPending();
        });
        final lines = widget.controller.lines;
        final query = widget.controller.searchQuery;
        final current = widget.controller.currentTextMatch;
        final fontSize = widget.fontSize * widget.controller.zoom;
        final wrap = widget.controller.wrap;
        return Container(
          color: Theme.of(context).colorScheme.surface,
          child: LayoutBuilder(
            builder: (context, constraints) {
              _attachMetrics(context, constraints.maxWidth, fontSize, wrap);
              return DocumentSelectionArea(
                controller: widget.controller,
                child: ListView.builder(
                  controller: widget.controller.scrollController,
                  itemCount: lines.length,
                  itemBuilder: (context, index) => Padding(
                    padding: _rowPadding,
                    child: _TextLine(
                      text: lines[index],
                      fontSize: fontSize,
                      wrap: wrap,
                      highlightQuery: query,
                      detectLinks: widget.detectLinks,
                      currentMatchStart: current?.line == index ? current!.start : null,
                    ),
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }
}

/// One line. When it finds addresses in its text it owns their tap
/// recognizers, made once per text and disposed when the text changes or
/// the line leaves the screen.
class _TextLine extends StatefulWidget {
  final String text;
  final double fontSize;
  final bool wrap;
  final String highlightQuery;
  final bool detectLinks;

  /// Where the search's current match starts, when it's on this line: that
  /// occurrence stands out from the others.
  final int? currentMatchStart;

  const _TextLine({
    required this.text,
    required this.fontSize,
    required this.wrap,
    required this.highlightQuery,
    required this.detectLinks,
    this.currentMatchStart,
  });

  /// Room between lines for comfortable reading.
  static const lineHeight = 1.45;

  /// Shared with [TextLineMetrics] measurement, which must match it.
  static TextStyle styleFor(BuildContext context, double fontSize) =>
      Theme.of(context).textTheme.bodyMedium
          ?.copyWith(fontSize: fontSize, height: lineHeight, color: Theme.of(context).colorScheme.onSurface) ??
      TextStyle(fontSize: fontSize, height: lineHeight, color: Theme.of(context).colorScheme.onSurface);

  @override
  State<_TextLine> createState() => _TextLineState();
}

class _TextLineState extends State<_TextLine> {
  /// The line's addresses, each with its recognizer.
  List<(TextLink, TapGestureRecognizer)> _links = const [];

  @override
  void initState() {
    super.initState();
    _findLinks();
  }

  @override
  void didUpdateWidget(_TextLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text || oldWidget.detectLinks != widget.detectLinks) _findLinks();
  }

  void _findLinks() {
    _disposeLinks();
    if (!widget.detectLinks) return;
    _links = [
      for (final link in findTextLinks(widget.text))
        (link, TapGestureRecognizer()..onTap = () => openExternalLink(context, link.target)),
    ];
  }

  void _disposeLinks() {
    for (final (_, recognizer) in _links) {
      recognizer.dispose();
    }
    _links = const [];
  }

  @override
  void dispose() {
    _disposeLinks();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.text;
    final wrap = widget.wrap;
    final query = widget.highlightQuery;
    final style = _TextLine.styleFor(context, widget.fontSize);
    final overflow = wrap ? TextOverflow.visible : TextOverflow.clip;
    final Widget content;
    if (_links.isEmpty && query.isEmpty) {
      content = Text(text, style: style, softWrap: wrap, overflow: overflow);
    } else if (_links.isEmpty) {
      content = Text.rich(
        TextSpan(
          style: style,
          children: matchSpans(text, query, DocumentViewerTheme.of(context), currentStart: widget.currentMatchStart),
        ),
        softWrap: wrap,
        overflow: overflow,
      );
    } else {
      final linkStyle = linkTextStyle(context);
      content = Text.rich(
        TextSpan(
          style: style,
          children: markedSpans(
            text,
            matches: _matches(text, query, DocumentViewerTheme.of(context)),
            links: [
              for (final (link, recognizer) in _links)
                (start: link.start, end: link.end, style: linkStyle, recognizer: recognizer),
            ],
          ),
        ),
        softWrap: wrap,
        overflow: overflow,
      );
    }
    return wrap ? content : SingleChildScrollView(scrollDirection: Axis.horizontal, child: content);
  }

  /// Every case-insensitive occurrence of [query] in [text], as
  /// [matchSpans] marks them.
  List<SpanMark> _matches(String text, String query, DocumentViewerTheme theme) {
    if (query.isEmpty) return const [];
    final lower = text.toLowerCase();
    final needle = query.toLowerCase();
    return [
      for (var i = lower.indexOf(needle); i != -1; i = lower.indexOf(needle, i + needle.length))
        (
          start: i,
          end: i + needle.length,
          style: theme.matchStyle(current: i == widget.currentMatchStart),
          recognizer: null,
        ),
    ];
  }
}
