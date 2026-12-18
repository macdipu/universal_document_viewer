import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import '../ooxml/opc_package.dart';

/// One piece of slide content, in reading order.
sealed class PptxBlock {
  const PptxBlock();
}

/// A text paragraph; [level] is the bullet indent (0 = top level).
class PptxParagraph extends PptxBlock {
  /// A paragraph of [text] at bullet [level]. [runs] splits [text] where
  /// links begin and end; [link] is the link of the whole shape the
  /// paragraph is in.
  const PptxParagraph(this.text, {this.level = 0, this.runs = const [], this.link});

  /// The paragraph's runs joined, with line breaks as `\n`; never blank.
  final String text;

  /// Indent level, 0-8 (DrawingML's `lvl`).
  final int level;

  /// [text] cut where its links (`a:hlinkClick` on a run) begin and end:
  /// the runs' texts joined are [text]. Empty when no run is a link.
  final List<PptxRun> runs;

  /// Where tapping anywhere in the paragraph leads: the link set on its
  /// whole shape (`p:cNvPr`'s `a:hlinkClick`); null when the shape has none.
  /// A run's own link wins over it.
  final PptxLink? link;
}

/// A stretch of a paragraph's text, a link or not; see [PptxParagraph.runs].
class PptxRun {
  /// [text], leading to [link] if it has one.
  const PptxRun(this.text, {this.link});

  /// The run's text.
  final String text;

  /// Where the run leads when tapped; null when it isn't a link.
  final PptxLink? link;
}

/// Where a link on a slide leads (DrawingML's `a:hlinkClick`).
///
/// Only links a reader can follow are kept: an address outside the deck,
/// another slide, or a step through the deck. Links that run macros or
/// programs, open files or OLE objects, or show custom shows are dropped.
sealed class PptxLink {
  const PptxLink();
}

/// A link to an address outside the deck, such as a web page.
class PptxUrlLink extends PptxLink {
  /// A link to [url].
  const PptxUrlLink(this.url);

  /// The address as written in the file (`TargetMode="External"`), not yet
  /// checked: a viewer opens only addresses it allows.
  final String url;

  @override
  bool operator ==(Object other) => other is PptxUrlLink && other.url == url;

  @override
  int get hashCode => url.hashCode;

  @override
  String toString() => 'PptxUrlLink($url)';
}

/// A link to another slide of the deck (`ppaction://hlinksldjump`).
class PptxSlideLink extends PptxLink {
  /// A link to slide [slide] (from 0).
  const PptxSlideLink(this.slide);

  /// The slide, from 0, in presentation order.
  final int slide;

  @override
  bool operator ==(Object other) => other is PptxSlideLink && other.slide == slide;

  @override
  int get hashCode => slide.hashCode;

  @override
  String toString() => 'PptxSlideLink($slide)';
}

/// A step through the deck (`ppaction://hlinkshowjump?jump=...`).
enum PptxSlideJump {
  /// The next slide (`nextslide`).
  next,

  /// The previous slide (`previousslide`).
  previous,

  /// The first slide (`firstslide`).
  first,

  /// The last slide (`lastslide`).
  last,
}

/// A link that steps through the deck from the slide on screen.
class PptxJumpLink extends PptxLink {
  /// A link making [jump].
  const PptxJumpLink(this.jump);

  /// Which slide it goes to.
  final PptxSlideJump jump;

  @override
  bool operator ==(Object other) => other is PptxJumpLink && other.jump == jump;

  @override
  int get hashCode => jump.hashCode;

  @override
  String toString() => 'PptxJumpLink(${jump.name})';
}

/// A table, as rows of cell text.
class PptxTable extends PptxBlock {
  /// A table of [rows].
  const PptxTable(this.rows);

  /// Each row's cells, left to right, as trimmed text.
  final List<List<String>> rows;
}

/// A picture placed on the slide.
class PptxImage extends PptxBlock {
  /// A picture from its encoded [bytes]; tapping it follows [link], if any.
  const PptxImage(this.bytes, {this.link});

  /// The picture file as stored in the package (PNG, JPEG, GIF, BMP or
  /// WebP), undecoded. Placements of the same picture share one buffer.
  final Uint8List bytes;

  /// Where tapping the picture leads (its `p:cNvPr`'s `a:hlinkClick`);
  /// null when it isn't a link.
  final PptxLink? link;
}

/// One slide's content.
class PptxSlide {
  /// A slide with an optional [title] and its [blocks].
  const PptxSlide({this.title, this.blocks = const []});

  /// Text of the slide's first title placeholder (`title` or `ctrTitle`),
  /// its paragraphs joined by spaces; null when it has none.
  final String? title;

