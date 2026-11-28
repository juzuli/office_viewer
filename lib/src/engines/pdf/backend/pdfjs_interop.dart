// The only file that talks to pdf.js. Web only (`dart:js_interop`); selected
// by the conditional import in `default_backend.dart`.

// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:ui_web' as ui_web;

import 'web_backend.dart';

/// The package asset directory pdf.js is served from. Declared in the
/// package's `pubspec.yaml` with `platforms: [web]`, so only web builds
/// contain it.
const String pdfJsAssetDirectory = 'packages/office_viewer/assets/web/pdfjs/';

/// pdf.js (version 6.5.438, Apache-2.0) through `dart:js_interop`.
///
/// The library is loaded lazily, as an ES module `<script>`, on the first PDF
/// open. If the host page already provides `globalThis.pdfjsLib` that one is
/// used. A blocked or missing asset (a strict CSP, a bad base href) fails with
/// [PdfJsFailure.unavailable] naming the asset URL.
final class JsPdfJsBridge implements PdfJsBridge {
  JsPdfJsBridge({String? baseUrl}) : _baseUrl = baseUrl;

  String? _baseUrl;
  Future<JSObject>? _lib;

  /// `https://host/app/assets/packages/office_viewer/assets/web/pdfjs/`.
  String get baseUrl {
    return _baseUrl ??= Uri.base
        .resolve(ui_web.assetManager.getAssetUrl(pdfJsAssetDirectory))
        .toString();
  }

  @override
  Future<void> ensureLoaded() => _library();

  Future<JSObject> _library() {
    final cached = _lib;
    if (cached != null) return cached;
    final fresh = _load();
    _lib = fresh;
    // A failure is not cached: the host may fix the page and retry.
    fresh.then<void>((_) {}, onError: (Object _) => _lib = null);
    return fresh;
  }

  Future<JSObject> _load() async {
    var lib = _existingLib();
    if (lib == null) {
      final url = '${baseUrl}pdf.min.mjs';
      await _loadModuleScript(url);
      lib = _existingLib();
      if (lib == null) {
        throw PdfJsException(
          PdfJsFailure.unavailable,
          'pdf.js loaded from $url but did not define pdfjsLib.',
        );
      }
    }
    final workerUrl = '${baseUrl}pdf.worker.min.mjs';
    final options = lib['GlobalWorkerOptions'];
    if (options.isA<JSObject>()) {
      final o = options as JSObject;
      final current = o['workerSrc'];
      if (current == null ||
          current.isA<JSString>() && (current as JSString).toDart.isEmpty) {
        o['workerSrc'] = workerUrl.toJS;
      }
    }
    return lib;
  }

  static JSObject? _existingLib() {
    final lib = globalContext['pdfjsLib'];
    return lib != null && lib.isA<JSObject>() ? lib as JSObject : null;
  }

  Future<void> _loadModuleScript(String url) {
    final completer = Completer<void>();
    try {
      final document = globalContext['document']! as JSObject;
      final script = document.callMethod<JSObject>(
        'createElement'.toJS,
        'script'.toJS,
      );
      script['type'] = 'module'.toJS;
      script['src'] = url.toJS;
      script['onload'] = ((JSAny? _) {
        if (!completer.isCompleted) completer.complete();
      }).toJS;
      script['onerror'] = ((JSAny? _) {
        if (!completer.isCompleted) {
          completer.completeError(
            PdfJsException(
              PdfJsFailure.unavailable,
              'Could not load pdf.js from $url. Check that the '
              'office_viewer web assets are served and that the Content '
              'Security Policy allows module scripts from this origin.',
            ),
          );
        }
      }).toJS;
      (document['head']! as JSObject).callMethod<JSAny?>(
        'appendChild'.toJS,
        script,
      );
    } catch (e) {
      if (!completer.isCompleted) {
        completer.completeError(
          PdfJsException(
            PdfJsFailure.unavailable,
            'Could not load pdf.js from $url: $e',
          ),
        );
      }
    }
    return completer.future;
  }

