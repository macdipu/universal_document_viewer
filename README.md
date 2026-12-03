# universal_document_viewer

[![pub package](https://img.shields.io/pub/v/universal_document_viewer.svg)](https://pub.dev/packages/universal_document_viewer)
[![CI](https://github.com/macdipu/universal_document_viewer/actions/workflows/ci.yml/badge.svg)](https://github.com/macdipu/universal_document_viewer/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Open and read documents in Flutter: **PDF, Word (.docx), Excel (.xlsx), CSV, PowerPoint (.pptx), Markdown and plain text**, with one widget or one controller API that is the same for every format.

- **Self-contained.** The document engines are part of the package: PDF is drawn by PDFium, and Word, spreadsheets and slides are read by Dart code written for this package. No web view, no other app, no second document plugin.
- **Show a file in one line** with `DocumentViewer.file(path)`, or build your own reader screen on the controllers.
- **Select and copy text** in every format, and read **scanned PDF pages** with the text recognizer of your choice (OCR).
- **Everything a reader app needs:** search, zoom, table of contents, saving and restoring the reading position, PDF highlights and rotation, thumbnails, translatable text and theming.

Runs on Android, iOS, macOS, Windows and Linux (not web yet).

<p>
  <img src="https://raw.githubusercontent.com/macdipu/universal_document_viewer/main/screenshots/1_home.png" width="200" alt="The example app's home screen">
  <img src="https://raw.githubusercontent.com/macdipu/universal_document_viewer/main/screenshots/2_pdf.png" width="200" alt="A PDF">
  <img src="https://raw.githubusercontent.com/macdipu/universal_document_viewer/main/screenshots/3_word.png" width="200" alt="A Word document">
  <img src="https://raw.githubusercontent.com/macdipu/universal_document_viewer/main/screenshots/4_sheet.png" width="200" alt="An Excel sheet">
</p>

## Contents

- [Install](#install)
- [Supported formats](#supported-formats)
- [Show a document](#show-a-document)
- [Build your own reader UI](#build-your-own-reader-ui)
- [Select and copy text](#select-and-copy-text)
- [Each format](#each-format) (PDF, Word, spreadsheets, PowerPoint, plain text, Markdown)
- [Saving the reading position](#saving-the-reading-position)
- [Errors](#errors)
- [Translating and theming](#translating-and-theming)
- [Thumbnails](#thumbnails)
- [Reading a file without showing it](#reading-a-file-without-showing-it)
- [How it compares](#how-it-compares)
- [Showcase](#showcase-openreader)
- [Contributing](#contributing)
- [Licence](#licence)

## Install

```sh
flutter pub add universal_document_viewer
```

It needs Dart 3.13 or later and Flutter 3.47 or later, and runs on Android, iOS, macOS, Windows and Linux (not web yet).

**Your app must use `material_ui`.** The widgets are built on [`material_ui`](https://pub.dev/packages/material_ui), the Material library Flutter 3.47 moved out of the framework. Use its `MaterialApp` (`import 'package:material_ui/material_ui.dart';`); `dart fix --apply --code=migrate_design_widgets` moves an app's imports. See [Using it in an app that is still on the old Material library](#using-it-in-an-app-that-is-still-on-the-old-material-library) if you cannot move yet.

**PDFium** comes with it. The package's build hook (`hook/build.dart`) downloads a prebuilt PDFium for the target platform from [bblanchon/pdfium-binaries](https://github.com/bblanchon/pdfium-binaries) at build time. The release is pinned, and every archive is checked against a pinned SHA-256 before it's used. The first build for each platform needs network access.

## Supported formats

| Format | What is supported |
|---|---|
| **PDF** | Continuous or side-by-side pages, zoom with tiles, search with a check for scanned PDFs without text, links, password-protected files |
| **Word** | Reflowed or print layout with measured pages, headers, footers and page numbers; paragraph and character styles, lists, tables with merged cells, images, links and bookmarks, footnotes and endnotes |
| **Excel, CSV** | Several sheets (hidden ones stay hidden), column widths, row heights, frozen panes, merged cells, fonts, fills, borders, number formats, conditional formatting (colours and data bars), notes, links |
| **PowerPoint** | Titles, paragraphs with indent levels, tables and pictures, per slide |
| **Plain text, Markdown** | `.txt` and other text as plain text; `.md` as a rendered preview, highlighted source or both side by side |

Legacy binary `.doc`, `.xls` and `.ppt` files aren't supported yet. They're next: `.xls` first, then `.doc` and `.ppt`, each read by the package's own engines like the other formats.

### Using it in an app that is still on the old Material library

`package:flutter/material.dart` is a separate, deprecated copy of Material, so under its `MaterialApp` the widgets cannot find their theme and fail with "No MaterialLocalizations found". An app that cannot move yet (for example one built on `GetMaterialApp`, which still uses the old library) can give the widgets what they look for with a small wrapper placed in the app's `builder`, below the old theme and above the navigator:

```dart
import 'package:flutter/material.dart' as legacy; // the old library, on purpose
import 'package:material_ui/material_ui.dart';

class MaterialUiHost extends StatelessWidget {
  const MaterialUiHost({super.key, required this.light, required this.dark, required this.child});

  final ThemeData light, dark; // your themes, as material_ui ThemeData
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // Follow the theme the old MaterialApp resolved (its light or dark one).
    final isDark = legacy.Theme.of(context).brightness == Brightness.dark;
    return Localizations.override(
      context: context,
      delegates: const [GlobalMaterialLocalizations.delegate],
      child: AnimatedTheme(data: isDark ? dark : light, child: ScaffoldMessenger(child: child)),
    );
  }
}

// MaterialApp(builder: (context, child) => MaterialUiHost(light: light, dark: dark, child: child!), ...)
```

This works in OpenReader, which is built on `GetMaterialApp`. It is a bridge: moving the app to `material_ui`'s `MaterialApp` is the better fix.

## Show a document

```dart
import 'package:universal_document_viewer/universal_document_viewer.dart';

DocumentViewer.file(path)
```

`DocumentViewer` picks the reader by file type and adds a small toolbar: where the reader is, previous and next for pages and slides, zoom, and search. A workbook with several sheets gets a tab per sheet.

```dart
DocumentViewer.file(
  path,
  initialPosition: savedPosition, // reopen where the reader left off
  onPositionChanged: (position) => save(path, position),
  passwordProvider: askForPassword, // Future<String?> Function(); for encrypted PDFs
  errorBuilder: (context, error) => MyErrorView(error),
  showToolbar: true,
)
```

`DocumentViewer.bytes(bytes, format: DocumentFormat.pdf)` shows a document held in memory.

The [example app](example/) shows every format, with sample documents.

## Build your own reader UI

For your own app bar, toolbar or search field, use a format's **controller** and **view**. Every controller extends `DocumentController`, so the code that drives one format drives them all:

| What | `DocumentController` |
|---|---|
| Loading | `loadFile(path)`, `loadBytes(bytes)`, `status` (`idle`, `loading`, `ready`, `failed`), `error` |
| Where the reader is | `location` (current and count of pages, slides, rows, lines, or a percentage), `goTo(number)` |
| Saving the place | `position`, `onPositionChanged` |
| Zoom | `zoom`, `minZoom`, `maxZoom`, `canZoomIn`, `canZoomOut`, `zoomIn()`, `zoomOut()`, `setZoom(zoom)` |
| Search | `search(query)`, `nextMatch()`, `previousMatch()`, `clearSearch()`, `searchState` |
| Table of contents | `await outline()` gives `OutlineEntry`s (`title`, `level`, `target`); `goToOutlineEntry(entry)` moves there. A PDF gives its bookmarks, Word its headings, a deck its slide titles and Markdown its headings; a spreadsheet and plain text give an empty list. |
| Selection | `hasSelection`, `selectedText()`, `copySelection()`, `copyAllText()`, `clearSelection()`, `selectAll()`: see [Select and copy text](#select-and-copy-text) |

`location` and `searchState` are `ValueListenable`s: listen to just the part you show. Controllers are plain `ChangeNotifier`s with no state-management package and no storage. Dispose a controller you create.

A toolbar written once, for every format:

```dart
class ReaderToolbar extends StatelessWidget {
  const ReaderToolbar({super.key, required this.controller});

  final DocumentController controller;

  @override
  Widget build(BuildContext context) {
    final strings = DocumentViewerStrings.of(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => Row(children: [
        ValueListenableBuilder(
          valueListenable: controller.location,
          builder: (context, location, _) => Text(strings.location(location)), // "Page 3 of 12"
        ),
        IconButton(icon: const Icon(Icons.zoom_out), onPressed: controller.canZoomOut ? controller.zoomOut : null),
        IconButton(icon: const Icon(Icons.zoom_in), onPressed: controller.canZoomIn ? controller.zoomIn : null),
      ]),
    );
  }
}
```

And a reader screen around it:

```dart
class ReaderScreen extends StatefulWidget {
  const ReaderScreen({super.key, required this.path});

  final String path;

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen> {
  late final controller = WordController()..loadFile(widget.path);

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: TextField(onChanged: controller.search, onSubmitted: (_) => controller.nextMatch()),
    ),
    body: ListenableBuilder(
      listenable: controller,
      builder: (context, _) => switch (controller.status) {
        DocumentStatus.ready => WordView(controller: controller),
        DocumentStatus.failed => Center(child: Text(DocumentViewerStrings.of(context).loadError(controller.error!))),
        _ => const Center(child: CircularProgressIndicator()),
      },
    ),
    bottomNavigationBar: ReaderToolbar(controller: controller),
  );
}
```

Search counts every occurrence, and the views highlight the current match apart from the others. `DocumentViewerStrings.of(context).searchStatus(controller.searchState.value)` gives "3 of 12", "No matches", or "Searching…" while a PDF is still being searched.

### Where the formats differ

The API is the same everywhere; a few behaviours are worth knowing:

| Format | Notes |
|---|---|
| PDF | Search runs in the background: matches arrive page by page, with `searchState.isSearching` set meanwhile, and a scanned PDF reports no searchable text. Zoom goes from page width (1) to 8. An encrypted file needs `passwordProvider`. |
| Word | In print layout `location` counts pages; reflowed, it's a percentage. The page count is 0 until the view has laid the pages out. Zoom reflows the text when reflowed and scales whole pages in print layout. |
| Spreadsheets | Search counts matching cells (as Excel's Find does) on the sheet on screen; switching sheets ends it. `goTo(n)` scrolls to row n; `goToCell('B3')` takes a reference. |
| PowerPoint | A reading view, not the slide's layout. Zoom enlarges the text; pictures keep their size. |
| Plain text | Zoom scales `PlainTextView.fontSize`. |

`goTo` and `setZoom` can be called as soon as a controller exists: they take effect once the document is loaded and its view has laid it out. `status == DocumentStatus.ready` means the file is parsed, not yet drawn.

## Select and copy text

Every format selects text. Word, plain text, Markdown and slides use Flutter's `SelectionArea`; a PDF has its own text layer. With the mouse, drag over text (double click for a word, triple for a line), press Ctrl or Cmd+C to copy, +A to select all, Esc to clear, or right-click for a menu. On touch, long-press a word, drag the handles, and use the floating toolbar. Any controller has what a toolbar needs (`controller` here is the format's own):

```dart
controller.hasSelection;       // ValueListenable<bool>
controller.selectedText();     // String? (cells as tab-separated rows in a spreadsheet)
await controller.copySelection();
await controller.copyAllText();    // the whole document, even pages not on screen

// A PDF can add its own items (highlight, bookmark, look up) to the menu over selected text:
PdfView(controller: pdf, selectionMenuItems: (context, c) => [
  ContextMenuButtonItem(label: 'Highlight', onPressed: () => highlight(c.selectedText())),
]);
```

## Each format

Import `universal_document_viewer.dart` for everything, or one format's library to keep imports small; each exports the shared `DocumentController` API too.

| Library | Controller | View | Extras |
|---|---|---|---|
| `pdf.dart` | `PdfController` | `PdfView` | password, page layout, fit width, page thumbnails |
| `word.dart` | `WordController` | `WordView` | continuous or print layout, page thumbnails |
| `spreadsheet.dart` | `SpreadsheetController` | `SpreadsheetView` | sheets, go to a cell, freeze the header row |
| `slides.dart` | `SlidesController` | `SlidesView` | previous / next slide, `SlideCard` for previews |
| `plain_text.dart` | `PlainTextController` | `PlainTextView` | line wrap |
| `markdown.dart` | `MarkdownController` | `MarkdownView` | preview, code or split mode |

### PDF

```dart
final pdf = PdfController(passwordProvider: askForPassword)..loadFile(path);

PdfView(controller: pdf)

pdf.toggleViewMode(); // continuous <-> pages side by side (PdfViewMode)
pdf.fitWidth();
PdfPageThumbnail(controller: pdf, pageNumber: 3);
```

Pages are built only near the viewport, each as a low-resolution image sharpened with tiles when zoomed in. Pinch, double-tap and the mouse wheel zoom. Web links open outside the app (`http`, `https` and `mailto` only); links to pages jump.

#### Highlights

The package draws highlights and keeps none: save what the user selected and give it back when the document opens again.

```dart
final ranges = await pdf.selectedRanges();                  // List<PdfTextRange>: page + character range
pdf.setHighlights([for (final r in ranges) PdfHighlight(range: r, color: Colors.yellow)]);
```

#### Rotate the pages

```dart
await pdf.rotateClockwise();   // also rotateCounterclockwise() and rotate(quarterTurns)
pdf.rotation;                  // 0-3 quarter turns clockwise
```

Selection, search hits and links follow the turn; selection and OCR results are dropped. It is not saved, and the file is not changed.

#### Draw over the pages

`PdfView(pageOverlayBuilder: (context, page, size) => ...)` draws your own widget over each page, in the page's own box, so it stays on the page as it scrolls and zooms. It takes no touches.

#### Text in scanned pages (OCR)

A scanned page is a picture, so it has no text to select. The package has no recognizer of its own (so it adds no dependency); give it one by implementing `TextRecognizer` over your platform's text recognition:

```dart
class MyRecognizer extends TextRecognizer {
  @override bool get isAvailable => true;
  @override Future<OcrResult> recognize(OcrInput input) async {
    final lines = await myOcr(input.png);       // PNG bytes of the page
    return OcrResult(lines: [for (final l in lines) OcrLine(text: l.text, rect: l.box)]);
  }
}

final pdf = PdfController(textRecognizer: MyRecognizer())..loadFile(path);
if (await pdf.pageNeedsOcr(3)) await pdf.recognizePage(3);   // then it selects and copies like any text
```

`ocrStatusOf(page)` says whether a page is being read, done or failed, so you can show a button and progress. OCR text is not searchable.

An app can keep what was read, so an unchanged scan is not read again: save `pdf.ocrLinesOf(page)` (`PdfOcrLine`: `text` and `rect` in page points) and hand it back with `pdf.restoreOcr(page, lines)` when the same file opens again. The package stores nothing. Turning the pages drops OCR results, so restore only while `pdf.rotation == 0`.

### Word

```dart
final word = WordController()..loadFile(path);

WordView(controller: word)

word.viewMode = WordViewMode.paged; // print layout: real pages, headers and footers, page numbers
WordPageThumbnail(controller: word, page: 2);
```

In print layout `location` counts pages; reflowed, it's how far through the document the reader is, in percent. Zoom reflows the text in the continuous layout and scales the pages in print layout.

### Spreadsheets

```dart
final sheet = SpreadsheetController()..loadFile(path); // .xlsx or .csv

SpreadsheetView(controller: sheet)

sheet.switchSheet(1); // names in sheet.sheetNames
sheet.goToCell('Sheet2!B3');
sheet.freezeTopRow = true;
```

The grid builds only the cells on screen, with the file's column widths, row heights, hidden rows and columns, frozen panes, merged cells, number formats, borders, conditional formatting and notes. Tap a cell for its full value, formula and note. Tap a row or column header for its count, sum and average. Search matches cells, as Excel's Find does.

### PowerPoint

```dart
final slides = SlidesController()..loadFile(path);

SlidesView(controller: slides)

slides.nextSlide();
```

Each slide shows its title, text, tables and pictures as a reading view that reflows to the screen; it isn't the slide's original layout. `SlideCard(slide: slides.slides[i], number: i + 1)` draws one slide, for example scaled down as a preview.

### Plain text

```dart
final text = PlainTextController()..loadFile(path);

PlainTextView(controller: text, fontSize: 16)

text.wrap = false; // long lines scroll sideways
```

UTF-8, or UTF-16 with a byte order mark, falling back to Latin-1. Binary files are refused. Zoom scales `fontSize`.

### Markdown

```dart
final md = MarkdownController()..loadFile(path); // decoded and searched like plain text

MarkdownView(controller: md, fontSize: 16)

md.setViewMode(MarkdownViewMode.split); // preview (default), code or split
final facts = md.stats; // words, characters, lines, headings, links, images, reading time
```

Preview draws headings, lists, task lists, tables, quotes, links, images (relative paths resolve against `md.baseDirectory`, the file's folder) and highlighted code blocks. Code shows the source with line numbers and colouring; Split shows both and scrolls them together. Searching from Preview switches to Code. The saved position is the same `scrollOffset` and `line` as plain text, and works across modes. `MarkdownController.isMarkdownExtension(ext)` says whether a file should use it.

## Saving the reading position

A controller's `position` is a `ReadingPosition`: a plain `Map<String, Object?>` of JSON-safe values. Save it as-is (for example with `jsonEncode`) whenever `onPositionChanged` fires (debouncing is up to you), and pass it back as `initialPosition` to reopen at the same place. The keys are in `PositionKeys`:

| Format | Keys |
|---|---|
| PDF | `pageNumber`, `pageCount`, `viewMode` |
| Word | `scrollOffset`, `viewMode`, `paragraph` (the paragraph at the top) |
| Spreadsheets | `sheetIndex`, `verticalOffset`, `horizontalOffset`, `row`, `column`, `freezeTopRow` |
| PowerPoint | `slideIndex`, `slideCount` |
| Plain text | `scrollOffset`, `line` (the line at the top) |

## Errors

When loading fails, `status` is `DocumentStatus.failed` and `error` says why:
- `tooLarge`: the file, or a ZIP's declared contents, is bigger than the reader will load;
- `corrupted`: damaged or truncated, or an encrypted Office file;
- `passwordRequired`: an encrypted PDF without (or with a wrong) password;
- `unsupported`: not a format the package reads.

`PdfController.errorDetail` has the PDF engine's own exception.

Files from anywhere are expected. Office files are checked before they're parsed: a file over `ZipSafetyGuard.maxFileBytes` isn't read at all, `ZipSafetyGuard` refuses ZIPs with path traversal or oversized declared contents ("zip bombs"), and a part that inflates past its declared size is refused as it's read.

## Translating and theming

Every text the widgets show (messages, labels, tooltips, screen-reader descriptions) comes from `DocumentViewerStrings`, which is English by default. Subclass it and put it above your readers:

```dart
class GermanStrings extends DocumentViewerStrings {
  const GermanStrings();

  @override
  String get noMatches => 'Keine Treffer';

  @override
  String location(DocumentLocation location) => switch (location.unit) {
    DocumentUnit.page => 'Seite ${location.current} von ${location.count}',
    _ => super.location(location),
  };
}

DocumentViewerStringsScope(strings: const GermanStrings(), child: MyApp())
```

Search highlight colours come from the theme (secondary and tertiary containers). Set your own with the `DocumentViewerTheme` extension:

```dart
ThemeData(extensions: const [
  DocumentViewerTheme(matchBackground: Color(0xFFFFF59D), currentMatchBackground: Color(0xFFFFB74D)),
])
```

## Thumbnails

`DocumentThumbnails.render` draws a file's first page as PNG bytes of a given width (the height follows the page's shape):

```dart
final Uint8List? png = await DocumentThumbnails.render(path, width: 160);
final Uint8List? resumed = await DocumentThumbnails.render(path, width: 160, position: savedPosition);
```

| Format | First page | With a saved position |
|---|---|---|
| PDF | page 1 | the saved page |
| Word | page 1 in print layout | the print-layout page holding the paragraph that was at the top |
| PowerPoint | slide 1 | the saved slide |
| Spreadsheets | the top-left cells of the first visible sheet | the saved sheet, from the saved cell |
| Plain text | the first lines | from the line that was at the top |

It returns null rather than throwing for unsupported, damaged, encrypted or too-large files. Caching is up to you.

## Reading a file without showing it

The engines work on their own, with plain Dart models:
- `DocxReader.read(bytes)` returns a `WordDocument`;
- `XlsxReader.read(bytes)` and `CsvReader.read(text)` return a `Workbook`;
- `PptxParser.parse(bytes)` returns a `PptxPresentation`;
- `PdfiumDocument.openFile(path)` renders pages, extracts text and searches.

`testing.dart` has `buildDocx`, `buildXlsx` and `buildPptx`, which build small documents in memory for your tests.

## How it compares

Most Flutter document packages read one format, show files through a web view or a vendor engine, or hand the file to another app.

| Package | Formats | How it shows files | Platforms | Licence |
| --- | --- | --- | --- | --- |
| **universal_document_viewer** | PDF, DOCX, XLSX, CSV, PPTX, text | Its own engines: PDFium for PDF, Dart readers for the rest | Android, iOS, macOS, Windows, Linux | MIT |
| [pdfrx](https://pub.dev/packages/pdfrx) | PDF | PDFium; also edits and combines PDFs | Android, iOS, macOS, Windows, Linux, web | MIT |
| [syncfusion_flutter_pdfviewer](https://pub.dev/packages/syncfusion_flutter_pdfviewer) | PDF | Syncfusion's PDF library | Android, iOS, macOS, Windows, Linux, web | Syncfusion licence |
| [pdfx](https://pub.dev/packages/pdfx) | PDF | Pages rendered as images | Android, iOS, macOS, Windows, web | MIT |
| [flutter_pdfview](https://pub.dev/packages/flutter_pdfview) | PDF | The platform's native PDF view | Android, iOS | MIT |
| [docx_viewer](https://pub.dev/packages/docx_viewer) | DOCX, DOC | Flutter widgets | Android, iOS, macOS, Windows, Linux, web | MIT |
| [microsoft_viewer](https://pub.dev/packages/microsoft_viewer) | DOCX, PPTX, XLSX | Flutter widgets | Android, iOS, macOS, Windows, Linux, web | MIT |
| [power_file_view](https://pub.dev/packages/power_file_view), [flutter_filereader](https://pub.dev/packages/flutter_filereader) | Office, PDF, text | Tencent X5 on Android, WKWebView on iOS | Android, iOS | MIT / not stated |
| [open_filex](https://pub.dev/packages/open_filex) | Any | Opens the file in another app | Android, iOS | BSD-3-Clause |

Formats, platforms and licences are as listed on pub.dev in October 2026.

Another package fits better if you need **web** (pdfrx, Syncfusion), want to **edit, fill or annotate PDFs** (pdfrx, Syncfusion: this package only reads), or need legacy **.doc, .xls or .ppt** files today.

## Showcase: OpenReader

[OpenReader](https://play.google.com/store/apps/details?id=com.chowdhuryelab.openreader) is a document reader app built on universal_document_viewer.

## Contributing

Bug reports with a sample file, fixes and new features are welcome.
- [CONTRIBUTING.md](CONTRIBUTING.md): setup, tests, style, pull requests.
- [doc/architecture.md](doc/architecture.md): how the package is built, and where a change belongs.
- [SECURITY.md](SECURITY.md): report a file that crashes or hangs a parser privately.
- [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).

## Licence

MIT; see [LICENSE](LICENSE). PDFium and other third-party code keep their own licences; see [NOTICE.md](NOTICE.md) and `licenses/`.
