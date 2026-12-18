import 'dart:ui';

/// Why a PDF couldn't be opened.
enum PdfOpenError {
  /// The file is missing or unreadable.
  file,

  /// Not a PDF, or damaged beyond repair.
  format,

  /// Encrypted, and no password (or a wrong one) was given.
  password,

  /// An encryption scheme PDFium doesn't support.
  security,

  /// Any other PDFium load error.
  unknown,
}

/// Thrown when PDFium can't open a document; [error] says why.
class PdfOpenException implements Exception {
  /// An open failure for [error].
  const PdfOpenException(this.error);

  /// Why the document couldn't be opened.
  final PdfOpenError error;

  @override
  String toString() => 'PdfOpenException(${error.name})';
}

/// The worker went away (e.g. the native library failed to load).
class PdfEngineException implements Exception {
  /// An engine failure described by [message].
  const PdfEngineException(this.message);

  /// What went wrong, for logs rather than for users.
  final String message;

  @override
  String toString() => 'PdfEngineException: $message';
}

/// A request was cancelled before it ran.
class PdfCancelledException implements Exception {
  /// A cancelled request.
  const PdfCancelledException();

  @override
  String toString() => 'PdfCancelledException';
}

/// How urgently a request is served: what's on screen first.
///
/// The worker runs queued requests in this order, then oldest first.
enum PdfPriority {
  /// Needed for what's on screen now (the default for renders).
  visible,

  /// Likely needed soon (the default for text, search and links).
  prefetch,

  /// Needed eventually, e.g. thumbnails (their default).
  background,
}

/// A page's text as PDFium reads it, with each character's box.
class PdfPageText {
  /// A page's [text] and its per-character [boxes]; [sideways] when the
  /// page is turned 90 or 270 degrees.
  const PdfPageText(this.text, this.boxes, {this.sideways = false});

  /// One UTF-16 unit per character PDFium reports (it adds spaces and line
  /// breaks between words and lines).
  final String text;

  /// One box per [text] unit, in page points from the top-left of the page
  /// as displayed (rotation applied). Empty boxes for generated characters.
  final List<Rect> boxes;

  /// Whether the page is turned 90 or 270 degrees, so lines of text run up
  /// or down the screen rather than across it.
  final bool sideways;
}

/// A search hit on one page: the boxes it covers, one per line.
class PdfTextMatch {
  /// A match of `text.substring(start, end)` on [page].
  const PdfTextMatch({required this.page, required this.start, required this.end, required this.rects});

  /// 0-based page index.
  final int page;

  /// Offset of the match's first unit in the page's [PdfPageText.text].
  final int start;

  /// Offset just past the match's last unit in [PdfPageText.text]
  /// (exclusive).
  final int end;

  /// In page points from the top-left (rotation applied).
  final List<Rect> rects;
}

/// A bookmark: one line of the PDF's table of contents.
class PdfOutlineEntry {
  /// A bookmark [title] at nesting [level] (0 for top level), pointing at
  /// [page] (0-based), or at none when it only groups others; [pagePoint]
  /// is the spot on the page, when the bookmark names one.
  const PdfOutlineEntry({required this.title, required this.level, this.page, this.pagePoint});

  /// What the bookmark says; empty when it has no title.
  final String title;

  /// 0 for a top-level bookmark, 1 for its children, and so on.
  final int level;

  /// 0-based page it leads to; null when it leads nowhere (a heading that
  /// only holds others).
  final int? page;

  /// The spot on [page] it leads to, in the page's PDF coordinates (origin
  /// bottom-left, before rotation and cropping); a coordinate the bookmark
  /// leaves out is NaN. Null when it names no spot (the top of the page).
  /// [PdfiumDocument.topOf] turns it into a place on the displayed page.
  final Offset? pagePoint;
}

/// A link on a page: a web address, or a page in this document.
class PdfLink {
  /// A link covering [rects], to [url] and/or [page]; [pagePoint] is the
  /// spot on the page, when the link names one.
  const PdfLink({required this.rects, this.url, this.page, this.pagePoint});

  /// The tappable areas, in page points from the top-left (rotation
  /// applied).
  final List<Rect> rects;

  /// The web address; null for a link to a page in this document.
  final String? url;

  /// 0-based target page; null for a web link, and for a link to a page the
  /// document doesn't have (then [url] is null too).
  final int? page;

  /// The spot on [page] it leads to, in the page's PDF coordinates (origin
  /// bottom-left, before rotation and cropping); a coordinate the link
  /// leaves out is NaN. Null when it names no spot (the top of the page).
  /// [PdfiumDocument.topOf] turns it into a place on the displayed page.
  final Offset? pagePoint;
}
