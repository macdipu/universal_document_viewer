import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';

import '../common/document_links.dart';
import '../common/document_selection_area.dart';
import '../common/document_viewer_strings.dart';
import '../engines/word/word_model.dart';
import 'word_controller.dart';
import 'word_document_layout.dart';
import 'word_pagination.dart';
import 'word_paragraph_styler.dart';
import 'word_widgets.dart';

/// A `.docx`, lazily built, in one of two layouts
/// ([WordController.viewMode]):
///
/// - **continuous**: the text reflowed to the screen - the first section's
///   header, the body, the last section's footer, then the notes;
/// - **paged**: Word's print layout - pages at their real size (scaled to
///   fit), split by measuring the text exactly as drawn, each with its
///   section's header and footer and live page numbers.
///
/// [WordController.zoom] reflows the text larger or smaller in the
/// continuous layout and scales the pages (panning sideways when wider than
/// the view) in the paged one. The view reports the page in view and how
/// far through the document it is back to the controller.
///
/// Search highlights and jumping come from
/// [WordController.searchController]. Tapping a note mark shows the
/// note; links open (web links outside the app, `http`/`https`/`mailto`/
/// `tel` only) or jump to their bookmark (matched ignoring case, as Word
/// does). A link that can't be followed shows a short message in the
/// nearest [ScaffoldMessenger].
class WordView extends StatefulWidget {
  /// A view of [controller]'s document.
  const WordView({super.key, required this.controller, this.padding = const EdgeInsets.all(16)});

  /// The document, view mode, zoom, search and position.
  final WordController controller;

  /// Space around the text in the continuous layout; the paged layout uses
  /// its own.
  final EdgeInsetsGeometry padding;

  @override
  State<WordView> createState() => _WordViewState();
}

class _WordViewState extends State<WordView> {
  final _anchors = <int, BuildContext>{};

  /// Measured heights of the list items built so far, for estimating where
  /// an unbuilt item is. Cleared when the layout changes.
  final _itemHeights = <int, double>{};
  int? _lastMatchKey;
  bool _restored = false;

  /// The paragraph at the top when scrolling last settled; see
  /// [_reportTopParagraph].
  int? _readingParagraph;
  late WordViewMode _mode;
  late double _zoom;

  WordPagination? _pagination;
  Object? _paginationKey;

