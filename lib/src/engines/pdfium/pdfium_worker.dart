import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'pdfium_bindings.g.dart';

/// The PDFium worker isolate: the only place PDFium is called (it isn't
/// thread-safe).
///
/// Requests arrive as `[id, op, priority, ...args]` and are queued by
/// priority (lower first), then arrival. Between two tasks the isolate goes
/// back to its event loop, so a request that arrives meanwhile - or a
/// cancel - is seen before the next task starts. Replies are
/// `[id, result]` or `[id, null, errorCode, message]`.
void pdfiumWorkerMain(SendPort replies) => runPdfiumWorker(replies, FPDF_InitLibrary);

/// The worker loop, with [init] standing for `FPDF_InitLibrary` (tests pass
/// one that fails).
///
/// The request port is sent before [init] runs, and a failing [init] (the
/// usual cause: libpdfium missing or unloadable, which throws on the first
/// call into it) doesn't end the isolate: every request is then answered
/// with an `engine` error, so callers fail at once instead of waiting on a
/// worker that will never reply.
void runPdfiumWorker(SendPort replies, void Function() init) {
  final requests = ReceivePort();
  replies.send(requests.sendPort);
  String? initError;
  try {
    init();
  } catch (e) {
    initError = 'PDFium could not be loaded: $e';
  }
  final worker = _Worker(replies, initError);
  requests.listen((message) => worker.receive(message as List<Object?>));
}

/// Operation names shared with the main-isolate side.
abstract final class PdfiumOp {
  /// Opens a document from a path or transferred bytes; replies with its id
  /// and page sizes.
  static const open = 'open';

  /// Closes a document, dropping its queued requests first.
  static const close = 'close';

  /// Renders a region of a page to RGBA pixels.
  static const render = 'render';

  /// Reads a page's text and character boxes.
  static const text = 'text';

  /// Finds a query's matches on a page.
  static const search = 'search';

  /// Lists a page's links.
  static const links = 'links';

  /// Reads the document's bookmarks (its table of contents).
  static const outline = 'outline';

  /// Turns a destination's point (PDF coordinates) into how far down the
  /// displayed page it is.
  static const top = 'top';

  /// Turns every page by quarter turns clockwise; answers the new page sizes.
  static const rotate = 'rotate';

  /// Drops a queued request by id.
  static const cancel = 'cancel';
}

class _Task {
  _Task(this.id, this.op, this.priority, this.args, this.order);

  final int id;
  final String op;
  final int priority;
  final List<Object?> args;
  final int order;
}

/// What mapping a page's PDF coordinates to the displayed page needs.
class _PageGeometry {
  _PageGeometry(this.rotation, this.left, this.top, this.right, this.bottom);

  /// Quarter turns clockwise (`/Rotate` / 90).
  final int rotation;

  /// The crop box in PDF coordinates (origin bottom-left).
  final double left;
  final double top;
  final double right;
  final double bottom;

  /// PDF coordinates -> displayed page coordinates (origin top-left).
  (double, double) toDisplay(double x, double y) {
    final u = x - left;
    final v = top - y;
    final w0 = right - left;
    final h0 = top - bottom;
    return switch (rotation & 3) {
      1 => (h0 - v, u),
      2 => (w0 - u, h0 - v),
      3 => (v, w0 - u),
      _ => (u, v),
    };
  }

  /// A PDF-coordinate rectangle on the displayed page, as
  /// `[left, top, right, bottom]`.
  List<double> rectToDisplay(double l, double t, double r, double b) {
    final (x1, y1) = toDisplay(l, t);
    final (x2, y2) = toDisplay(r, b);
    return [math.min(x1, x2), math.min(y1, y2), math.max(x1, x2), math.max(y1, y2)];
  }