  /// The rest of the slide's content, in shape-tree order.
  final List<PptxBlock> blocks;

  /// Everything searchable on the slide.
  String get text => [
    ?title,
    for (final block in blocks)
      if (block is PptxParagraph)
        block.text
      else if (block is PptxTable)
        for (final row in block.rows) row.join(' '),
  ].join('\n');
}

/// A parsed deck.
class PptxPresentation {
  /// A deck of [slides]; the size defaults to 16:9 (12192000 x 6858000
  /// EMUs).
  const PptxPresentation(this.slides, {this.slideWidth = 12192000, this.slideHeight = 6858000});

  /// The slides, in presentation order.
  final List<PptxSlide> slides;

  /// The slide size (`p:sldSz`) in EMUs; PowerPoint's 16:9 default when
  /// the file doesn't say.
  final int slideWidth;

  /// The slide height in EMUs; see [slideWidth].
  final int slideHeight;
}

/// Not a readable PowerPoint (.pptx) package.
class PptxFormatException implements Exception {
  /// A format failure described by [message].
  const PptxFormatException(this.message);

  /// What was wrong, for logs rather than for users.
  final String message;

  @override
  String toString() => 'PptxFormatException: $message';
}

/// Reads a `.pptx` (Office Open XML) into slides of text, tables and
/// pictures. It is a reading view, not a layout engine:
/// positions, themes and animations are not reproduced.
class PptxParser {
  const PptxParser._();

  static const _ns = (
    p: 'http://schemas.openxmlformats.org/presentationml/2006/main',
    a: 'http://schemas.openxmlformats.org/drawingml/2006/main',
    r: 'http://schemas.openxmlformats.org/officeDocument/2006/relationships',
  );

  /// Image types Flutter can decode; others (EMF/WMF vector art) are skipped.
  static const _imageExtensions = {'.png', '.jpg', '.jpeg', '.gif', '.bmp', '.webp'};

  /// Most pictures kept for a deck, counting each placement: a slide can
  /// place the same picture any number of times for a few bytes of XML.
  static const int maxPictures = 1000;

  /// Most picture bytes kept for a deck, each picture part counted once.
  /// Pictures past either cap are left out; the slides' text is not.
  static const int maxPictureBytes = 200 * 1024 * 1024;

  /// Reads every slide of [bytes]. Throws [PptxFormatException] when they
  /// aren't a readable `.pptx`.
  static PptxPresentation parse(Uint8List bytes) => _decode(bytes, null).deck;

  /// Just slide [wanted] (slide 1 when the deck has no such slide) and its
  /// index - for a thumbnail, which so reads only that slide's XML and
  /// pictures, not the whole deck's.
  static ({PptxPresentation deck, int index}) parseSlide(Uint8List bytes, int wanted) => _decode(bytes, wanted);

  static ({PptxPresentation deck, int index}) _decode(Uint8List bytes, int? only) {
    try {
      return _parse(OpcPackage.decode(bytes), only);
    } on OpcFormatException catch (e) {
      throw PptxFormatException(e.message);
    }
  }

  static ({PptxPresentation deck, int index}) _parse(OpcPackage package, int? only) {
    final presentationPath = package.mainPart ?? 'ppt/presentation.xml';
    final presentation = package.readXml(presentationPath);
    if (presentation == null) throw const PptxFormatException('No ppt/presentation.xml');
    final presentationRels = _relationships(package, presentationPath).internal;

    // A slide whose part is missing is left out, so a position here is the
    // slide's place in the deck that is shown.
    final slidePaths = <String>[
      for (final id in presentation.findAllElements('sldId', namespaceUri: _ns.p))
        ?presentationRels[id.getAttribute('id', namespaceUri: _ns.r)],
    ].where(package.contains).toList();
    final index = only != null && only >= 0 && only < slidePaths.length ? only : 0;
    final wanted = only == null ? slidePaths : slidePaths.skip(index).take(1);

    // Slide links name the slide's part; the deck numbers slides by position.
    final slideIndex = <String, int>{for (var i = 0; i < slidePaths.length; i++) slidePaths[i]: i};
    final pictures = _Pictures(package);
    final slides = <PptxSlide>[];
    for (final path in wanted) {
      final xml = package.readXml(path);
      if (xml == null) continue;
      final rels = _relationships(package, path);
      slides.add(_slide(xml, rels.internal, (click) => _link(click, rels, slideIndex), pictures));
    }
    final size = presentation.findAllElements('sldSz', namespaceUri: _ns.p).firstOrNull;
    final width = int.tryParse(size?.getAttribute('cx') ?? '') ?? 0;
    final height = int.tryParse(size?.getAttribute('cy') ?? '') ?? 0;
    if (width <= 0 || height <= 0) return (deck: PptxPresentation(slides), index: index);
    return (deck: PptxPresentation(slides, slideWidth: width, slideHeight: height), index: index);
  }

