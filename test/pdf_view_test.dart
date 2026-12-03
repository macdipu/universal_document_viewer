import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:universal_document_viewer/pdf.dart';
import 'package:universal_document_viewer/src/pdf/pdf_image_cache.dart';

const _features = 'test/fixtures/pdf/features.pdf';

/// Lets real work (the PDF worker, image decoding) run until [done], pumping
/// frames in between.
Future<void> _until(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  }
  expect(done(), isTrue, reason: 'timed out');
}

double _zoom(WidgetTester tester) {
  final viewer = tester.widget<InteractiveViewer>(find.byType(InteractiveViewer));
  return viewer.transformationController!.value.getMaxScaleOnAxis();
}

void main() {
  test('the image cache never evicts what the view wants', () async {
    final document = await PdfiumDocument.openFile(_features);
    // A budget smaller than one image: only unwanted images may go.
    final cache = PdfImageCache(document, maxBytes: 1);
    final arrived = Completer<void>();
    cache.addListener(() {
      if (!arrived.isCompleted && [0, 1, 2, 3].every((p) => cache.base(p) != null)) arrived.complete();
    });
    cache.request(
      basePages: [0, 1, 2, 3],
      visiblePages: {0, 1, 2, 3},
      baseWidth: (_) => 256,
      tileFullSize: (_) => Size.zero,
    );
    await arrived.future.timeout(const Duration(seconds: 10));
    for (final page in [0, 1, 2, 3]) {
      expect(cache.base(page), isNotNull, reason: 'page $page');
    }
    cache.dispose();
    await document.close();
  });

  test('opening while an open is under way reuses it', () async {
    final controller = PdfController();
    final first = controller.loadFile(_features);
    expect(identical(controller.loadFile(_features), first), isTrue);
    await first;
    final document = controller.document;
    expect(document, isNotNull);
    expect(controller.status, DocumentStatus.ready);
    expect(
      controller.location.value,
      DocumentLocation(current: 1, count: document!.pageCount, unit: DocumentUnit.page),
    );
    await controller.loadFile(_features);
    expect(identical(controller.document, document), isTrue);
    controller.dispose();
  });

  testWidgets('fitWidth returns to page width after zooming in', (tester) async {
    final controller = PdfController()..loadFile(_features);
    await tester.pumpWidget(MaterialApp(home: PdfView(controller: controller)));
    await _until(tester, () => controller.status == DocumentStatus.ready);
    await tester.pump();
    await tester.pump();
    controller.zoomIn();
    controller.zoomIn();
    controller.zoomIn();
    await tester.pump();
    await tester.pump();
    expect(_zoom(tester), closeTo(2.0, 0.001));
    controller.fitWidth();
    await tester.pump();
    await tester.pump();
    expect(_zoom(tester), closeTo(1.0, 0.001));
    expect(controller.zoom, closeTo(1.0, 0.001));
  });

  testWidgets('toolbar actions: zoom steps and limits, page jump, view mode', (tester) async {
    final controller = PdfController()..loadFile(_features);
    await tester.pumpWidget(MaterialApp(home: PdfView(controller: controller)));
    await _until(tester, () => controller.status == DocumentStatus.ready);
    await tester.pump();
    await tester.pump();

    // Zoom out at page width goes no lower; zoom in steps up and stops at the top step.
    controller.zoomOut();
    await tester.pump();
    expect(controller.zoom, 1.0);
    for (final step in [1.25, 1.5, 2.0]) {
      controller.zoomIn();
      await tester.pump();
      await tester.pump();
      expect(_zoom(tester), closeTo(step, 0.001), reason: 'zoom in to $step');
    }
    controller.zoomOut();
    await tester.pump();
    await tester.pump();
    expect(_zoom(tester), closeTo(1.5, 0.001), reason: 'zoom out one step');
    for (var i = 0; i < 10; i++) {
      controller.zoomIn();
    }
    await tester.pump();
    await tester.pump();
    expect(controller.zoom, PdfController.zoomSteps.last);

    // Page jump (the "Page x of y" button) and the layout toggle both keep the page.
    controller.fitWidth();
    await tester.pump();
    await tester.pump();
    expect(controller.pageCount, greaterThan(2));
    await controller.jumpToPage(3);
    await tester.pump();
    await tester.pump();
    expect(controller.currentPage, 3);
    final before = controller.viewMode;
    controller.toggleViewMode();
    await tester.pump();
    await tester.pump();
    expect(controller.viewMode, isNot(before));
    expect(controller.currentPage, 3, reason: 'switching layout stays on the page');
    controller.toggleViewMode();
    await tester.pump();
    expect(controller.viewMode, before);
  });

  testWidgets('a resize keeps the zoom and the page being read', (tester) async {
    addTearDown(tester.view.reset);
    final controller = PdfController()..loadFile(_features);
    await tester.pumpWidget(MaterialApp(home: PdfView(controller: controller)));
    await _until(tester, () => controller.status == DocumentStatus.ready);
    await tester.pump();
    await tester.pump();
    controller.jumpToPage(3);
    controller.zoomIn();
    controller.zoomIn();
    await tester.pump();
    await tester.pump();
    expect(_zoom(tester), closeTo(1.5, 0.001));
    expect(controller.currentPage, 3);

    // The keyboard opens: the view gets shorter.
    tester.view.physicalSize = Size(tester.view.physicalSize.width, tester.view.physicalSize.height / 2);
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(_zoom(tester), closeTo(1.5, 0.001));
    expect(controller.currentPage, 3);

    // The window narrows: pages shrink, the reader stays put.
    tester.view.physicalSize = Size(tester.view.physicalSize.width * 0.75, tester.view.physicalSize.height);
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(_zoom(tester), closeTo(1.5, 0.001));
    expect(controller.currentPage, 3);

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async => controller.dispose());
  });

  testWidgets('a new controller shows its own document', (tester) async {
    final first = PdfController()..loadFile(_features);
    final second = PdfController()..loadFile(_features);
    await tester.pumpWidget(MaterialApp(home: PdfView(controller: first)));
    await _until(tester, () => first.status == DocumentStatus.ready);
    await tester.pumpWidget(MaterialApp(home: PdfView(controller: second)));
    await _until(tester, () => second.status == DocumentStatus.ready);
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      first.dispose();
      second.dispose();
    });
  });

  testWidgets('a view built after the document opened shows it', (tester) async {
    final controller = PdfController();
    await tester.runAsync(() => controller.loadFile(_features));
    expect(controller.status, DocumentStatus.ready);
    await tester.pumpWidget(MaterialApp(home: PdfView(controller: controller)));
    await _until(tester, () => find.byType(CircularProgressIndicator).evaluate().isEmpty);
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async => controller.dispose());
  });

  testWidgets('a thumbnail built before the document opens renders once it does', (tester) async {
    final controller = PdfController();
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(width: 70, height: 90, child: PdfPageThumbnail(controller: controller, pageNumber: 1)),
        ),
      ),
    );
    expect(find.byType(RawImage), findsNothing);
    await tester.runAsync(() => controller.loadFile(_features));
    await _until(tester, () => find.byType(RawImage).evaluate().isNotEmpty);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async => controller.dispose());
  });
}