  /// How far down the displayed page the point ([x], [y]) is (PDF
  /// coordinates; either may be NaN, left out by the destination). Null when
  /// the coordinate that runs down the displayed page is the one left out.
  double? topOf(double x, double y) {
    // Turned a quarter, the page's x runs down the screen.
    final down = rotation.isOdd ? x : y;
    if (down.isNaN) return null;
    final (_, displayTop) = toDisplay(x.isNaN ? left : x, y.isNaN ? top : y);
    return displayTop;
  }
}

class _Document {
  _Document(this.handle, this.pageCount, this.buffer);

  final Pointer<fpdf_document_t__> handle;
  final int pageCount;

  /// Pages' geometry, read on first use.
  final _geometry = <int, _PageGeometry>{};

  /// The bytes of a document opened from memory, which PDFium reads from
  /// until it's closed.
  final Pointer<Uint8>? buffer;

  /// Recently used page and text-page handles (most recent last), so
  /// rendering a page's tiles or searching it doesn't reload it each time.
  final _pageCache = <int, Pointer<fpdf_page_t__>>{};
  final _textCache = <int, Pointer<fpdf_textpage_t__>>{};
  static const _cacheSize = 6;

  Pointer<fpdf_page_t__> page(int index) {
    final cached = _pageCache.remove(index);
    if (cached != null) return _pageCache[index] = cached;
    final page = FPDF_LoadPage(handle, index);
    if (page == nullptr) throw const _WorkerError('page', 'Page could not be loaded');
    _pageCache[index] = page;
    while (_pageCache.length > _cacheSize) {
      final oldest = _pageCache.keys.first;
      _closeText(oldest);
      FPDF_ClosePage(_pageCache.remove(oldest)!);
    }
    return page;
  }

  /// The page's rotation and crop box, for mapping text and link boxes to
  /// the displayed page.
  _PageGeometry geometry(int index) => _geometry[index] ??= using((arena) {
    final page = this.page(index);
    final rotation = FPDFPage_GetRotation(page) & 3;
    final box = arena<FS_RECTF>();
    final double left, top, right, bottom;
    if (FPDF_GetPageBoundingBox(page, box) != 0) {
      (left, top, right, bottom) = (box.ref.left, box.ref.top, box.ref.right, box.ref.bottom);
    } else {
      (left, top, right, bottom) = (0, FPDF_GetPageHeightF(page), FPDF_GetPageWidthF(page), 0);
    }
    return _PageGeometry(rotation, left, top, right, bottom);
  });

  Pointer<fpdf_textpage_t__> textPage(int index) {
    final cached = _textCache.remove(index);
    if (cached != null) return _textCache[index] = cached;
    final text = FPDFText_LoadPage(page(index));
    if (text == nullptr) throw const _WorkerError('page', 'Page text could not be loaded');
    _textCache[index] = text;
    return text;
  }

  void _closeText(int index) {
    final text = _textCache.remove(index);
    if (text != null) FPDFText_ClosePage(text);
  }

  /// Turns every page [quarterTurns] quarter turns clockwise, in memory only (the file is not touched).
  /// Cached pages and geometry are dropped, as both depend on the rotation.
  void rotate(int quarterTurns) {
    for (final text in _textCache.values) {
      FPDFText_ClosePage(text);
    }
    for (final page in _pageCache.values) {
      FPDF_ClosePage(page);
    }
    _textCache.clear();
    _pageCache.clear();
    _geometry.clear();
    for (var i = 0; i < pageCount; i++) {
      final page = FPDF_LoadPage(handle, i);
      if (page == nullptr) continue;
      FPDFPage_SetRotation(page, (FPDFPage_GetRotation(page) + quarterTurns) & 3);
      FPDF_ClosePage(page);
    }
  }

  void close() {
    for (final text in _textCache.values) {
      FPDFText_ClosePage(text);
    }
    for (final page in _pageCache.values) {
      FPDF_ClosePage(page);
    }
    _textCache.clear();
    _pageCache.clear();
    FPDF_CloseDocument(handle);
    if (buffer != null) malloc.free(buffer!);
  }
}

class _WorkerError implements Exception {
  const _WorkerError(this.code, this.message);
  final String code;
  final String message;
}