  @override
  Future<PdfJsDocument> open(Uint8List bytes, {String? password}) async {
    final lib = await _library();
    final params = JSObject();
    // pdf.js takes ownership of (and detaches) the buffer it is given.
    params['data'] = Uint8List.fromList(bytes).toJS;
    if (password != null) params['password'] = password.toJS;
    params['cMapUrl'] = '${baseUrl}cmaps/'.toJS;
    params['cMapPacked'] = true.toJS;
    params['standardFontDataUrl'] = '${baseUrl}standard_fonts/'.toJS;
    params['wasmUrl'] = '${baseUrl}wasm/'.toJS;
    params['iccUrl'] = '${baseUrl}iccs/'.toJS;
    params['isEvalSupported'] = false.toJS;
    params['enableXfa'] = false.toJS;
    final JSObject task;
    try {
      task = lib.callMethod<JSObject>('getDocument'.toJS, params);
    } catch (e) {
      throw _classify(e);
    }
    try {
      final doc = await (task['promise']! as JSPromise<JSObject>).toDart;
      return _JsDocument(doc);
    } catch (e) {
      try {
        task.callMethod<JSAny?>('destroy'.toJS);
      } catch (_) {
        // Already gone.
      }
      throw _classify(e);
    }
  }
}

final class _JsDocument implements PdfJsDocument {
  _JsDocument(this._doc)
    : pageCount = (_doc['numPages']! as JSNumber).toDartInt;

  final JSObject _doc;

  @override
  final int pageCount;

  final Map<int, Future<JSObject>> _pages = {};

  Future<JSObject> _page(int index) => _pages.putIfAbsent(index, () async {
    try {
      return await _doc
          .callMethod<JSPromise<JSObject>>('getPage'.toJS, (index + 1).toJS)
          .toDart;
    } catch (e) {
      _pages.remove(index);
      throw _classify(e);
    }
  });

  @override
  Future<PdfJsPageInfo> pageInfo(int index) async {
    final page = await _page(index);
    try {
      final params = JSObject()..['scale'] = 1.toJS;
      final viewport = page.callMethod<JSObject>('getViewport'.toJS, params);
      final width = (viewport['width']! as JSNumber).toDartDouble;
      final height = (viewport['height']! as JSNumber).toDartDouble;
      final rotate = page['rotate'];
      final rotation = rotate != null && rotate.isA<JSNumber>()
          ? (rotate as JSNumber).toDartInt
          : 0;
      return PdfJsPageInfo(
        size: ui.Size(width, height),
        rotation: ((rotation % 360) + 360) % 360,
      );
    } catch (e) {
      throw _classify(e);
    }
  }

  @override
  PdfJsRender render(int index, ui.Rect region, double scale) =>
      _JsRender(this, index, region, scale);

  @override
  Future<void> trim() async {
    try {
      await _doc.callMethod<JSPromise<JSAny?>>('cleanup'.toJS).toDart;
    } catch (_) {
      // Best effort.
    }
  }

  @override
  Future<void> destroy() async {
    try {
      await _doc.callMethod<JSPromise<JSAny?>>('destroy'.toJS).toDart;
    } catch (e) {
      throw _classify(e);
    }
  }
}

final class _JsRender implements PdfJsRender {
  _JsRender(this._document, this._index, this._region, this._scale) {
    _image = _run();
    // A cancelled request nobody awaits any more must not surface.
    _image.ignore();
  }

  final _JsDocument _document;
  final int _index;
  final ui.Rect _region;
  final double _scale;

  late final Future<ui.Image> _image;
  JSObject? _task;
  bool _cancelled = false;

  @override
  Future<ui.Image> get image => _image;

  @override
  void cancel() {
    _cancelled = true;
    final task = _task;
    if (task == null) return;
    try {
      task.callMethod<JSAny?>('cancel'.toJS);
    } catch (_) {
      // Finished already.
    }
  }