  /// Relationship id -> target, for [part]: internal parts and external
  /// addresses apart.
  static _Rels _relationships(OpcPackage package, String part) {
    final internal = <String, String>{};
    final external = <String, String>{};
    for (final rel in package.relationshipsOf(part)) {
      (rel.external ? external : internal)[rel.id] = rel.target;
    }
    return (internal: internal, external: external);
  }

  /// What an `a:hlinkClick` [click] leads to, or null when there's nothing a
  /// reader can follow: no target, or an action such as a macro, a program,
  /// a file or an OLE object, which are never run.
  static PptxLink? _link(XmlElement? click, _Rels rels, Map<String, int> slideIndex) {
    if (click == null) return null;
    final action = click.getAttribute('action') ?? '';
    final id = click.getAttribute('id', namespaceUri: _ns.r) ?? '';
    if (action.isEmpty) {
      final url = rels.external[id];
      return url == null || url.trim().isEmpty ? null : PptxUrlLink(url);
    }
    if (action.startsWith('ppaction://hlinksldjump')) {
      final slide = slideIndex[rels.internal[id]];
      return slide == null ? null : PptxSlideLink(slide);
    }
    if (action.startsWith('ppaction://hlinkshowjump')) {
      return switch (RegExp(r'[?&]jump=([A-Za-z]+)').firstMatch(action)?.group(1)?.toLowerCase()) {
        'nextslide' => const PptxJumpLink(PptxSlideJump.next),
        'previousslide' => const PptxJumpLink(PptxSlideJump.previous),
        'firstslide' => const PptxJumpLink(PptxSlideJump.first),
        'lastslide' => const PptxJumpLink(PptxSlideJump.last),
        _ => null, // endshow, lastslideviewed: nothing a reader does.
      };
    }
    return null;
  }

  /// The `a:hlinkClick` set on a whole shape: in its `p:cNvPr`, under the
  /// shape's non-visual properties ([properties]: `nvSpPr` or `nvPicPr`).
  static XmlElement? _shapeClick(XmlElement shape, String properties) => shape
      .findElements(properties, namespaceUri: _ns.p)
      .firstOrNull
      ?.findElements('cNvPr', namespaceUri: _ns.p)
      .firstOrNull
      ?.findElements('hlinkClick', namespaceUri: _ns.a)
      .firstOrNull;

  static PptxSlide _slide(
    XmlDocument doc,
    Map<String, String> rels,
    PptxLink? Function(XmlElement? click) linkOf,
    _Pictures pictures,
  ) {
    String? title;
    final blocks = <PptxBlock>[];
    final tree = doc.findAllElements('spTree', namespaceUri: _ns.p).firstOrNull;
    if (tree == null) return const PptxSlide();

    void visit(XmlElement element) {
      for (final child in element.childElements) {
        if (child.namespaceUri == _ns.p && child.localName == 'sp') {
          final paragraphs = _paragraphs(child, linkOf);
          if (paragraphs.isEmpty) continue;
          if (title == null && _isTitle(child)) {
            title = paragraphs.map((para) => para.text).join(' ');
          } else {
            blocks.addAll(paragraphs);
          }
        } else if (child.namespaceUri == _ns.p && child.localName == 'grpSp') {
          visit(child);
        } else if (child.namespaceUri == _ns.p && child.localName == 'graphicFrame') {
          final table = child.findAllElements('tbl', namespaceUri: _ns.a).firstOrNull;
          if (table != null) {
            final rows = [
              for (final row in table.findElements('tr', namespaceUri: _ns.a))
                [for (final cell in row.findElements('tc', namespaceUri: _ns.a)) _text(cell).trim()],
            ];
            if (rows.any((row) => row.isNotEmpty)) blocks.add(PptxTable(rows));
          }
        } else if (child.namespaceUri == _ns.p && child.localName == 'pic') {
          final embed = child
              .findAllElements('blip', namespaceUri: _ns.a)
              .firstOrNull
              ?.getAttribute('embed', namespaceUri: _ns.r);
          final path = embed == null ? null : rels[embed];
          if (path != null && _imageExtensions.contains(p.posix.extension(path).toLowerCase())) {
            if (pictures.place(path) case final bytes?) {
              blocks.add(PptxImage(bytes, link: linkOf(_shapeClick(child, 'nvPicPr'))));
            }
          }
        }
      }
    }

    visit(tree);
    return PptxSlide(title: title, blocks: blocks);
  }