class _Worker {
  _Worker(this._replies, this._initError);

  final SendPort _replies;

  /// Why PDFium isn't usable; while set, requests fail without touching it.
  final String? _initError;
  final _queue = <_Task>[];
  final _documents = <int, _Document>{};
  var _nextDocument = 1;
  var _order = 0;
  var _scheduled = false;

  void receive(List<Object?> message) {
    final id = message[0]! as int;
    final op = message[1]! as String;
    if (op == PdfiumOp.cancel) {
      final target = message[3]! as int;
      _queue.removeWhere((task) => task.id == target);
      return;
    }
    if (_initError case final error?) {
      _replies.send([id, null, 'engine', error]);
      return;
    }
    var priority = message[2]! as int;
    if (op == PdfiumOp.close) {
      // Closing frees the document now rather than after every queued
      // request for it (a thumbnail strip can queue many): those are
      // answered as closed, and the close runs before anything else.
      final document = message[3];
      _queue.removeWhere((task) {
        if (task.op == PdfiumOp.open || task.args.first != document) return false;
        _replies.send([task.id, null, 'closed', 'Document is closed']);
        return true;
      });
      priority = -1;
    }
    _queue.add(_Task(id, op, priority, message.sublist(3), _order++));
    _schedule();
  }

  void _schedule() {
    if (_scheduled || _queue.isEmpty) return;
    _scheduled = true;
    // Back to the event loop first, so newer and higher-priority requests
    // (and cancels) are in the queue before the next task is picked.
    Timer.run(_runNext);
  }

  void _runNext() {
    _scheduled = false;
    if (_queue.isEmpty) return;
    var best = 0;
    for (var i = 1; i < _queue.length; i++) {
      final a = _queue[i];
      final b = _queue[best];
      if (a.priority < b.priority || (a.priority == b.priority && a.order < b.order)) best = i;
    }
    final task = _queue.removeAt(best);
    try {
      _replies.send([task.id, _run(task)]);
    } on _WorkerError catch (e) {
      _replies.send([task.id, null, e.code, e.message]);
    } catch (e) {
      _replies.send([task.id, null, 'internal', '$e']);
    }
    _schedule();
  }

  _Document _document(Object? id) => _documents[id] ?? (throw const _WorkerError('closed', 'Document is closed'));

  Object? _run(_Task task) {
    final args = task.args;
    return switch (task.op) {
      PdfiumOp.open => _open(args[0], args[1] as String?),
      PdfiumOp.close => _close(args[0]! as int),
      PdfiumOp.render => _render(
        _document(args[0]),
        args[1]! as int,
        fullWidth: args[2]! as int,
        fullHeight: args[3]! as int,
        x: args[4]! as int,
        y: args[5]! as int,
        width: args[6]! as int,
        height: args[7]! as int,
      ),
      PdfiumOp.text => _text(_document(args[0]), args[1]! as int),
      PdfiumOp.search => _search(_document(args[0]), args[1]! as int, args[2]! as String),
      PdfiumOp.links => _links(_document(args[0]), args[1]! as int),
      PdfiumOp.outline => _outline(_document(args[0])),
      PdfiumOp.top => _top(_document(args[0]), args[1]! as int, args[2]! as double, args[3]! as double),
      PdfiumOp.rotate => _rotate(_document(args[0]), args[1]! as int),
      _ => throw _WorkerError('internal', 'Unknown operation ${task.op}'),
    };
  }

  static final _encryptKey = Uint8List.fromList('/Encrypt'.codeUnits);

  /// Whether the PDF at a path (String) or in memory (Uint8List) names an
  /// `/Encrypt` dictionary. Only read after a failed open.
  static bool _declaresEncryption(Object? source) {
    try {
      final bytes = source is String ? File(source).readAsBytesSync() : source! as Uint8List;
      for (var i = 0; i + _encryptKey.length <= bytes.length; i++) {
        var match = true;
        for (var j = 0; j < _encryptKey.length; j++) {
          if (bytes[i + j] != _encryptKey[j]) {
            match = false;
            break;
          }
        }
        if (match) return true;
      }
    } catch (_) {
      // Unreadable: leave the error as PDFium reported it.
    }
    return false;
  }

