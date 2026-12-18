import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:universal_document_viewer/pdf.dart';
import 'package:universal_document_viewer/src/engines/pdfium/pdfium_worker.dart' show decodePdfUri;

/// A PDF with the objects given, numbered from 1, and the xref PDFium wants.
Uint8List _pdf(List<String> objects) {
  final out = BytesBuilder();
  void write(String text) => out.add(latin1.encode(text));
  write('%PDF-1.7\n');
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(out.length);
    write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xref = out.length;
  write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets) {
    write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  write('trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n');
  return out.toBytes();
}

/// Four pages: the first full of links; the second cropped to 612 x 692;
/// the third turned a quarter by /Rotate. Its outline has a titled entry, an
/// untitled one, and a child under the untitled one.
final _links = _pdf([
  '<< /Type /Catalog /Pages 2 0 R /Outlines 10 0 R >>',
  '<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R 14 0 R] /Count 4 >>',
  '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Annots [6 0 R 7 0 R 8 0 R 9 0 R] >>',
  '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /CropBox [0 0 612 692] >>',
  '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Rotate 90 >>',
  // Page 2, 400 points up: 292 down the cropped page.
  '<< /Type /Annot /Subtype /Link /Rect [72 700 200 720] /Border [0 0 0] /Dest [4 0 R /XYZ 0 400 0] >>',
  // UTF-8 in the address.
  r'<< /Type /Annot /Subtype /Link /Rect [72 650 200 670] /Border [0 0 0] '
      r'/A << /S /URI /URI (https://example.com/caf\303\251) >> >>',
  // Page 8 of 4.
  '<< /Type /Annot /Subtype /Link /Rect [72 600 200 620] /Border [0 0 0] /Dest [7 /XYZ 0 0 0] >>',
  // Page 3, turned: its x runs down the screen.
  '<< /Type /Annot /Subtype /Link /Rect [72 550 200 570] /Border [0 0 0] /Dest [5 0 R /XYZ 100 700 0] >>',
  '<< /Type /Outlines /First 11 0 R /Last 12 0 R /Count 2 >>',
  '<< /Title (Intro) /Parent 10 0 R /Next 12 0 R /Dest [4 0 R /XYZ null 400 null] >>',
  '<< /Parent 10 0 R /Prev 11 0 R /First 13 0 R /Last 13 0 R /Count 1 /Dest [3 0 R /Fit] >>',
  '<< /Title (Child) /Parent 12 0 R /Dest [5 0 R /XYZ 100 null 0] >>',
  // A last page, so the third can scroll to the top of the view.
  '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] >>',
]);

Future<void> _until(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  }
  expect(done(), isTrue, reason: 'timed out');
}

