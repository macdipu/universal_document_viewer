import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:universal_document_viewer/testing.dart';
import 'package:universal_document_viewer/universal_document_viewer.dart';

void main() {
  group('Markdown headings', () {
    test('nested by level, with line numbers, skipping fenced code', () {
      final entries = markdownOutline(const [
        '# Title',
        'text',
        '## Part one',
        '```',
        '# not a heading',
        '```',
        '### Deep ###',
        '#hashtag is not a heading',
        '~~~sh',
        '## nor this',
        '~~~',
        '## Part two',
        '#',
      ]);
      expect(entries, const [
        OutlineEntry(title: 'Title', level: 0, target: 1),
        OutlineEntry(title: 'Part one', level: 1, target: 3),
        OutlineEntry(title: 'Deep', level: 2, target: 7),
        OutlineEntry(title: 'Part two', level: 1, target: 12),
      ]);
    });

    test('a closing # run needs a space before it', () {
      expect(markdownOutline(const ['# C#', '## F# ##', '### Title #', '#### ###']).map((e) => e.title), [
        'C#',
        'F#',
        'Title',
      ]);
    });

    test('setext headings, but not thematic breaks, lists, tables or code', () {
      final entries = markdownOutline(const [
        '---', // front matter
        'title: Not a heading',
        '---',
        'Big Title',
        '=========',
        '',
        'Sub title',
        '---',
        '',
        '---', // a thematic break after a blank line
        '',
        '- list item',
        '---',
        '',
        '| a | b |',
        '|---|---|',
        '| 1 | 2 |',
        '---',
        '',
        '    indented code',
        '    ---',
        '',
        '> quote',
        '---',
        '',
        'Two line',
        'title',
        '---',
      ]);
      expect(entries, const [
        OutlineEntry(title: 'Big Title', level: 0, target: 4),
        OutlineEntry(title: 'Sub title', level: 1, target: 7),
        OutlineEntry(title: 'Two line title', level: 1, target: 26),
      ]);
    });

    test('a leading --- block is front matter only when it reads as YAML', () {
      // YAML with lists, comments and indented values: skipped.
      expect(
        markdownOutline(const ['---', 'title: x', 'tags:', '  - a', '- b', '#comment', '', '---', '# Doc'])
            .map((e) => e.title),
        ['Doc'],
      );
      expect(markdownOutline(const ['---', 'title: x', '...', '# Doc']).map((e) => e.title), ['Doc']);
      // A thematic break, then Markdown: its headings are kept.
      expect(markdownOutline(const ['---', '', '## Kept', 'text', '', '---', '# After']).map((e) => e.title), [
        'Kept',
        'After',
      ]);
      expect(markdownOutline(const ['---', 'title: x', '# Heading', '---']).map((e) => e.title), ['Heading']);
      expect(markdownOutline(const ['---', 'Intro', '---', '# After']).map((e) => e.title), ['Intro', 'After']);
    });

    test('a heading, break or fence at the margin ends a list or quote', () {
      expect(markdownOutline(const ['- item', '# H', 'Title', '=====']).map((e) => e.title), ['H', 'Title']);
      expect(markdownOutline(const ['- item', '***', 'Title', '=====']).map((e) => e.title), ['Title']);
      expect(markdownOutline(const ['> quote', '```', 'code', '```', 'Title', '-----']).map((e) => e.title), ['Title']);
      // Indented under the item: part of it, as the preview shows it.
      expect(markdownOutline(const ['- item', '  # Inner', '# Outer']).map((e) => e.title), ['Outer']);
    });

    test('titles are plain text, without inline markup', () {
      expect(
        markdownOutline(const [
          '## **Setup** [docs](x) and `code` ![logo](l.png) <span>tag</span>',
          r'# Escaped \# hash',
        ]).map((e) => e.title),
        ['Setup docs and code logo tag', 'Escaped # hash'],
      );
    });

    test('a fence closes only on a bare fence, not one with an info string', () {
      expect(markdownOutline(const ['```', '```dart', '# inside', '```', '# Outside']).map((e) => e.title), [
        'Outside',
      ]);
      expect(markdownOutline(const ['````', '```', '# inside', '````', '# After']).map((e) => e.title), ['After']);
    });

    test('the controller gives them once loaded, and goToOutlineEntry uses the line number', () async {
      final controller = MarkdownController();
      addTearDown(controller.dispose);
      expect(await controller.outline(), isEmpty);
      await controller.loadBytes(Uint8List.fromList(utf8.encode('# One\n\nbody\n\n## Two\n')));
      final outline = await controller.outline();
      expect(outline.map((e) => e.title), ['One', 'Two']);
      controller.goToOutlineEntry(outline.last); // a line number, like goTo
    });
  });

  group('slides', () {
    test('slides with a title are listed, by slide number', () async {
      final deck = SlidesController(parse: (b) async => PptxParser.parse(b));
      addTearDown(deck.dispose);
      await deck.loadBytes(
        buildPptx([
          titleShape('Welcome'),
          bodyShape([('only body', 0)]),
          titleShape('Budget'),
        ]),
      );
      expect(await deck.outline(), const [
        OutlineEntry(title: 'Welcome', level: 0, target: 1),
        OutlineEntry(title: 'Budget', level: 0, target: 3),
      ]);
    });
  });

  group('word', () {
    String heading(String text, int level) =>
        '<w:p><w:pPr><w:outlineLvl w:val="$level"/></w:pPr><w:r><w:t>$text</w:t></w:r></w:p>';
    String body(String text) => '<w:p><w:r><w:t>$text</w:t></w:r></w:p>';

    testWidgets('headings are listed nested, and going to one scrolls to it', (tester) async {
      final controller = WordController();
      addTearDown(controller.dispose);
      await tester.runAsync(
        () => controller.loadBytes(
          buildDocx(
            [
              heading('Introduction', 0),
              for (var i = 0; i < 80; i++) body('Filler paragraph number $i of the document.'),
              heading('Details', 1),
              body('Detail text.'),
              heading('Conclusion', 0),
              for (var i = 0; i < 80; i++) body('More filler $i.'),
            ].join(),
          ),
        ),
      );
      final outline = (await tester.runAsync(controller.outline))!;
      expect(outline.map((e) => (e.title, e.level)), [('Introduction', 0), ('Details', 1), ('Conclusion', 0)]);
      expect(outline.every((e) => e.target != null), isTrue);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: WordView(controller: controller)),
        ),
      );
      await tester.pump();
      expect(find.textContaining('Conclusion', findRichText: true), findsNothing, reason: 'far below the first screen');

      controller.goToOutlineEntry(outline.last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('Conclusion', findRichText: true), findsOneWidget);
    });

    test('only the main text and its tables give headings; heading styles count without a level', () async {
      const r = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
      const w = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main';
      final controller = WordController();
      addTearDown(controller.dispose);
      await controller.loadBytes(
        buildDocx(
          '${heading('Intro', 0)}'
          '<w:p><w:pPr><w:pStyle w:val="Heading2"/></w:pPr><w:r><w:t>Styled</w:t></w:r></w:p>'
          '<w:p><w:r><w:t>Cited</w:t></w:r><w:r><w:footnoteReference w:id="1"/></w:r></w:p>'
          '<w:tbl><w:tblGrid><w:gridCol w:w="2000"/></w:tblGrid><w:tr><w:tc>${heading('In table', 1)}</w:tc></w:tr></w:tbl>'
          '<w:sectPr><w:headerReference w:type="default" r:id="rH"/></w:sectPr>',
          styles: '<w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/></w:style>',
          footnotes: '<w:footnote w:id="1">${heading('In a note', 0)}</w:footnote>',
          relationships: '<Relationship Id="rH" Type="$r/header" Target="header1.xml"/>',
          media: {
            'header1.xml':
                '<w:hdr xmlns:w="$w"><w:p><w:pPr><w:outlineLvl w:val="0"/></w:pPr><w:r><w:t>In header</w:t></w:r></w:p></w:hdr>'
                    .codeUnits,
          },
        ),
      );
      final outline = await controller.outline();
      expect(outline.map((e) => (e.title, e.level)), [('Intro', 0), ('Styled', 1), ('In table', 1)]);
    });

    test('a document with no headings has an empty outline', () async {
      final controller = WordController();
      addTearDown(controller.dispose);
      await controller.loadBytes(buildDocx(body('just text')));
      expect(await controller.outline(), isEmpty);
    });
  });

  test('formats with no outline give an empty one', () async {
    final text = PlainTextController();
    addTearDown(text.dispose);
    expect(await text.outline(), isEmpty);
    final sheet = SpreadsheetController();
    addTearDown(sheet.dispose);
    expect(await sheet.outline(), isEmpty);
  });
}