  /// Opens a document from a path (String) or bytes (TransferableTypedData).
  /// The last-error code is read here, in the same call as the load:
  /// PDFium keeps it per thread.
  Object? _open(Object? source, String? password) {
    return using((arena) {
      final passwordPtr = password == null ? nullptr : password.toNativeUtf8(allocator: arena).cast<Char>();
      Pointer<fpdf_document_t__> handle;
      Pointer<Uint8>? buffer;
      Uint8List? memory;
      if (source is String) {
        handle = FPDF_LoadDocument(source.toNativeUtf8(allocator: arena).cast(), passwordPtr);
      } else {
        final bytes = memory = (source! as TransferableTypedData).materialize().asUint8List();
        // PDFium reads from this buffer for the document's whole life.
        buffer = malloc<Uint8>(bytes.length);
        buffer.asTypedList(bytes.length).setAll(0, bytes);
        handle = FPDF_LoadMemDocument64(buffer.cast(), bytes.length, passwordPtr);
      }
      if (handle == nullptr) {
        var error = FPDF_GetLastError();
        // On Windows PDFium keeps the error in the thread's Win32 last-error
        // slot, which the Dart runtime can reset before it is read here: a
        // password failure then comes back as 0 (success) or unknown. A file
        // that declares an /Encrypt dictionary and won't open is asking for a
        // (different) password.
        if ((error == FPDF_ERR_SUCCESS || error == FPDF_ERR_UNKNOWN) && _declaresEncryption(memory ?? source)) {
          error = FPDF_ERR_PASSWORD;
        }
        if (buffer != null) malloc.free(buffer);
        throw _WorkerError('open', '$error');
      }
      // Sizes without loading any page (it applies /Rotate), so a long
      // document opens at once; each page's full geometry is read when
      // first needed (see [_Document.geometry]).
      final count = FPDF_GetPageCount(handle);
      final sizes = Float64List(count * 2);
      final size = arena<FS_SIZEF>();
      for (var i = 0; i < count; i++) {
        final ok = FPDF_GetPageSizeByIndexF(handle, i, size) != 0;
        sizes[i * 2] = ok ? size.ref.width : 612;
        sizes[i * 2 + 1] = ok ? size.ref.height : 792;
      }
      final id = _nextDocument++;
      _documents[id] = _Document(handle, count, buffer);
      return [id, sizes];
    });
  }

  Object? _rotate(_Document document, int quarterTurns) {
    document.rotate(quarterTurns);
    return using((arena) {
      final sizes = Float64List(document.pageCount * 2);
      final size = arena<FS_SIZEF>();
      for (var i = 0; i < document.pageCount; i++) {
        final ok = FPDF_GetPageSizeByIndexF(document.handle, i, size) != 0;
        sizes[i * 2] = ok ? size.ref.width : 612;
        sizes[i * 2 + 1] = ok ? size.ref.height : 792;
      }
      return sizes;
    });
  }

  Object? _close(int id) {
    _documents.remove(id)?.close();
    return null;
  }