void main() {
  group('decodePdfUri', () {
    test('reads UTF-8', () {
      expect(decodePdfUri(utf8.encode('https://example.com/café')), 'https://example.com/café');
    });

    test('falls back to one character per byte when the bytes are not UTF-8', () {
      expect(decodePdfUri([0x63, 0x61, 0x66, 0xE9]), 'café');
    });

    test('leaves ASCII alone', () {
      expect(decodePdfUri(ascii.encode('mailto:a@b.org')), 'mailto:a@b.org');
    });
  });

  group('engine', () {
    late PdfiumDocument document;
    setUp(() async => document = await PdfiumDocument.openBytes(_links));
    tearDown(() => document.close());

    test('links carry the spot they lead to; an out-of-range page leads nowhere; UTF-8 addresses survive', () async {
      final links = await document.links(0);
      expect(links, hasLength(4));
      expect(links[0].page, 1);
      expect(links[0].pagePoint, const Offset(0, 400));
      expect(links[1].url, 'https://example.com/café');
      expect(links[1].page, isNull);
      expect(links[2].page, isNull, reason: 'page 8 of 4');
      expect(links[2].url, isNull);
      expect(links[2].rects, isNotEmpty);
      expect(links[3].page, 2);
      expect(links[3].pagePoint!.dx, 100);
    });

    test('topOf places a spot on the displayed page, honouring the crop box and rotation', () async {
      expect(await document.topOf(1, const Offset(double.nan, 400)), closeTo(292, 0.01));
      expect(await document.topOf(2, const Offset(100, double.nan)), closeTo(100, 0.01));
      // Upright, the y runs down the page: a spot with no y says nothing.
      expect(await document.topOf(1, const Offset(50, double.nan)), isNull);
      expect(await document.topOf(9, const Offset(0, 0)), isNull);
    });

    test('the outline keeps untitled bookmarks and the spot each leads to', () async {
      final entries = await document.outline();
      expect(entries.map((e) => (e.title, e.level, e.page)), [('Intro', 0, 1), ('', 0, 0), ('Child', 1, 2)]);
      expect(entries[0].pagePoint!.dy, 400);
      expect(entries[0].pagePoint!.dx, isNaN);
      expect(entries[1].pagePoint, isNull, reason: '/Fit names no spot');
      expect(entries[2].pagePoint!.dx, 100);
    });
  });

  test('PdfController.outline keeps an untitled bookmark, so its child stays under it', () async {
    final controller = PdfController();
    addTearDown(controller.dispose);
    await controller.loadBytes(_links);
    expect(await controller.outline(), const [
      OutlineEntry(title: 'Intro', level: 0, target: 2),
      OutlineEntry(title: '', level: 0, target: 1),
      OutlineEntry(title: 'Child', level: 1, target: 3),
    ]);
  });

  group('view', () {
    Future<PdfController> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(400, 300);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final controller = PdfController();
      addTearDown(() => tester.runAsync(() async => controller.dispose()));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: PdfView(controller: controller)),
        ),
      );
      await tester.runAsync(() => controller.loadBytes(_links));
      await _until(tester, () => controller.status == DocumentStatus.ready);
      await tester.pump();
      await tester.pump();
      return controller;
    }

    Finder pageFinder(int page) =>
        find.byWidgetPredicate((w) => w.runtimeType.toString() == '_PdfPage' && w.key == ValueKey(page));

    /// How far down page [page] the top of the view is, in points.
    double pointsAtTop(WidgetTester tester, PdfController controller, int page) {
      final rect = tester.getRect(pageFinder(page));
      final view = tester.getRect(find.byType(PdfView));
      return (view.top - rect.top) * controller.document!.pageSizes[page].width / rect.width;
    }

    /// The screen point of ([x], [y]) in displayed-page points on [page].
    Offset at(WidgetTester tester, PdfController controller, int page, double x, double y) {
      final rect = tester.getRect(pageFinder(page));
      return rect.topLeft + Offset(x, y) * rect.width / controller.document!.pageSizes[page].width;
    }

    testWidgets('an outline entry with a spot puts that spot at the top of the view', (tester) async {
      final controller = await open(tester);
      final outline = (await tester.runAsync(controller.outline))!;
      controller.goToOutlineEntry(outline.first);
      await _until(tester, () => pageFinder(1).evaluate().isNotEmpty && pointsAtTop(tester, controller, 1) > 1);
      expect(pointsAtTop(tester, controller, 1), closeTo(292, 1));
      // On the turned page the bookmark's x is how far down it goes.
      controller.goToOutlineEntry(outline.last);
      await _until(tester, () => pageFinder(2).evaluate().isNotEmpty && pointsAtTop(tester, controller, 2) > 1);
      expect(pointsAtTop(tester, controller, 2), closeTo(100, 1));
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('tapping a link with a spot goes to it; a link to a missing page says it leads nowhere', (
      tester,
    ) async {
      final controller = await open(tester);
      await tester.tapAt(at(tester, controller, 0, 136, 82));
      // The tap is settled once a double tap is ruled out.
      await tester.pump(const Duration(milliseconds: 400));
      await _until(tester, () => pageFinder(1).evaluate().isNotEmpty && pointsAtTop(tester, controller, 1) > 1);
      expect(pointsAtTop(tester, controller, 1), closeTo(292, 1));

      controller.goTo(1);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      // Page 8 of 4: y 600-620 up is 172-192 down.
      await tester.tapAt(at(tester, controller, 0, 136, 182));
      await tester.pump(const Duration(milliseconds: 400));
      await _until(tester, () => find.text("Couldn't open this link.").evaluate().isNotEmpty);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('the mouse over a link shows a pointing hand', (tester) async {
      final controller = await open(tester);
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: Offset.zero);
      Finder hand() => find.byWidgetPredicate((w) => w is MouseRegion && w.cursor == SystemMouseCursors.click);
      await gesture.moveTo(at(tester, controller, 0, 136, 82));
      await _until(tester, () => hand().evaluate().isNotEmpty);
      // Off the link, back to the default.
      await gesture.moveTo(at(tester, controller, 0, 400, 40));
      await tester.pump();
      expect(hand(), findsNothing);
      await gesture.removePointer();
    });
  });
}
