import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:universal_document_viewer/src/markdown/markdown_anchors.dart';
import 'package:universal_document_viewer/src/markdown/markdown_highlighter.dart';
import 'package:universal_document_viewer/src/markdown/markdown_preview.dart';
import 'package:universal_document_viewer/src/markdown/markdown_source_view.dart';
import 'package:universal_document_viewer/universal_document_viewer.dart';

void main() {
  group('MarkdownStats', () {
    test('counts words, headings, links and images, ignoring fenced code', () {
      final stats = MarkdownStats.of([
        '# Title',
        '',
        'Hello [link](http://a.b) and ![img](x.png) and <https://c.d>.',
        '```',
        '# not a heading [x](y)',
        '```',
        '## Second',
      ]);
      expect(stats.headings, 2);
      expect(stats.links, 2);
      expect(stats.images, 1);
      expect(stats.lines, 7);
      expect(stats.readingMinutes, 1);
    });

    test('empty and unicode input', () {
      expect(MarkdownStats.of(const []).readingMinutes, 0);
      final s = MarkdownStats.of(['héllo 😀 世界']);
      expect(s.words, 3);
      expect(s.characters, 'héllo 😀 世界'.runes.length);
    });
  });

  group('CodeHighlighter', () {
    const palette = SyntaxPalette(
      keyword: Colors.red,
      string: Colors.green,
      number: Colors.blue,
      comment: Colors.grey,
      type: Colors.orange,
      function: Colors.cyan,
      heading: Colors.purple,
      accent: Colors.pink,
      muted: Colors.black54,
    );

    test('round-trips text and colours tokens', () {
      const code = 'final x = "hi"; // note\nint y = 42;';
      final spans = CodeHighlighter.highlight(code, 'dart', palette);
      expect(spans.map((s) => s.text).join(), code);
      expect(spans.any((s) => s.style?.color == Colors.green), isTrue);
      expect(spans.any((s) => s.style?.color == Colors.grey), isTrue);
      expect(spans.any((s) => s.style?.color == Colors.blue), isTrue);
    });

    test('markdown source lines keep their text', () {
      final lines = ['# Head', '- [x] done **b**', '```dart', 'var a = 1;', '```', '> q', 'plain'];
      final h = MarkdownSourceHighlighter(lines);
      for (var i = 0; i < lines.length; i++) {
        expect(h.spansFor(i, palette).map((s) => s.text).join(), lines[i]);
      }
    });
  });

  group('MarkdownController', () {
    Uint8List bytes(String s) => Uint8List.fromList(utf8.encode(s));

    test('CRLF files split into clean lines', () async {
      final c = MarkdownController();
      addTearDown(c.dispose);
      await c.loadBytes(bytes('# T\r\n\r\npara one\r\n\r\npara two'));
      expect(c.lines, ['# T', '', 'para one', '', 'para two']);
      expect(c.stats.headings, 1);
    });

    test('a reload drops the previous search', () async {
      final c = MarkdownController();
      addTearDown(c.dispose);
      await c.loadBytes(bytes('alpha\nbeta'));
      c.search('beta');
      expect(c.matches, hasLength(1));
      await c.loadBytes(bytes('gamma'));
      expect(c.matches, isEmpty);
      expect(c.currentMatch, -1);
      expect(c.searchQuery, isEmpty);
    });

    test('stepping through matches from Preview shows the source', () async {
      final c = MarkdownController();
      addTearDown(c.dispose);
      await c.loadBytes(bytes('beta\nbeta'));
      c.search('beta');
      c.setViewMode(MarkdownViewMode.preview);
      c.nextMatch();
      expect(c.viewMode.value, MarkdownViewMode.code);
    });

    test('each loaded file sets the image folder unless the app chose one', () async {
      final dir = await Directory.systemTemp.createTemp('kit-md-');
      addTearDown(() => dir.delete(recursive: true));
      Future<String> write(String sub) async {
        final file = File('${dir.path}/$sub/readme.md');
        await file.create(recursive: true);
        await file.writeAsString('# x');
        return file.path;
      }

      final a = await write('a');
      final b = await write('b');
      final c = MarkdownController();
      addTearDown(c.dispose);
      await c.loadFile(a);
      expect(c.baseDirectory, endsWith('a'));
      await c.loadFile(b);
      expect(c.baseDirectory, endsWith('b'));
      final fixed = MarkdownController(baseDirectory: '/assets');
      addTearDown(fixed.dispose);
      await fixed.loadFile(b);
      expect(fixed.baseDirectory, '/assets');
    });

    test('knows Markdown extensions, with or without the dot', () {
      expect(MarkdownController.isMarkdownExtension('md'), isTrue);
      expect(MarkdownController.isMarkdownExtension('.MARKDOWN'), isTrue);
      expect(MarkdownController.isMarkdownExtension('txt'), isFalse);
    });

    test('loads like plain text and counts the source', () async {
      final c = MarkdownController();
      addTearDown(c.dispose);
      await c.loadBytes(bytes('# Hi\n\nsome words here'));
      expect(c.error, isNull);
      expect(c.source, '# Hi\n\nsome words here');
      expect(c.stats.headings, 1);
      expect(c.stats.words, 5);
      await c.loadBytes(bytes('one'));
      expect(c.stats.words, 1);
    });

    test('searching from Preview shows the source', () async {
      final c = MarkdownController();
      addTearDown(c.dispose);
      await c.loadBytes(bytes('alpha\nbeta'));
      expect(c.viewMode.value, MarkdownViewMode.preview);
      c.search('beta');
      expect(c.viewMode.value, MarkdownViewMode.code);
      expect(c.matches, hasLength(1));
    });

    test('a saved position round-trips as a ratio', () async {
      final c = MarkdownController(initialPosition: {PositionKeys.scrollOffset: 50 * MarkdownController.unitsPerLine});
      addTearDown(c.dispose);
      await c.loadBytes(bytes(List.generate(100, (i) => 'l$i').join('\n')));
      expect(c.initialRatio, closeTo(0.5, 1e-9));
      expect(c.position[PositionKeys.scrollOffset], 50 * MarkdownController.unitsPerLine);
    });
  });

  testWidgets('Split fits a very short area without throwing', (tester) async {
    final c = MarkdownController(mode: MarkdownViewMode.split);
    addTearDown(c.dispose);
    await c.loadBytes(Uint8List.fromList(utf8.encode('# a\n\nb')));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(width: 400, height: 120, child: MarkdownView(controller: c)),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('a search from Preview scrolls the source to the first match', (tester) async {
    final c = MarkdownController();
    addTearDown(c.dispose);
    await c.loadBytes(
      Uint8List.fromList(utf8.encode([for (var i = 0; i < 400; i++) i == 350 ? 'needle' : 'line $i'].join('\n'))),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: MarkdownView(controller: c)),
      ),
    );
    await tester.pump();
    c.search('needle');
    await tester.pump();
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.textContaining('needle', findRichText: true), findsOneWidget);
  });

  testWidgets('MarkdownView switches modes, jumps to a line and reports its position', (tester) async {
    ReadingPosition? saved;
    final c = MarkdownController(onPositionChanged: (p) => saved = p);
    addTearDown(c.dispose);
    await c.loadBytes(
      Uint8List.fromList(utf8.encode(List.generate(300, (i) => i == 0 ? '# Title' : 'line ${i + 1}').join('\n\n'))),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: MarkdownView(controller: c)),
      ),
    );
    await tester.pump();
    expect(find.textContaining('Title', findRichText: true), findsOneWidget);

    c.setViewMode(MarkdownViewMode.split);
    await tester.pump();
    await tester.pump();
    expect(find.text('1'), findsOneWidget);

    c.goTo(200);
    await tester.pump();
    await tester.pump();
    expect(saved, isNotNull);
    expect(saved![PositionKeys.line] as int, greaterThan(100));
    expect(tester.takeException(), isNull);
  });

  testWidgets('MarkdownSourceView shows line numbers and highlighted source', (tester) async {
    final scroll = ScrollController();
    final search = PlainTextController();
    addTearDown(scroll.dispose);
    addTearDown(search.dispose);
    final lines = List.generate(200, (i) => i == 0 ? '# Title' : 'line ${i + 1} with **bold**');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MarkdownSourceView(lines: lines, search: search, fontSize: 14, controller: scroll),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('1'), findsOneWidget);
    expect(find.textContaining('Title', findRichText: true), findsOneWidget);
    scroll.jumpTo(1000);
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('a code block has a copy button that puts its source on the clipboard', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final controller = ScrollController();
    addTearDown(controller.dispose);
    const source = '''
Intro

```bash
flutter pub get
flutter test
```

```
plain block
```''';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MarkdownPreview(lines: source.split('\n'), baseDirectory: null, fontSize: 16, controller: controller),
        ),
      ),
    );
    await tester.pump();
    expect(find.byIcon(Icons.content_copy_rounded), findsNWidgets(2));

    await tester.tap(find.byIcon(Icons.content_copy_rounded).first);
    await tester.pump();
    expect(copied, ['flutter pub get\nflutter test']);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);

    await tester.pump(const Duration(seconds: 3));
    expect(find.byIcon(Icons.check_rounded), findsNothing);
  });

  testWidgets('MarkdownPreview renders rich content and survives malformed input', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    const source = '''
# Heading

Paragraph with **bold**, *em*, `code` and [a link](https://example.com).

- [x] done
- [ ] todo
  - nested

> quote

| a | b |
|---|---|
| 1 | 2 |

![missing](nope/missing.png)

```dart
final x = 1;
```

[unclosed](  **bold
''';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MarkdownPreview(lines: source.split('\n'), baseDirectory: null, fontSize: 16, controller: controller),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('Heading', findRichText: true), findsOneWidget);
    expect(find.byIcon(Icons.check_box_rounded), findsOneWidget);
    expect(find.byIcon(Icons.check_box_outline_blank_rounded), findsWidgets);
  });

  group('anchors', () {
    test('GitHub-style slugs: lower case, punctuation dropped, repeats numbered', () {
      expect(markdownSlug('Hello, World!'), 'hello-world');
      expect(markdownSlug('C# & C++ (2024)'), 'c--c-2024');
      expect(markdownSlug('snake_case and-dash'), 'snake_case-and-dash');
      expect(markdownSlug('Ünïcode Wörds'), 'ünïcode-wörds');
      final slugger = MarkdownSlugger();
      expect(
        [
          for (final t in ['Intro', 'Intro', 'Intro-1', 'Intro']) slugger.slug(t),
        ],
        ['intro', 'intro-1', 'intro-1-1', 'intro-2'],
      );
    });

    test('each space in a heading is a dash in its slug, as on GitHub', () {
      final nodes = md.Document(extensionSet: md.ExtensionSet.gitHubFlavored).parseInline(' Foo  Bar ');
      expect(markdownPlainText(nodes), 'Foo Bar');
      expect(markdownSlug(markdownPlainText(nodes, collapseWhitespace: false)), 'foo--bar');
    });

    test('a link anchor is matched percent-decoded and in any case', () {
      expect(normalizeMarkdownAnchor('#My%20Heading'), 'my heading');
      expect(normalizeMarkdownAnchor('#user-content-Setup'), 'setup');
      expect(normalizeMarkdownAnchor('#bad%zz'), 'bad%zz');
    });

    test('plain text drops inline markup', () {
      expect(
        markdownInlinePlainText('**Setup** [docs](x) `code` ![alt text](i.png) <b>bold</b> _em_'),
        'Setup docs code alt text bold em',
      );
      expect(markdownInlinePlainText('Use `<div>` tags'), 'Use <div> tags');
    });
  });

  group('links in the preview', () {
    /// Taps the link whose text is [label] by calling its recognizer: a
    /// selection area over the preview would take a synthetic tap.
    void tapLink(WidgetTester tester, String label) {
      TapGestureRecognizer? findLink(InlineSpan span) {
        if (span is! TextSpan) return null;
        final recognizer = span.recognizer;
        if (recognizer is TapGestureRecognizer && span.toPlainText() == label) return recognizer;
        for (final child in span.children ?? const <InlineSpan>[]) {
          final found = findLink(child);
          if (found != null) return found;
        }
        return null;
      }

      for (final rich in tester.widgetList<RichText>(find.byType(RichText))) {
        final found = findLink(rich.text);
        if (found != null) return found.onTap!();
      }
      fail('no link "$label"');
    }

    Future<ScrollController> pumpPreview(WidgetTester tester, List<String> lines) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownPreview(lines: lines, baseDirectory: null, fontSize: 16, controller: controller),
          ),
        ),
      );
      await tester.pump();
      return controller;
    }

    List<String> filler(int count) => [
      for (var i = 0; i < count; i++) ...['Paragraph $i of filler text.', ''],
    ];

    testWidgets('a #heading link scrolls the preview to that heading', (tester) async {
      final controller = await pumpPreview(tester, [
        // The second heading's slug repeats the first's, so it gets `-1`.
        '[Jump](#Far-Away-Section-1)',
        '',
        ...filler(200),
        '## Far Away: Section!',
        '',
        '## Far away section',
        '',
        ...filler(50),
      ]);
      expect(find.textContaining('Far away section', findRichText: true), findsNothing);
      tapLink(tester, 'Jump');
      await tester.pumpAndSettle();
      expect(controller.offset, greaterThan(0));
      expect(find.textContaining('Far away section', findRichText: true).hitTestable(), findsOneWidget);
      // Brought to the top: the heading above it is scrolled past.
      expect(find.textContaining('Far Away: Section!', findRichText: true).hitTestable(), findsNothing);
    });

    testWidgets('an unknown anchor or a relative file link tells the reader', (tester) async {
      await pumpPreview(tester, ['[Nowhere](#missing) and [Other](other.md)']);
      tapLink(tester, 'Nowhere');
      await tester.pump();
      expect(find.text("Couldn't open this link."), findsOneWidget);
      ScaffoldMessenger.of(tester.element(find.byType(Scaffold))).removeCurrentSnackBar();
      await tester.pumpAndSettle();
      tapLink(tester, 'Other');
      await tester.pump();
      expect(find.text("Couldn't open this link."), findsOneWidget);
    });

    testWidgets('a footnote reference scrolls to the footnote, and its backref back', (tester) async {
      final controller = await pumpPreview(tester, [
        'Claim[^note].',
        '',
        for (var i = 0; i < 200; i++) ...['Paragraph $i of filler text.', ''],
        '[^note]: The footnote text.',
      ]);
      expect(find.textContaining('The footnote text', findRichText: true), findsNothing);
      tapLink(tester, '1');
      await tester.pumpAndSettle();
      expect(controller.offset, greaterThan(0));
      expect(find.textContaining('The footnote text', findRichText: true).hitTestable(), findsOneWidget);

      tapLink(tester, '↩');
      await tester.pumpAndSettle();
      expect(find.textContaining('Claim', findRichText: true).hitTestable(), findsOneWidget);
    });

    testWidgets('an image inside a link is tappable', (tester) async {
      await pumpPreview(tester, ['[![badge](b.png)](#missing)']);
      await tester.tap(find.byIcon(Icons.image_not_supported_outlined));
      await tester.pump();
      expect(find.text("Couldn't open this link."), findsOneWidget);
    });

    testWidgets('choosing an outline entry in Preview scrolls the preview and stays there', (tester) async {
      final c = MarkdownController();
      addTearDown(c.dispose);
      await c.loadBytes(
        Uint8List.fromList(
          utf8.encode(
            [
              '# Top',
              '',
              for (var i = 0; i < 200; i++) ...['Paragraph $i of filler text.', ''],
              'Last part',
              '---',
              'end',
            ].join('\n'),
          ),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: MarkdownView(controller: c)),
        ),
      );
      await tester.pump();
      final outline = await c.outline();
      expect(outline.map((e) => e.title), ['Top', 'Last part']);
      c.goToOutlineEntry(outline.last);
      await tester.pumpAndSettle();
      expect(c.viewMode.value, MarkdownViewMode.preview);
      expect(find.textContaining('Last part', findRichText: true).hitTestable(), findsOneWidget);
    });

    Future<MarkdownController> showView(WidgetTester tester, List<String> lines) async {
      final c = MarkdownController();
      addTearDown(c.dispose);
      await c.loadBytes(Uint8List.fromList(utf8.encode(lines.join('\n'))));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: MarkdownView(controller: c)),
        ),
      );
      await tester.pump();
      return c;
    }

    testWidgets('an outline entry finds its heading among titles differing only in case', (tester) async {
      final c = await showView(tester, [
        '## Notes',
        '',
        'First body',
        '',
        ...filler(100),
        '## NOTES',
        '',
        'Second body',
        '',
        ...filler(100),
        '## notes',
        '',
        'Third body',
        '',
        ...filler(100),
      ]);
      final outline = await c.outline();
      expect(outline.map((e) => e.title), ['Notes', 'NOTES', 'notes']);
      c.goToOutlineEntry(outline.last);
      await tester.pumpAndSettle();
      expect(find.textContaining('Third body', findRichText: true).hitTestable(), findsOneWidget);
      c.goToOutlineEntry(outline[1]);
      await tester.pumpAndSettle();
      expect(find.textContaining('Second body', findRichText: true).hitTestable(), findsOneWidget);
      expect(find.textContaining('Third body', findRichText: true).hitTestable(), findsNothing);
    });

    testWidgets('an outline entry skips a same-titled heading nested in a list', (tester) async {
      final c = await showView(tester, [
        '- ## Notes',
        '',
        'Nested body',
        '',
        ...filler(100),
        '## Notes',
        '',
        'Top body',
        '',
        ...filler(100),
      ]);
      final outline = await c.outline();
      expect(outline.map((e) => e.title), ['Notes']);
      c.goToOutlineEntry(outline.single);
      await tester.pumpAndSettle();
      expect(find.textContaining('Top body', findRichText: true).hitTestable(), findsOneWidget);
      expect(find.textContaining('Nested body', findRichText: true).hitTestable(), findsNothing);
    });

    testWidgets('YAML front matter is not shown; a leading thematic break is', (tester) async {
      await pumpPreview(tester, ['---', 'title: Hidden', '---', '# Doc']);
      expect(find.textContaining('Hidden', findRichText: true), findsNothing);
      expect(find.textContaining('Doc', findRichText: true), findsOneWidget);

      await pumpPreview(tester, ['---', 'Intro', '---', '# Doc']);
      expect(find.textContaining('Intro', findRichText: true), findsOneWidget);
    });

    testWidgets('a link to a heading with a double space uses a double dash', (tester) async {
      final controller = await pumpPreview(tester, [
        '[Jump](#foo--bar)',
        '',
        ...filler(200),
        '## Foo  Bar',
        '',
        ...filler(50),
      ]);
      tapLink(tester, 'Jump');
      await tester.pumpAndSettle();
      expect(controller.offset, greaterThan(0));
      expect(find.textContaining('Foo', findRichText: true).hitTestable(), findsOneWidget);
    });
  });
}