  /// Renders part of a page: the page drawn at [fullWidth] x [fullHeight]
  /// pixels, of which the [width] x [height] region at ([x], [y]) is
  /// returned as RGBA bytes on white.
  Object? _render(
    _Document document,
    int index, {
    required int fullWidth,
    required int fullHeight,
    required int x,
    required int y,
    required int width,
    required int height,
  }) {
    if (width <= 0 || height <= 0) throw const _WorkerError('render', 'Empty region');
    final page = document.page(index);
    final stride = width * 4;
    final buffer = malloc<Uint8>(stride * height);
    try {
      final bitmap = FPDFBitmap_CreateEx(width, height, FPDFBitmap_BGRA, buffer.cast(), stride);
      if (bitmap == nullptr) throw const _WorkerError('render', 'Bitmap could not be created');
      try {
        FPDFBitmap_FillRect(bitmap, 0, 0, width, height, 0xFFFFFFFF);
        // Rotation 0: PDFium applies the page's own /Rotate. Byte order
        // reversed: RGBA, which Flutter decodes everywhere.
        FPDF_RenderPageBitmap(bitmap, page, -x, -y, fullWidth, fullHeight, 0, FPDF_ANNOT | FPDF_REVERSE_BYTE_ORDER);
      } finally {
        FPDFBitmap_Destroy(bitmap);
      }
      return TransferableTypedData.fromList([buffer.asTypedList(stride * height)]);
    } finally {
      malloc.free(buffer);
    }
  }

  /// The page's text and character boxes (`[l, t, r, b]` per character,
  /// display coordinates).
  Object? _text(_Document document, int index) {
    final (text, boxes) = _readText(document, index);
    return [text, boxes, document.geometry(index).rotation.isOdd];
  }

  (String, Float32List) _readText(_Document document, int index) {
    final textPage = document.textPage(index);
    final geometry = document.geometry(index);
    final count = math.max(0, FPDFText_CountChars(textPage));
    final units = Uint16List(count);
    final boxes = Float32List(count * 4);
    using((arena) {
      final l = arena<Double>();
      final r = arena<Double>();
      final b = arena<Double>();
      final t = arena<Double>();
      for (var i = 0; i < count; i++) {
        final code = FPDFText_GetUnicode(textPage, i);
        units[i] = code > 0xFFFF ? 0xFFFD : code;
        if (FPDFText_GetCharBox(textPage, i, l, r, b, t) != 0) {
          final rect = geometry.rectToDisplay(l.value, t.value, r.value, b.value);
          boxes.setRange(i * 4, i * 4 + 4, rect);
        }
      }
    });
    return (String.fromCharCodes(units), boxes);
  }

  /// Every match of [query] on a page, ignoring case and line breaks:
  /// `[start, end, rects...]` per match, rects as `[l, t, r, b]` merged per
  /// line.
  Object? _search(_Document document, int index, String query) {
    final (text, boxes) = _readText(document, index);
    final needle = _fold(query.replaceAll(RegExp(r'\s+'), ' ').trim());
    if (needle.isEmpty || text.isEmpty) return [text.isNotEmpty, <Object>[]];
    // Line breaks (PDFium's generated "\r\n") read as one space, so a
    // phrase that wraps still matches; [offsets] maps back to the text.
    final normalized = StringBuffer();
    final offsets = <int>[];
    for (var i = 0; i < text.length; i++) {
      final unit = text.codeUnitAt(i);
      if (unit == 0x0A && i > 0 && text.codeUnitAt(i - 1) == 0x0D) continue;
      normalized.writeCharCode(unit == 0x0D || unit == 0x0A ? 0x20 : unit);
      offsets.add(i);
    }
    offsets.add(text.length);
    final haystack = _fold(normalized.toString());
    final matches = <Object>[];
    var at = haystack.indexOf(needle);
    while (at != -1) {
      final start = offsets[at];
      final end = offsets[at + needle.length];
      matches.add([start, end, _lineRects(boxes, start, end, sideways: document.geometry(index).rotation.isOdd)]);
      at = haystack.indexOf(needle, at + needle.length);
    }
    return [true, matches];
  }