  static bool _isTitle(XmlElement shape) {
    final type = shape.findAllElements('ph', namespaceUri: _ns.p).firstOrNull?.getAttribute('type');
    return type == 'title' || type == 'ctrTitle';
  }

  static List<PptxParagraph> _paragraphs(XmlElement shape, PptxLink? Function(XmlElement? click) linkOf) {
    final body = shape.findAllElements('txBody', namespaceUri: _ns.p).firstOrNull;
    if (body == null) return const [];
    final link = linkOf(_shapeClick(shape, 'nvSpPr'));
    return [
      for (final para in body.findElements('p', namespaceUri: _ns.a))
        if (_text(para).trim() case final text when text.isNotEmpty)
          PptxParagraph(
            text,
            level: _level(para.findElements('pPr', namespaceUri: _ns.a).firstOrNull),
            runs: _runs(para, linkOf),
            link: link,
          ),
    ];
  }

  /// [paragraph]'s text, read as [_text] reads it and trimmed the same way,
  /// cut where run links (an `a:r`'s or `a:fld`'s `a:rPr/a:hlinkClick`)
  /// begin and end; empty when none of its runs is a link.
  static List<PptxRun> _runs(XmlElement paragraph, PptxLink? Function(XmlElement? click) linkOf) {
    final pieces = <(String, PptxLink?)>[];
    var linked = false;
    for (final node in paragraph.descendantElements) {
      if (node.namespaceUri != _ns.a) continue;
      if (node.localName == 't') {
        final run = node.parentElement;
        final isRun = run != null && run.namespaceUri == _ns.a && (run.localName == 'r' || run.localName == 'fld');
        final click = isRun
            ? run.findElements('rPr', namespaceUri: _ns.a).firstOrNull?.findElements('hlinkClick', namespaceUri: _ns.a)
            : null;
        final link = linkOf(click?.firstOrNull);
        if (link != null) linked = true;
        pieces.add((node.innerText, link));
      } else if (node.localName == 'br') {
        pieces.add(('\n', null));
      }
    }
    if (!linked) return const [];

    // Trim like the paragraph's text: drop leading and trailing whitespace.
    final raw = pieces.map((piece) => piece.$1).join();
    final skip = raw.length - raw.trimLeft().length;
    final end = raw.trimRight().length;
    final runs = <PptxRun>[];
    var at = 0;
    for (final (text, link) in pieces) {
      final from = (skip - at).clamp(0, text.length);
      final to = (end - at).clamp(0, text.length);
      at += text.length;
      if (from >= to) continue;
      final kept = text.substring(from, to);
      if (runs.isNotEmpty && runs.last.link == link) {
        runs.last = PptxRun(runs.last.text + kept, link: link);
      } else {
        runs.add(PptxRun(kept, link: link));
      }
    }
    return runs;
  }

  /// A paragraph's `lvl`, clamped to DrawingML's nine levels (0-8): any
  /// other number would indent the paragraph off the slide.
  static int _level(XmlElement? properties) => (int.tryParse(properties?.getAttribute('lvl') ?? '') ?? 0).clamp(0, 8);

  /// Text runs (`a:t`) in order; line breaks (`a:br`) become newlines.
  static String _text(XmlElement element) {
    final buffer = StringBuffer();
    for (final node in element.descendantElements) {
      if (node.namespaceUri != _ns.a) continue;
      if (node.localName == 't') buffer.write(node.innerText);
      if (node.localName == 'br') buffer.write('\n');
    }
    return buffer.toString();
  }
}

/// A part's relationships: id -> internal part, and id -> external address.
typedef _Rels = ({Map<String, String> internal, Map<String, String> external});

/// A deck's pictures, each part read once: every placement of a picture
/// shares one buffer, so a picture placed hundreds of times costs its size
/// once. Enforces [PptxParser.maxPictures] and [PptxParser.maxPictureBytes].
class _Pictures {
  _Pictures(this._package);

  final OpcPackage _package;
  final Map<String, Uint8List?> _byPath = {};
  int _placed = 0;
  int _bytes = 0;

  /// The picture at [path] for one more placement; null when it is missing,
  /// empty, damaged or past a cap.
  Uint8List? place(String path) {
    if (_placed >= PptxParser.maxPictures) return null;
    final bytes = _byPath.putIfAbsent(path, () => _read(path));
    if (bytes != null) _placed++;
    return bytes;
  }

  Uint8List? _read(String path) {
    final Uint8List? bytes;
    try {
      bytes = _package.readBytes(path);
    } on OpcFormatException {
      return null; // A damaged picture leaves a gap, not an unreadable deck.
    }
    if (bytes == null || bytes.isEmpty || _bytes + bytes.length > PptxParser.maxPictureBytes) return null;
    _bytes += bytes.length;
    return bytes;
  }
}