  Future<ui.Image> _run() async {
    final width = (_region.width * _scale).ceil();
    final height = (_region.height * _scale).ceil();
    final page = await _document._page(_index);
    if (_cancelled) {
      throw const PdfJsException(
        PdfJsFailure.cancelled,
        'The request was cancelled.',
      );
    }
    final document = globalContext['document']! as JSObject;
    final canvas = document.callMethod<JSObject>(
      'createElement'.toJS,
      'canvas'.toJS,
    );
    JSObject? bitmap;
    try {
      canvas['width'] = width.toJS;
      canvas['height'] = height.toJS;

      final viewportParams = JSObject()..['scale'] = _scale.toJS;
      final viewport = page.callMethod<JSObject>(
        'getViewport'.toJS,
        viewportParams,
      );
      final params = JSObject()
        ..['canvas'] = canvas
        ..['viewport'] = viewport
        ..['intent'] = 'display'.toJS
        ..['background'] = 'rgb(255,255,255)'.toJS
        ..['transform'] = <JSAny?>[
          1.toJS,
          0.toJS,
          0.toJS,
          1.toJS,
          (-_region.left * _scale).toJS,
          (-_region.top * _scale).toJS,
        ].toJS;
      final task = page.callMethod<JSObject>('render'.toJS, params);
      _task = task;
      if (_cancelled) task.callMethod<JSAny?>('cancel'.toJS);
      await (task['promise']! as JSPromise<JSAny?>).toDart;

      bitmap = await globalContext
          .callMethod<JSPromise<JSObject>>(
            'createImageBitmap'.toJS,
            canvas,
            (JSObject()..['premultiplyAlpha'] = 'premultiply'.toJS),
          )
          .toDart;
      // The engine takes ownership of the bitmap.
      final image = await ui_web.createImageFromImageBitmap(bitmap);
      bitmap = null;
      return image;
    } catch (e) {
      if (bitmap != null) {
        try {
          bitmap.callMethod<JSAny?>('close'.toJS);
        } catch (_) {
          // Already consumed.
        }
      }
      throw _classify(e);
    } finally {
      // Release the canvas backing store now rather than at the next GC.
      try {
        canvas['width'] = 0.toJS;
        canvas['height'] = 0.toJS;
      } catch (_) {
        // Nothing to release.
      }
    }
  }
}

/// Maps a pdf.js (or browser) error to a [PdfJsException].
PdfJsException _classify(Object error) {
  if (error is PdfJsException) return error;
  String? name;
  String? message;
  int? code;
  try {
    final js = error as JSObject;
    final n = js['name'];
    if (n != null && n.isA<JSString>()) name = (n as JSString).toDart;
    final m = js['message'];
    if (m != null && m.isA<JSString>()) message = (m as JSString).toDart;
    final c = js['code'];
    if (c != null && c.isA<JSNumber>()) code = (c as JSNumber).toDartInt;
  } catch (_) {
    // Not a JS object: fall back to its text.
  }
  final text = message ?? error.toString();
  switch (name) {
    case 'PasswordException':
      return PdfJsException(
        code == 2
            ? PdfJsFailure.incorrectPassword
            : PdfJsFailure.passwordRequired,
        text,
      );
    case 'InvalidPDFException':
    case 'FormatError':
    case 'MissingPDFException':
      return PdfJsException(PdfJsFailure.invalidPdf, text);
    case 'RenderingCancelledException':
      return PdfJsException(PdfJsFailure.cancelled, text);
    case 'AbortException':
      return PdfJsException(PdfJsFailure.destroyed, text);
  }
  final lower = text.toLowerCase();
  if (lower.contains('destroyed') || lower.contains('terminated')) {
    return PdfJsException(PdfJsFailure.destroyed, text);
  }
  if (name == 'RangeError' ||
      lower.contains('memory') ||
      lower.contains('allocation') ||
      lower.contains('too large')) {
    return PdfJsException(PdfJsFailure.outOfMemory, text);
  }
  return PdfJsException(PdfJsFailure.other, text);
}