  WordController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _mode = controller.viewMode;
    _zoom = controller.zoom;
    controller.addListener(_onControllerChanged);
    controller.searchController.addListener(_onSearchChanged);
    _scheduleRestore();
  }

  @override
  void didUpdateWidget(WordView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      oldWidget.controller.searchController.removeListener(_onSearchChanged);
      controller.addListener(_onControllerChanged);
      controller.searchController.addListener(_onSearchChanged);
      // Another document: nothing laid out for the old one applies.
      _mode = controller.viewMode;
      _zoom = controller.zoom;
      _itemHeights.clear();
      _anchors.clear();
      _pagination = null;
      _paginationKey = null;
      _readingParagraph = null;
      _lastMatchKey = null;
      _restored = false;
      _scheduleRestore();
    }
  }

  @override
  void dispose() {
    controller.removeListener(_onControllerChanged);
    controller.searchController.removeListener(_onSearchChanged);
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    if (controller.takePendingPage() case final page?) {
      _jumpToItem(page - 1);
      return;
    }
    if (controller.takePendingParagraph() case final paragraph?) {
      _jumpToParagraph(paragraph, align: 0);
      return;
    }
    if (controller.viewMode != _mode || controller.zoom != _zoom) {
      // Keep the paragraph being read in view across the switch.
      final reading = _topParagraph();
      _mode = controller.viewMode;
      _zoom = controller.zoom;
      _itemHeights.clear();
      _anchors.clear();
      setState(() {});
      if (reading != null) WidgetsBinding.instance.addPostFrameCallback((_) => _jumpToParagraph(reading, align: 0));
      return;
    }
    setState(() {});
    _scheduleRestore();
  }

  /// The number of the first paragraph at or below the top of the view.
  ///
  /// Header and footer paragraphs don't count: on pages they're drawn on
  /// every page (registering under their layout numbers, which come before
  /// and after the body), so one could otherwise be "at the top" and send
  /// a layout switch, or the saved paragraph, to the document's start or end.
  int? _topParagraph() {
    final viewport = context.findRenderObject() as RenderBox?;
    final layout = controller.layout;
    if (viewport == null || layout == null) return null;
    final top = viewport.localToGlobal(Offset.zero).dy;
    int? best;
    double bestY = double.infinity;
    _anchors.forEach((number, anchorContext) {
      if (!anchorContext.mounted || number >= layout.itemOfParagraph.length) return;
      final kind = layout.items[layout.itemOfParagraph[number]].kind;
      if (kind == WordItemKind.header || kind == WordItemKind.footer) return;
      final box = anchorContext.findRenderObject() as RenderBox?;
      if (box == null || !box.attached) return;
      final y = box.localToGlobal(Offset.zero).dy;
      final bottom = y + box.size.height * _scaleOf(box);
      if (bottom > top && y < bestY) {
        bestY = y;
        best = number;
      }
    });
    return best;
  }

  /// Once a scroll settles, finds the paragraph at the top - after the
  /// next layout, which puts the paragraphs where the scroll left them - and
  /// reports the position again with it. Finding it walks the built
  /// paragraphs, so reports during a scroll carry the last one found.
  void _reportTopParagraph() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !controller.scrollController.hasClients) return;
      final paragraph = _topParagraph();
      if (paragraph == null || paragraph == _readingParagraph) return;
      _readingParagraph = paragraph;
      controller.onScrollOffsetChanged(controller.scrollController.offset, topParagraph: paragraph);
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  /// How much a box is scaled on screen (pages are drawn scaled down).
  static double _scaleOf(RenderBox box) {
    final transform = box.getTransformTo(null);
    return transform.getMaxScaleOnAxis();
  }

  /// Scrolls to the saved offset once the document is on screen. The list
  /// only knows its full length as it builds, so keep trying for a few
  /// frames until the offset is reachable.
  void _scheduleRestore([int attempt = 0]) {
    if (_restored || controller.layout == null) return;
    final target = controller.initialScrollOffset;
    if (target <= 0) {
      _restored = true;
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !controller.scrollController.hasClients) return;
      final position = controller.scrollController.position;
      position.jumpTo(math.min(target, position.maxScrollExtent));
      if (position.pixels >= target - 1 || attempt >= 12) {
        _restored = true;
      } else {
        _scheduleRestore(attempt + 1);
      }
    });
  }

  void _onSearchChanged() {
    final match = controller.searchController.currentMatch;
    if (match == null) {
      _lastMatchKey = null;
      return;
    }
    final key = Object.hash(controller.searchController.query, controller.searchController.currentMatchIndex);
    if (key == _lastMatchKey) return;
    _lastMatchKey = key;
    _jumpToParagraph(match.paragraph);
  }

  /// The list item showing paragraph [number] in the current layout.
  int? _itemOf(int number) {
    final layout = controller.layout;
    if (layout == null) return null;
    if (_mode == WordViewMode.paged) {
      // Headers and footers aren't placed on a page of their own: use the
      // first body paragraph after this one.
      final pages = _pagination?.pageOfParagraph;
      if (pages == null) return null;
      for (var n = number; n < layout.paragraphs.length; n++) {
        if (pages[n] case final page?) return page;
      }
      return null;
    }
    return number < layout.itemOfParagraph.length ? layout.itemOfParagraph[number] : null;
  }

  /// Brings paragraph [number] into view: directly when it's built,
  /// otherwise by jumping to an estimate first.
  void _jumpToParagraph(int number, {double align = 0.25, int attempt = 0}) {
    if (!mounted) return;
    final anchor = _anchors[number];
    if (anchor != null && anchor.mounted) {
      Scrollable.ensureVisible(anchor, alignment: align, duration: const Duration(milliseconds: 200));
      return;
    }
    final item = _itemOf(number);
    if (item == null || attempt >= _maxJumpAttempts || !controller.scrollController.hasClients) return;
    // Each jump builds and measures the items around the estimate, so the
    // next estimate is closer; the list's extent also grows as it learns
    // its items' heights.
    final estimate = _offsetOfItem(item, _listTop);
    final position = controller.scrollController.position;
    position.jumpTo(estimate.clamp(0.0, position.maxScrollExtent));
    WidgetsBinding.instance.addPostFrameCallback((_) => _jumpToParagraph(number, align: align, attempt: attempt + 1));
    WidgetsBinding.instance.scheduleFrame();
  }

  /// How many frames a jump to an unbuilt paragraph keeps refining its
  /// estimate before giving up.
  static const _maxJumpAttempts = 12;

  /// Brings a bookmark into view: paragraph [number], at plain-text
  /// [offset] in it. On pages, a bookmark in a later piece of a paragraph
  /// split across pages shows that piece's page, not the first one.
  void _jumpToBookmark(int number, int offset) {
    if (_mode == WordViewMode.paged && offset > 0) {
      final pagination = _pagination;
      final first = pagination?.pageOfParagraph[number];
      final page = pagination?.pageOfText(number, offset);
      if (page != null && first != null && page != first) {
        _jumpToItem(page);
        return;
      }
    }
    _jumpToParagraph(number);
  }

  /// The scroll offset where list item [item] starts, estimated for items
  /// not built yet.
  double _offsetOfItem(int item, double top) {
    final known = _itemHeights.values;
    final average = known.isEmpty ? 48.0 : known.reduce((a, b) => a + b) / known.length;
    var offset = top;
    for (var i = 0; i < item; i++) {
      offset += _itemHeights[i] ?? average;
    }
    return offset;
  }

  /// Scrolls list item [item] (a page, in the paged layout) to the top,
  /// correcting the estimate once the items before it are built.
  void _jumpToItem(int item, {int attempt = 0}) {
    if (!mounted || !controller.scrollController.hasClients) return;
    final position = controller.scrollController.position;
    final target = _offsetOfItem(item, _listTop).clamp(0.0, position.maxScrollExtent);
    if ((position.pixels - target).abs() < 1 || attempt >= _maxJumpAttempts) return;
    position.jumpTo(target);
    WidgetsBinding.instance.addPostFrameCallback((_) => _jumpToItem(item, attempt: attempt + 1));
    WidgetsBinding.instance.scheduleFrame();
  }

  /// The list's top padding in the current layout.
  double get _listTop => _mode == WordViewMode.paged ? 12 : widget.padding.resolve(TextDirection.ltr).top;

  /// Tells the controller which page is in view and how far through the
  /// document the reader is.
  void _reportLayout(ScrollMetrics metrics) {
    final pages = _mode == WordViewMode.paged ? _pagination?.pages : null;
    final pageCount = pages?.length;
    int? page;
    if (pageCount != null) {
      // The page covering a third of the way down the view.
      final probe = metrics.pixels + metrics.viewportDimension / 3;
      var item = 0;
      while (item < pageCount - 1 && _offsetOfItem(item + 1, _listTop) <= probe) {
        item++;
      }
      page = item + 1;
    }
    final max = metrics.maxScrollExtent;
    controller.reportLayout(
      pages: pages,
      currentPage: page,
      progress: max <= 0 ? 1 : (metrics.pixels / max).clamp(0.0, 1.0),
    );
  }

  /// A tapped link: an address opens outside the app (its anchor, if any,
  /// as the address's `#fragment`: a bookmark in that other document, not
  /// this one); an anchor alone jumps to the bookmark in this document, and
  /// Word's built-in `_top` / `_bottom` to its start / end. Tapped in a
  /// note's sheet ([sheetContext]), a link closes the sheet first, so the
  /// document (and any message about the link) is in front. A link that
  /// leads nowhere says so.
  void _onLink(WordLink link, {BuildContext? sheetContext}) {
    if (sheetContext != null) {
      if (sheetContext.mounted) Navigator.of(sheetContext).pop();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onLink(link);
      });
      WidgetsBinding.instance.scheduleFrame();
      return;
    }
    final url = link.url?.trim();
    final anchor = link.anchor?.trim();
    if (url != null && url.isNotEmpty) {
      final target = anchor != null && anchor.isNotEmpty && !url.contains('#') ? '$url#$anchor' : url;
      openExternalLink(context, target);
      return;
    }
    final bookmark = anchor == null || anchor.isEmpty ? null : controller.layout?.bookmark(anchor);
    if (bookmark != null) {
      _jumpToBookmark(bookmark.paragraph, bookmark.offset);
      return;
    }
    // Word's built-in anchors, never written as bookmarks.
    switch (anchor?.toLowerCase()) {
      case '_top':
        if (controller.scrollController.hasClients) controller.scrollController.position.jumpTo(0);
      case '_bottom':
        _jumpToEnd();
      default:
        showLinkFailure(context);
    }
  }

  /// Scrolls to the end of the document, again as the list learns its
  /// items' heights and its extent grows.
  void _jumpToEnd({int attempt = 0}) {
    if (!mounted || !controller.scrollController.hasClients) return;
    final position = controller.scrollController.position;
    if ((position.pixels - position.maxScrollExtent).abs() < 1 || attempt >= _maxJumpAttempts) return;
    position.jumpTo(position.maxScrollExtent);
    WidgetsBinding.instance.addPostFrameCallback((_) => _jumpToEnd(attempt: attempt + 1));
    WidgetsBinding.instance.scheduleFrame();
  }

  void _onNote(WordNoteReference reference) {
    final document = controller.document;
    if (document == null) return;
    final blocks = (reference.kind == NoteKind.footnote ? document.footnotes : document.endnotes)[reference.id];
    if (blocks == null) return;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => WordScope(
        layout: controller.layout!,
        search: controller.searchController,
        onLink: (link) => _onLink(link, sheetContext: sheetContext),
        onNote: (_) {},
        // Paragraphs in the sheet aren't jump targets.
        anchors: <int, BuildContext>{},
        child: SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.6),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
              children: [for (final block in blocks) WordBlockView(block)],
            ),
          ),
        ),
      ),
    );
  }

  /// Pages for the current document and text scale, worked out once.
  WordPagination _paginate(WordDocumentLayout layout) {
    final textScaler = MediaQuery.textScalerOf(context);
    final key = (layout, textScaler);
    if (_pagination != null && _paginationKey == key) return _pagination!;
    final styler = WordParagraphStyler(
      scheme: WordPageView.paper.colorScheme,
      linkColor: layout.document.linkColor,
      pageNumber: 1,
      pageCount: 1,
    );
    _pagination = WordPaginator(layout, WordMeasurer(styler, textScaler: textScaler)).paginate();
    _paginationKey = key;
    return _pagination!;
  }

  @override
  Widget build(BuildContext context) {
    final layout = controller.layout;
    if (layout == null) return const Center(child: CircularProgressIndicator());
    return WordScope(
      layout: layout,
      search: controller.searchController,
      onLink: _onLink,
      onNote: _onNote,
      anchors: _anchors,
      child: DocumentSelectionArea(
        controller: controller,
        child: _mode == WordViewMode.paged ? _buildPages(layout) : _buildContinuous(layout),
      ),
    );
  }

  /// [list] with its scrolling reported to the controller.
  Widget _tracked(Widget list) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !controller.scrollController.hasClients) return;
      _reportLayout(controller.scrollController.position);
      // A go-to asked for before the document was laid out (or paginated).
      controller.applyPending();
    });
    return NotificationListener<ScrollNotification>(
      // Only the document's own vertical scroll: wide tables scroll
      // sideways inside it.
      onNotification: (notification) {
        if (notification.depth == 0 && notification.metrics.axis == Axis.vertical) {
          _reportLayout(notification.metrics);
          if (_restored) {
            controller.onScrollOffsetChanged(notification.metrics.pixels, topParagraph: _readingParagraph);
            if (notification is ScrollEndNotification) _reportTopParagraph();
          }
        }
        return false;
      },
      child: list,
    );
  }

  Widget _measured(int index, Widget child) =>
      _SizeReporter(onSize: (size) => _itemHeights[index] = size.height, child: child);

  Widget _buildContinuous(WordDocumentLayout layout) {
    final firstNote = layout.firstNoteItem;
    final items = layout.items;
    final media = MediaQuery.of(context);
    final textScaler = _zoom == 1 ? media.textScaler : TextScaler.linear(media.textScaler.scale(_zoom));
    return MediaQuery(
      data: media.copyWith(textScaler: textScaler),
      child: _tracked(
        ListView.builder(
          key: const PageStorageKey('continuous'),
          controller: controller.scrollController,
          padding: widget.padding,
          itemCount: items.length,
          itemBuilder: (context, index) {
            final item = items[index];
            Widget child = WordBlockView(item.block);
            if (item.kind == WordItemKind.header || item.kind == WordItemKind.footer) {
              child = DefaultTextStyle.merge(style: const TextStyle(fontSize: 12), child: child);
            }
            final previous = index == 0 ? null : items[index - 1].kind;
            final children = [
              if (index == firstNote) ...[
                const Divider(height: 32),
                Text(DocumentViewerStrings.of(context).notes, style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 8),
              ] else if (item.kind == WordItemKind.footer && previous != WordItemKind.footer)
                const Divider(height: 32),
              child,
              if (item.kind == WordItemKind.header &&
                  (index + 1 >= items.length || items[index + 1].kind != WordItemKind.header))
                const Divider(height: 32),
            ];
            return _measured(
              index,
              children.length == 1 ? child : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
            );
          },
        ),
      ),
    );
  }

  Widget _buildPages(WordDocumentLayout layout) {
    final pagination = _paginate(layout);
    final pages = pagination.pages;
    return LayoutBuilder(
      builder: (context, constraints) {
        // At 1x a page fits the view's width (never enlarged); zoomed, it is
        // that width times the zoom, and the whole list pans sideways.
        const gutter = 16.0;
        final pageWidth = (constraints.maxWidth - gutter) * _zoom;
        final list = _tracked(
          ListView.builder(
            key: const PageStorageKey('paged'),
            controller: controller.scrollController,
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: gutter / 2),
            itemCount: pages.length,
            itemBuilder: (context, index) => _measured(
              index,
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Center(
                  child: SizedBox(
                    width: _zoom > 1 ? pageWidth : null,
                    child: FittedBox(
                      fit: _zoom > 1 ? BoxFit.fitWidth : BoxFit.scaleDown,
                      child: Theme(
                        data: WordPageView.paper,
                        child: WordPageInfo(number: index + 1, count: pages.length, child: WordPageView(pages[index])),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        if (_zoom <= 1) {
          if (_zoom == 1) return list;
          return Center(
            child: SizedBox(width: constraints.maxWidth * _zoom, child: list),
          );
        }
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(width: pageWidth + gutter, height: constraints.maxHeight, child: list),
        );
      },
    );
  }
}

/// Page [page] (1-based) of [controller]'s print layout, scaled down to fit
/// - for a strip of page previews. Empty until the document is shown in
/// [WordViewMode.paged]. Search matches are highlighted as on the page.
class WordPageThumbnail extends StatelessWidget {
  /// A preview of page [page] of [controller]'s document.
  const WordPageThumbnail({super.key, required this.controller, required this.page});

  /// The document whose page is shown.
  final WordController controller;

  /// The page shown, 1-based; nothing is shown when it's out of range.
  final int page;

  @override
  Widget build(BuildContext context) {
    final layout = controller.layout;
    final pages = controller.pages;
    if (layout == null || pages == null || page < 1 || page > pages.length) return const SizedBox.shrink();
    final shown = pages[page - 1];
    return IgnorePointer(
      child: ExcludeSemantics(
        child: FittedBox(
          alignment: Alignment.topCenter,
          child: SizedBox(
            width: shown.width,
            height: shown.height,
            child: ClipRect(
              child: OverflowBox(
                alignment: Alignment.topCenter,
                maxHeight: double.infinity,
                child: Theme(
                  data: WordPageView.paper,
                  child: WordScope(
                    layout: layout,
                    search: controller.searchController,
                    onLink: (_) {},
                    onNote: (_) {},
                    // Not jump targets: the document's own pages are.
                    anchors: <int, BuildContext>{},
                    child: WordPageInfo(number: page, count: pages.length, child: WordPageView(shown)),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One page on paper: the body at the page's margins, the header and footer
/// in the margins above and below. Shown under [paper], a [WordScope] and a
/// [WordPageInfo]; also drawn offscreen for a document's thumbnail.
class WordPageView extends StatelessWidget {
  /// A view of [page].
  const WordPageView(this.page, {super.key});

  /// The page drawn.
  final WordPage page;

  /// The paper pages are drawn on: dark text on white, whatever the app
  /// theme, as in print.
  static final paper = ThemeData(
    colorScheme: const ColorScheme.light(surface: Colors.white, onSurface: Colors.black),
  );

  @override
  Widget build(BuildContext context) {
    final section = page.section;
    final header = page.header;
    final footer = page.footer;
    final left = section.marginLeft * wordScale;
    final right = section.marginRight * wordScale;
    // Headers and footers sit half an inch from the page edge by default.
    const edge = 36 * wordScale;
    return Material(
      color: Colors.white,
      elevation: 1,
      child: SizedBox(
        width: page.width,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: page.height),
          child: Stack(
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(
                  left,
                  section.marginTop * wordScale,
                  right,
                  section.marginBottom * wordScale,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final entry in page.entries)
                      switch (entry.block) {
                        final WordParagraph paragraph when entry.number != null => WordParagraphView(
                          paragraph,
                          number: entry.number,
                          textOffset: entry.textOffset,
                        ),
                        final block => WordBlockView(block),
                      },
                  ],
                ),
              ),
              if (header != null)
                Positioned(
                  top: edge,
                  left: left,
                  right: right,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [for (final b in header) WordBlockView(b)],
                  ),
                ),
              if (footer != null)
                Positioned(
                  bottom: edge,
                  left: left,
                  right: right,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [for (final b in footer) WordBlockView(b)],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Reports its child's laid-out size (for estimating scroll positions).
class _SizeReporter extends SingleChildRenderObjectWidget {
  const _SizeReporter({required this.onSize, super.child});

  final ValueChanged<Size> onSize;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderSizeReporter(onSize);

  @override
  void updateRenderObject(BuildContext context, _RenderSizeReporter renderObject) => renderObject.onSize = onSize;
}

class _RenderSizeReporter extends RenderProxyBox {
  _RenderSizeReporter(this.onSize);

  ValueChanged<Size> onSize;

  @override
  void performLayout() {
    super.performLayout();
    onSize(size);
  }
}
