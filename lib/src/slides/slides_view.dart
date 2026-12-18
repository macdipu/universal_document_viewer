import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../common/document_links.dart';
import '../common/document_selection_area.dart';
import '../common/document_viewer_strings.dart';
import '../common/document_viewer_theme.dart';
import '../common/link_spans.dart';
import '../engines/slides/pptx_parser.dart';
import '../common/document_controller.dart';
import 'slides_controller.dart';

/// Shows a [SlidesController]'s presentation one slide at a time: swipe,
/// or drive it from the controller.
///
/// Each slide shows its title, paragraphs (with bullet indent), tables and
/// pictures. It's a reading view rather than the original layout: the text
/// is drawn at [SlidesController.zoom] and reflows to fit. Search matches
/// are highlighted, the current one apart from the rest.
///
/// Links on text and pictures work when tapped: web, mail and phone
/// addresses open outside the app; links to another slide, or to the next,
/// previous, first or last slide, show it.
class SlidesView extends StatelessWidget {
  /// Shows [controller]'s slides.
  const SlidesView({super.key, required this.controller});

  /// The presentation to show.
  final SlidesController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        // A go-to asked for before the slides were shown.
        WidgetsBinding.instance.addPostFrameCallback((_) => controller.applyPending());
        final media = MediaQuery.of(context);
        final zoom = controller.zoom;
        final current = controller.currentSlideMatch;
        return MediaQuery(
          data: zoom == 1 ? media : media.copyWith(textScaler: TextScaler.linear(media.textScaler.scale(zoom))),
          child: PageView.builder(
            controller: controller.pageController,
            itemCount: controller.slides.length,
            onPageChanged: controller.onSlideChanged,
            itemBuilder: (context, index) => SlideCard(
              selectionController: controller,
              slide: controller.slides[index],
              number: index + 1,
              highlight: controller.searchQuery,
              currentOccurrence: current?.slide == index ? current!.occurrence : null,
              onLink: (link) => _follow(context, link, index),
            ),
          ),
        );
      },
    );
  }

  /// Follows [link], tapped on slide [index]: an address opens outside the
  /// app; a slide link or a jump shows that slide.
  void _follow(BuildContext context, PptxLink link, int index) {
    final last = controller.slides.length - 1;
    switch (link) {
      case PptxUrlLink(:final url):
        openExternalLink(context, url);
      case PptxSlideLink(:final slide):
        if (slide >= 0 && slide <= last) {
          controller.goToSlide(slide);
        } else {
          showLinkFailure(context);
        }
      case PptxJumpLink(:final jump):
        final target = switch (jump) {
          PptxSlideJump.next => index + 1,
          PptxSlideJump.previous => index - 1,
          PptxSlideJump.first => 0,
          PptxSlideJump.last => last,
        };
        if (target >= 0 && target <= last) controller.goToSlide(target);
    }
  }
}

/// One slide's content as a card: what [SlidesView] shows for each slide,
/// and usable on its own, for example scaled down as a preview.
class SlideCard extends StatelessWidget {
  /// Shows [slide], which is slide [number] (from 1).
  const SlideCard({
    super.key,
    required this.slide,
    required this.number,
    this.highlight = '',
    this.currentOccurrence,
    this.selectionController,
    this.onLink,
  });

  /// Follows a link tapped on the card. [SlidesView] passes one that opens
  /// addresses and shows other slides. When null, links to addresses open
  /// outside the app and links within the deck aren't tappable.
  final ValueChanged<PptxLink>? onLink;

  /// Told what is selected on this card, and asked to clear or select all.
  /// [SlidesView] passes its controller; null for a card shown on its own.
  final DocumentController? selectionController;

  /// The slide to show.
  final PptxSlide slide;

  /// The slide's number, from 1, for the message on a slide with nothing to
  /// show.
  final int number;

  /// Text to highlight wherever it occurs (ignoring case); none when empty.
  final String highlight;