  /// The boxes of characters [start]-[end], merged into one rect per line.
  /// On a page turned [sideways] (90 or 270 degrees) lines run up or down
  /// the screen, so boxes on one line overlap horizontally, not vertically.
  static Float32List _lineRects(Float32List boxes, int start, int end, {required bool sideways}) {
    final rects = <double>[];
    for (var i = start; i < end; i++) {
      final l = boxes[i * 4], t = boxes[i * 4 + 1], r = boxes[i * 4 + 2], b = boxes[i * 4 + 3];
      if (r <= l && b <= t) continue;
      final last = rects.length - 4;
      final sameLine =
          last >= 0 && (sideways ? l < rects[last + 2] && r > rects[last] : t < rects[last + 3] && b > rects[last + 1]);
      if (sameLine) {
        rects[last] = math.min(rects[last], l);
        rects[last + 1] = math.min(rects[last + 1], t);
        rects[last + 2] = math.max(rects[last + 2], r);
        rects[last + 3] = math.max(rects[last + 3], b);
      } else {
        rects.addAll([l, t, r, b]);
      }
    }
    return Float32List.fromList(rects);
  }

  /// Link annotations, plus web addresses written as text: `[url or null,
  /// page or -1, rects, point or null]` per link (see [_pointOf]).
  Object? _links(_Document document, int index) {
    final page = document.page(index);
    final geometry = document.geometry(index);
    final links = <Object>[];
    using((arena) {
      final position = arena<Int>()..value = 0;
      final link = arena<Pointer<fpdf_link_t__>>();
      final rect = arena<FS_RECTF>();
      while (FPDFLink_Enumerate(page, position, link) != 0) {
        if (FPDFLink_GetAnnotRect(link.value, rect) == 0) continue;
        String? url;
        var target = -1;
        final action = FPDFLink_GetAction(link.value);
        var destination = FPDFLink_GetDest(document.handle, link.value);
        if (action != nullptr) {
          switch (FPDFAction_GetType(action)) {
            case PDFACTION_URI:
              final length = FPDFAction_GetURIPath(document.handle, action, nullptr, 0);
              if (length > 1) {
                final buffer = arena<Uint8>(length);
                FPDFAction_GetURIPath(document.handle, action, buffer.cast(), length);
                url = decodePdfUri(buffer.asTypedList(length - 1));
              }
            case PDFACTION_GOTO:
              destination = FPDFAction_GetDest(document.handle, action);
          }
        }
        if (destination != nullptr) target = FPDFDest_GetDestPageIndex(document.handle, destination);
        if (url == null && target < 0) continue;
        final r = rect.ref;
        links.add([
          url,
          target,
          Float32List.fromList(geometry.rectToDisplay(r.left, r.top, r.right, r.bottom)),
          destination == nullptr ? null : _pointOf(destination, arena),
        ]);
      }
      final webLinks = FPDFLink_LoadWebLinks(document.textPage(index));
      if (webLinks != nullptr) {
        try {
          final left = arena<Double>(), top = arena<Double>(), right = arena<Double>(), bottom = arena<Double>();
          for (var i = 0; i < FPDFLink_CountWebLinks(webLinks); i++) {
            final length = FPDFLink_GetURL(webLinks, i, nullptr, 0);
            if (length <= 1) continue;
            final buffer = arena<UnsignedShort>(length);
            FPDFLink_GetURL(webLinks, i, buffer, length);
            final url = String.fromCharCodes(buffer.cast<Uint16>().asTypedList(length - 1));
            final rects = <double>[];
            for (var j = 0; j < FPDFLink_CountRects(webLinks, i); j++) {
              if (FPDFLink_GetRect(webLinks, i, j, left, top, right, bottom) != 0) {
                rects.addAll(geometry.rectToDisplay(left.value, top.value, right.value, bottom.value));
              }
            }
            if (rects.isNotEmpty) links.add([url, -1, Float32List.fromList(rects)]);
          }
        } finally {
          FPDFLink_CloseWebLinks(webLinks);
        }
      }
    });
    return links;
  }

  /// The most bookmarks read, and the deepest nesting followed: a hostile file
  /// must not make an endless list or an endless recursion.
  static const _maxOutlineEntries = 5000;
  static const _maxOutlineDepth = 16;

