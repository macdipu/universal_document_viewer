import 'package:archive/archive.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:universal_document_viewer/testing.dart';
import 'package:universal_document_viewer/universal_document_viewer.dart';

/// A body shape of one paragraph made of [runs] (text, `a:hlinkClick`
/// attributes or null); [shapeClick] puts an `a:hlinkClick` on the shape.
String linkShape(List<(String, String?)> runs, {String? shapeClick}) =>
    '<p:sp><p:nvSpPr><p:cNvPr id="3" name="Body">${shapeClick == null ? '' : '<a:hlinkClick $shapeClick/>'}</p:cNvPr>'
    '<p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:txBody><a:p>'
    '${[for (final (text, click) in runs) '<a:r>${click == null ? '' : '<a:rPr><a:hlinkClick $click/></a:rPr>'}<a:t>$text</a:t></a:r>'].join()}'
    '</a:p></p:txBody></p:sp>';

String rel(String id, String target, {bool external = false}) =>
    '<Relationship Id="$id" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/'
    '${external ? 'hyperlink' : 'slide'}" Target="$target"${external ? ' TargetMode="External"' : ''}/>';

void main() {
  // buildPptx stores slide i as slide{count - i}.xml: of three slides,
  // slide1.xml is the last (index 2).
  final deck = buildPptx(
    [
      titleShape('Start') +
          linkShape([('Visit ', null), ('our site', 'r:id="rId7"'), (' today', null)]) +
          linkShape([('Go to end', 'r:id="rId8" action="ppaction://hlinksldjump"')]) +
          linkShape([('Next', 'r:id="" action="ppaction://hlinkshowjump?jump=nextslide"')]) +
          linkShape([('Run macro', 'r:id="" action="ppaction://macro?name=Evil"')]) +
          linkShape([('Run program', 'r:id="rId9" action="ppaction://program"')]) +
          linkShape([('Whole shape', null)], shapeClick: 'r:id="rId7"'),
      titleShape('Middle') +
          linkShape([('Back to first', 'r:id="" action="ppaction://hlinkshowjump?jump=firstslide"')]),
      titleShape('End') + linkShape([('Previous', 'r:id="" action="ppaction://hlinkshowjump?jump=previousslide"')]),
    ],
    slideRels: {
      0:
          rel('rId7', 'https://example.com/page', external: true) +
          rel('rId8', 'slide1.xml') +
          rel('rId9', 'calc.exe', external: true),
    },
  );

  group('parsing', () {
    final slides = PptxParser.parse(deck).slides;
    List<PptxParagraph> paragraphs(int slide) => slides[slide].blocks.whereType<PptxParagraph>().toList();

    test('a run link to an address splits the paragraph into runs', () {
      final paragraph = paragraphs(0).first;
      expect(paragraph.text, 'Visit our site today');
      expect(paragraph.runs.map((r) => r.text), ['Visit ', 'our site', ' today']);
      expect(paragraph.runs.map((r) => r.link), [null, const PptxUrlLink('https://example.com/page'), null]);
      expect(paragraph.link, isNull);
    });

    test('a slide jump names the slide by its place in the deck, not its file', () {
      expect(paragraphs(0)[1].runs.single.link, const PptxSlideLink(2));
    });

    test('show jumps become steps through the deck', () {
      expect(paragraphs(0)[2].runs.single.link, const PptxJumpLink(PptxSlideJump.next));
      expect(paragraphs(1).single.runs.single.link, const PptxJumpLink(PptxSlideJump.first));
      expect(paragraphs(2).single.runs.single.link, const PptxJumpLink(PptxSlideJump.previous));
    });

    test('macro and program actions are dropped', () {
      expect(paragraphs(0)[3].runs, isEmpty);
      expect(paragraphs(0)[4].runs, isEmpty);
    });

    test('a link on the whole shape is the paragraph link', () {
      final paragraph = paragraphs(0)[5];
      expect(paragraph.runs, isEmpty);
      expect(paragraph.link, const PptxUrlLink('https://example.com/page'));
    });

    test('paragraphs without links keep no runs, and old constructors still work', () {
      final plain = PptxParser.parse(
        buildPptx([
          bodyShape([('  plain  ', 0)]),
        ]),
      ).slides.single;
      final paragraph = plain.blocks.single as PptxParagraph;
      expect(paragraph.text, 'plain');
      expect(paragraph.runs, isEmpty);
      expect(paragraph.link, isNull);
      expect(const PptxParagraph('x', level: 1).runs, isEmpty);
    });

    test('a link on a picture is kept with it', () {
      final slide = PptxParser.parse(
        buildPptx(
          [
            '<p:pic><p:nvPicPr><p:cNvPr id="4" name="Logo"><a:hlinkClick r:id="rId2" action="ppaction://hlinksldjump"/>'
                '</p:cNvPr><p:cNvPicPr/><p:nvPr/></p:nvPicPr><p:blipFill><a:blip r:embed="rId1"/></p:blipFill></p:pic>',
            titleShape('Target'),
          ],
          media: {
            'logo.png': [1, 2, 3],
          },
          slideRels: {0: rel('rId1', '../media/logo.png') + rel('rId2', 'slide1.xml')},
        ),
      ).slides.first;
      expect((slide.blocks.single as PptxImage).link, const PptxSlideLink(1));
    });

    test('a slide jump past a missing slide part names its place among the slides shown', () {
      // Drop the middle slide's part (slide2.xml): the deck shows two slides,
      // so the jump to the last one (slide1.xml) is to index 1.
      final archive = ZipDecoder().decodeBytes(deck);
      final pruned = Archive();
      for (final file in archive.files) {
        if (file.name != 'ppt/slides/slide2.xml') pruned.addFile(ArchiveFile.bytes(file.name, file.content));
      }
      final slides = PptxParser.parse(Uint8List.fromList(ZipEncoder().encodeBytes(pruned))).slides;
      expect(slides, hasLength(2));
      final jump = slides.first.blocks.whereType<PptxParagraph>().toList()[1];
      expect(jump.runs.single.link, const PptxSlideLink(1));
    });

    test('runs are trimmed like the paragraph text', () {
      final slide = PptxParser.parse(
        buildPptx(
          [
            linkShape([('  lead ', null), ('link', 'r:id="rId1"'), (' tail  ', null)]),
          ],
          slideRels: {0: rel('rId1', 'https://a.example', external: true)},
        ),
      ).slides.single;
      final paragraph = slide.blocks.single as PptxParagraph;
      expect(paragraph.text, 'lead link tail');
      expect(paragraph.runs.map((r) => r.text).join(), paragraph.text);
    });
  });

  group('tapping', () {
    final launched = <String>[];
    const channel = MethodChannel('plugins.flutter.io/url_launcher');

    setUp(() {
      launched.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'launch') launched.add((call.arguments as Map)['url'] as String);
        return true;
      });
    });
    tearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null),
    );

    Future<SlidesController> show(WidgetTester tester) async {
      final controller = SlidesController(parse: (b) async => PptxParser.parse(b));
      addTearDown(controller.dispose);
      await controller.loadBytes(deck);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: SlidesView(controller: controller)),
        ),
      );
      await tester.pump();
      return controller;
    }

    testWidgets('a run link opens its address', (tester) async {
      await show(tester);
      await tester.tapOnText(find.textRange.ofSubstring('our site'));
      await tester.pumpAndSettle();
      expect(launched, ['https://example.com/page']);
    });

    testWidgets('text around the link is not a link', (tester) async {
      await show(tester);
      await tester.tapOnText(find.textRange.ofSubstring('Visit'));
      await tester.pumpAndSettle();
      expect(launched, isEmpty);
    });

    testWidgets('the link is drawn as a link', (tester) async {
      await show(tester);
      final rich = tester.widget<RichText>(
        find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == 'Visit our site today'),
      );
      TextSpan? linkSpan;
      rich.text.visitChildren((span) {
        if (span is TextSpan && span.text == 'our site') linkSpan = span;
        return true;
      });
      expect(linkSpan!.recognizer, isA<TapGestureRecognizer>());
      expect(linkSpan!.style?.decoration, TextDecoration.underline);
    });

    testWidgets('a slide link shows that slide', (tester) async {
      final controller = await show(tester);
      await tester.tap(find.text('Go to end', findRichText: true));
      await tester.pumpAndSettle();
      expect(controller.currentSlide, 2);

      await tester.tap(find.text('Previous', findRichText: true));
      await tester.pumpAndSettle();
      expect(controller.currentSlide, 1);

      await tester.tap(find.text('Back to first', findRichText: true));
      await tester.pumpAndSettle();
      expect(controller.currentSlide, 0);
    });

    testWidgets('nextslide shows the next slide', (tester) async {
      final controller = await show(tester);
      await tester.tap(find.text('Next', findRichText: true));
      await tester.pumpAndSettle();
      expect(controller.currentSlide, 1);
    });

    testWidgets('macro and program links do nothing', (tester) async {
      final controller = await show(tester);
      await tester.tap(find.text('Run macro', findRichText: true));
      await tester.tap(find.text('Run program', findRichText: true));
      await tester.pumpAndSettle();
      expect(launched, isEmpty);
      expect(controller.currentSlide, 0);
    });

    testWidgets('a shape link makes its whole text tappable', (tester) async {
      await show(tester);
      await tester.tap(find.text('Whole shape', findRichText: true));
      await tester.pumpAndSettle();
      expect(launched, ['https://example.com/page']);
    });

    testWidgets('search highlights still work on a paragraph with a link', (tester) async {
      final controller = await show(tester);
      controller.search('site');
      await tester.pump();
      final rich = tester.widget<RichText>(
        find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == 'Visit our site today'),
      );
      final spans = <TextSpan>[];
      rich.text.visitChildren((span) {
        if (span is TextSpan && span.text != null) spans.add(span);
        return true;
      });
      expect(spans.map((s) => s.text), ['Visit ', 'our ', 'site', ' today']);
      final match = spans[2];
      expect(match.style?.backgroundColor, isNotNull);
      expect(match.recognizer, isNotNull, reason: 'still part of the link');
      expect(spans[3].recognizer, isNull);
    });

    testWidgets('a card on its own opens addresses but has no slide links', (tester) async {
      final slide = PptxParser.parse(deck).slides.first;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: SlideCard(slide: slide, number: 1)),
        ),
      );
      await tester.tap(find.text('Go to end', findRichText: true));
      await tester.tapOnText(find.textRange.ofSubstring('our site'));
      await tester.pumpAndSettle();
      expect(launched, ['https://example.com/page']);
    });
  });
}