  /// Which occurrence of [highlight] on this slide (from 0, in reading
  /// order) is the search's current match; null when none is.
  final int? currentOccurrence;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final title = slide.title;
    final marker = _Highlighter(highlight, currentOccurrence, DocumentViewerTheme.of(context));
    return SingleChildScrollView(
      padding: const EdgeInsets.all(12),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: colors.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: colors.outlineVariant),
        ),
        child: DocumentSelectionArea(
          controller: selectionController,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (title != null) ...[
                marker.text(title, text.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 16),
              ],
              for (final block in slide.blocks)
                Padding(padding: const EdgeInsets.only(bottom: 10), child: _block(context, block, marker)),
              if (title == null && slide.blocks.isEmpty)
                Text(
                  DocumentViewerStrings.of(context).emptySlide(number),
                  style: text.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
                ),
            ],
          ),
        ),
      ),
    );
  }

  static int _columnCount(List<List<String>> rows) =>
      rows.fold(0, (most, row) => row.length > most ? row.length : most);

  /// Whether tapping [link] does anything here: an address the viewer may
  /// open, or a link within the deck when there's an [onLink] to follow it.
  bool _canFollow(PptxLink? link) => switch (link) {
    null => false,
    PptxUrlLink(:final url) => normalizeExternalLink(url) != null,
    PptxSlideLink() || PptxJumpLink() => onLink != null,
  };

  void _follow(BuildContext context, PptxLink link) {
    if (onLink case final onLink?) {
      onLink(link);
    } else if (link is PptxUrlLink) {
      openExternalLink(context, link.url);
    }
  }

  /// A paragraph's text with its links tappable: a run's link drawn as a
  /// link, the shape's link (the rest of the text) tappable but drawn as is.
  Widget _paragraph(BuildContext context, PptxParagraph paragraph, TextStyle? style, _Highlighter marker) {
    final links = <_LinkRange>[];
    final shapeLink = _canFollow(paragraph.link) ? paragraph.link : null;
    if (paragraph.runs.isEmpty) {
      if (shapeLink != null) links.add((start: 0, end: paragraph.text.length, link: shapeLink, styled: false));
    } else {
      var at = 0;
      for (final run in paragraph.runs) {
        final end = at + run.text.length;
        if (_canFollow(run.link)) {
          links.add((start: at, end: end, link: run.link!, styled: true));
        } else if (shapeLink != null) {
          links.add((start: at, end: end, link: shapeLink, styled: false));
        }
        at = end;
      }
    }
    if (links.isEmpty) return marker.text(paragraph.text, style);
    return _LinkedText(
      text: paragraph.text,
      style: style,
      matches: marker.marks(paragraph.text),
      links: links,
      onLink: (link) => _follow(context, link),
    );
  }

  Widget _block(BuildContext context, PptxBlock block, _Highlighter marker) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return switch (block) {
      PptxParagraph(:final level) => Padding(
        padding: EdgeInsets.only(left: 18.0 * level),
        child: _paragraph(context, block, text.bodyLarge, marker),
      ),
      PptxTable(:final rows) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Table(
          defaultColumnWidth: const IntrinsicColumnWidth(),
          border: TableBorder.all(color: colors.outlineVariant),
          children: [
            for (final row in rows)
              TableRow(
                children: [
                  for (final cell in row)
                    Padding(padding: const EdgeInsets.all(8), child: marker.text(cell, text.bodyMedium)),
                  // Merged cells leave rows short; Table needs them even.
                  for (var i = row.length; i < _columnCount(rows); i++) const SizedBox.shrink(),
                ],
              ),
          ],
        ),
      ),
      PptxImage(:final bytes, :final link) => Center(
        child: _canFollow(link)
            ? Semantics(
                link: true,
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    onTap: () => _follow(context, link!),
                    child: Image.memory(bytes, fit: BoxFit.contain, errorBuilder: (_, _, _) => const SizedBox.shrink()),
                  ),
                ),
              )
            : Image.memory(bytes, fit: BoxFit.contain, errorBuilder: (_, _, _) => const SizedBox.shrink()),
      ),
    };
  }
}

/// Part of a paragraph, [start] to [end], that follows [link] when tapped;
/// drawn as a link when [styled].
typedef _LinkRange = ({int start, int end, PptxLink link, bool styled});

/// A paragraph with links. It owns their tap recognizers: they're made
/// again only when the links change, so a rebuild doesn't drop a tap in
/// progress, and disposed when it leaves the screen.
class _LinkedText extends StatefulWidget {
  const _LinkedText({
    required this.text,
    required this.style,
    required this.matches,
    required this.links,
    required this.onLink,
  });

  final String text;
  final TextStyle? style;

  /// The search's highlights in [text].
  final List<SpanMark> matches;

  /// In order, not overlapping.
  final List<_LinkRange> links;

  final ValueChanged<PptxLink> onLink;

  @override
  State<_LinkedText> createState() => _LinkedTextState();
}

class _LinkedTextState extends State<_LinkedText> {
  /// One per entry of the widget's links, in order.
  final _recognizers = <TapGestureRecognizer>[];

  void _makeRecognizers() {
    for (final range in widget.links) {
      final link = range.link;
      // Reads the widget at tap time, so a newer onLink is used.
      _recognizers.add(TapGestureRecognizer()..onTap = () => widget.onLink(link));
    }
  }

  void _disposeRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  @override
  void initState() {
    super.initState();
    _makeRecognizers();
  }

  @override
  void didUpdateWidget(_LinkedText old) {
    super.didUpdateWidget(old);
    if (!listEquals(old.links, widget.links)) {
      _disposeRecognizers();
      _makeRecognizers();
    }
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final linkStyle = linkTextStyle(context);
    final links = <SpanMark>[
      for (var i = 0; i < widget.links.length; i++)
        (
          start: widget.links[i].start,
          end: widget.links[i].end,
          style: widget.links[i].styled ? linkStyle : null,
          recognizer: _recognizers[i],
        ),
    ];
    return Text.rich(
      TextSpan(
        style: widget.style,
        children: markedSpans(widget.text, matches: widget.matches, links: links),
      ),
    );
  }
}

/// Marks a search's occurrences in a slide's text, counting them in the
/// order the card draws its text, so the current one can stand out.
class _Highlighter {
  _Highlighter(String query, this._current, DocumentViewerTheme theme)
    : _needle = query.toLowerCase(),
      _match = theme.matchStyle(current: false),
      _currentMatch = theme.matchStyle(current: true);

  final String _needle;
  final int? _current;
  final TextStyle _match;
  final TextStyle _currentMatch;

  /// Occurrences drawn so far on this slide.
  int _seen = 0;

  /// [text]'s occurrences, counted as drawn: call once per text, in the
  /// order the card draws them.
  List<SpanMark> marks(String text) {
    if (_needle.isEmpty) return const [];
    final lower = text.toLowerCase();
    return [
      for (var i = lower.indexOf(_needle); i != -1; i = lower.indexOf(_needle, i + _needle.length))
        (start: i, end: i + _needle.length, style: _seen++ == _current ? _currentMatch : _match, recognizer: null),
    ];
  }

  Widget text(String text, TextStyle? style) {
    if (_needle.isEmpty) return Text(text, style: style);
    return Text.rich(
      TextSpan(
        style: style,
        children: markedSpans(text, matches: marks(text)),
      ),
    );
  }
}