  /// The document's bookmarks, depth first: `[title, level, page or -1,
  /// point or null]` each (see [_pointOf]).
  Object? _outline(_Document document) {
    final entries = <Object>[];
    final seen = <int>{};
    using((arena) {
      String titleOf(Pointer<fpdf_bookmark_t__> bookmark) {
        final length = FPDFBookmark_GetTitle(bookmark, nullptr, 0);
        // Bytes of UTF-16 including the terminator.
        if (length <= 2) return '';
        final buffer = arena<Uint8>(length);
        FPDFBookmark_GetTitle(bookmark, buffer.cast(), length);
        return String.fromCharCodes(buffer.cast<Uint16>().asTypedList(length ~/ 2 - 1));
      }

      Pointer<fpdf_dest_t__> destinationOf(Pointer<fpdf_bookmark_t__> bookmark) {
        final destination = FPDFBookmark_GetDest(document.handle, bookmark);
        if (destination != nullptr) return destination;
        final action = FPDFBookmark_GetAction(bookmark);
        if (action != nullptr && FPDFAction_GetType(action) == PDFACTION_GOTO) {
          return FPDFAction_GetDest(document.handle, action);
        }
        return nullptr;
      }

      void walk(Pointer<fpdf_bookmark_t__> first, int level) {
        var bookmark = first;
        while (bookmark != nullptr && entries.length < _maxOutlineEntries) {
          // A bookmark seen twice means the tree loops.
          if (!seen.add(bookmark.address)) return;
          final destination = destinationOf(bookmark);
          entries.add([
            titleOf(bookmark),
            level,
            destination == nullptr ? -1 : FPDFDest_GetDestPageIndex(document.handle, destination),
            destination == nullptr ? null : _pointOf(destination, arena),
          ]);
          if (level < _maxOutlineDepth) walk(FPDFBookmark_GetFirstChild(document.handle, bookmark), level + 1);
          bookmark = FPDFBookmark_GetNextSibling(document.handle, bookmark);
        }
      }

      walk(FPDFBookmark_GetFirstChild(document.handle, nullptr), 0);
    });
    return entries;
  }

  /// The spot an `/XYZ` destination names on its page, as `[x, y]` in PDF
  /// coordinates (NaN for one it leaves out); null when it names neither
  /// (another kind of destination, or `/XYZ` with both left out). Turned
  /// into a place on the displayed page only when followed ([_top]): that
  /// needs the target page loaded, too costly for a whole outline.
  static Float32List? _pointOf(Pointer<fpdf_dest_t__> destination, Arena arena) {
    final hasX = arena<Int>(), hasY = arena<Int>(), hasZoom = arena<Int>();
    final x = arena<Float>(), y = arena<Float>(), zoom = arena<Float>();
    if (FPDFDest_GetLocationInPage(destination, hasX, hasY, hasZoom, x, y, zoom) == 0) return null;
    if (hasX.value == 0 && hasY.value == 0) return null;
    return Float32List.fromList([hasX.value != 0 ? x.value : double.nan, hasY.value != 0 ? y.value : double.nan]);
  }

  /// How far down displayed page [index] the point ([x], [y]) from
  /// [_pointOf] is, or null when it doesn't say.
  Object? _top(_Document document, int index, double x, double y) => document.geometry(index).topOf(x, y);

  /// Lower case one UTF-16 unit at a time, so offsets stay put.
  static String _fold(String text) {
    final lower = text.toLowerCase();
    if (lower.length == text.length) return lower;
    final out = StringBuffer();
    for (final unit in text.codeUnits) {
      final folded = String.fromCharCode(unit).toLowerCase();
      out.write(folded.length == 1 ? folded : String.fromCharCode(unit));
    }
    return out.toString();
  }
}

/// A link annotation's address from its raw bytes. PDF says ASCII (7-bit),
/// but files put UTF-8 there, so it is read as UTF-8; bytes that aren't
/// valid UTF-8 are read one character per byte (Latin-1), as before.
String decodePdfUri(List<int> bytes) {
  try {
    return utf8.decode(bytes);
  } on FormatException {
    return latin1.decode(bytes);
  }
}
