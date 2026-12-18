import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:universal_document_viewer/src/plain_text/text_links.dart';
import 'package:universal_document_viewer/universal_document_viewer.dart';

void main() {
  group('findTextLinks', () {
    List<String> targets(String line) => [for (final link in findTextLinks(line)) link.target];

    test('finds web, www, mailto and e-mail addresses', () {
      expect(
        targets('See https://example.com/a?b=1, www.example.org or mailto:me@example.com; mail you@example.net.'),
        ['https://example.com/a?b=1', 'www.example.org', 'mailto:me@example.com', 'you@example.net'],
      );
    });

    test('positions cover exactly the address', () {
      const line = 'go to http://a.example/x now';
      final link = findTextLinks(line).single;
      expect(line.substring(link.start, link.end), 'http://a.example/x');
    });

    test('trailing punctuation is left out, balanced brackets kept', () {
      expect(targets('Read https://example.com/page.'), ['https://example.com/page']);
      expect(targets('(see https://example.com/x)'), ['https://example.com/x']);
      expect(targets('Wiki: https://en.wikipedia.org/wiki/Foo_(bar)).'), ['https://en.wikipedia.org/wiki/Foo_(bar)']);
      expect(targets('"https://example.com/q?a=1",'), ['https://example.com/q?a=1']);
      expect(targets('end https://example.com/!?'), ['https://example.com/']);
    });

    test('ignores text that is not an address', () {
      expect(findTextLinks('plain words, e.g. version 1.2.3 and a@b'), isEmpty);
      expect(findTextLinks('javascript:alert(1) file:///etc/passwd'), isEmpty);
      expect(findTextLinks('xhttp://nope.example'), isEmpty);
    });

    test('skips lines past the length limit', () {
      final long = 'https://example.com ${'x' * maxLinkDetectionLineLength}';
      expect(findTextLinks(long), isEmpty);
    });
  });

  group('PlainTextView', () {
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

    const line = 'Docs at https://example.com/docs. Mail help@example.com';

    Future<PlainTextController> show(WidgetTester tester, {bool detectLinks = true}) async {
      final controller = PlainTextController();
      addTearDown(controller.dispose);
      await tester.runAsync(() => controller.loadBytes(Uint8List.fromList(utf8.encode('$line\nno links here'))));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PlainTextView(controller: controller, detectLinks: detectLinks),
          ),
        ),
      );
      await tester.pump();
      return controller;
    }

    List<TextSpan> spansOf(WidgetTester tester, String text) {
      final rich = tester.widget<RichText>(
        find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == text),
      );
      final spans = <TextSpan>[];
      rich.text.visitChildren((span) {
        if (span is TextSpan && span.text != null) spans.add(span);
        return true;
      });
      return spans;
    }

    testWidgets('addresses are drawn as links and open when tapped', (tester) async {
      await show(tester);
      final link = spansOf(tester, line).firstWhere((s) => s.text == 'https://example.com/docs');
      expect(link.recognizer, isA<TapGestureRecognizer>());
      expect(link.style?.decoration, TextDecoration.underline);

      await tester.tapOnText(find.textRange.ofSubstring('https://example.com/docs'));
      await tester.pumpAndSettle();
      await tester.tapOnText(find.textRange.ofSubstring('help@example.com'));
      await tester.pumpAndSettle();
      expect(launched, ['https://example.com/docs', 'mailto:help@example.com']);
    });

    testWidgets('text around a link does not open it', (tester) async {
      await show(tester);
      await tester.tapOnText(find.textRange.ofSubstring('Docs at'));
      await tester.pumpAndSettle();
      expect(launched, isEmpty);
    });

    testWidgets('search highlights still show over and beside links', (tester) async {
      final controller = await show(tester);
      controller.search('example');
      await tester.pumpAndSettle();
      final spans = spansOf(tester, line);
      final matches = spans.where((s) => s.text == 'example').toList();
      expect(matches, hasLength(2));
      expect(matches.every((s) => s.style?.backgroundColor != null), isTrue);
      expect(matches.every((s) => s.recognizer != null), isTrue, reason: 'both are inside links');
      expect(spans.map((s) => s.text).join(), line);
    });

    testWidgets('detectLinks: false leaves the text plain', (tester) async {
      await show(tester, detectLinks: false);
      expect(find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == line), findsOneWidget);
      final spans = spansOf(tester, line);
      expect(spans.every((s) => s.recognizer == null), isTrue);
      await tester.tapOnText(find.textRange.ofSubstring('https://example.com/docs'));
      await tester.pumpAndSettle();
      expect(launched, isEmpty);
    });
  });
}
