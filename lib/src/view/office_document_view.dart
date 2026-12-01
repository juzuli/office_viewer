import 'dart:async';

import 'package:flutter/gestures.dart' show PointerHoverEvent;
// Flutter 3.50 deprecates this import in favour of the separate material_ui
// package. Widgets built on material_ui do not work in apps that still use
// package:flutter/material.dart, so the package keeps this import; apps on
// material_ui use MaterialUiCompatibilityBridge (README, "Material apps").
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import '../api/handle.dart';
import '../api/links.dart';
import '../controller/document_controller.dart';
import '../controller/load_status.dart';
import '../errors.dart';
import 'overlays/highlight_layer.dart';
import 'overlays/link_layer.dart';
import 'overlays/part_overlay_layer.dart';
import 'overlays/selection_interaction.dart';
import 'overlays/selection_layer.dart';
import 'part_decoration.dart';
import 'semantics/document_semantics.dart';
import 'strings.dart';
import 'tiles/tile_layer.dart';
import 'tiles/tile_pipeline.dart';
import 'view_options.dart';
import 'viewport/gestures.dart';
import 'viewport/keyboard.dart';
import 'viewport/pointer_signals.dart';
import 'viewport/scrollbars.dart';
import 'viewport/viewport_controller.dart';
import 'widgets/default_states.dart';
import 'widgets/password_prompt.dart';

export 'overlays/part_overlay_layer.dart'
    show OfficePartOverlayBuilder, OfficePartPlaceholderBuilder;
export 'overlays/selection_layer.dart' show OfficeSelectionHandleBuilder;

/// Shows the document of an [OfficeDocumentController]: one custom viewport
/// that pans, pinch-zooms and pages through every part kind.
///
/// * Pages scroll continuously, slides page one at a time, sheets show one at
///   a time (see [OfficeViewOptions]). Zoom is anchored under your fingers,
///   the content is never blank while tiles render, and memory stays bounded.
/// * Loading, error (with retry) and password states have defaults; replace
///   them with the builders.
/// * [partDecoration] styles the paper, [partOverlayBuilder] adds your own
///   widgets over each part and [partPlaceholderBuilder] fills the slot of a
///   page a progressive document has not delivered yet.
///
/// Options live on `controller.viewOptions`; zoom and navigation are driven
/// through the controller:
///
/// ```dart
/// OfficeDocumentView(controller: controller);
/// controller.zoomIn();
/// controller.goToPart(3);
/// ```
///
/// Exactly one view may be attached to a controller.
class OfficeDocumentView extends StatefulWidget {
  const OfficeDocumentView({
    super.key,
    required this.controller,
    this.panEnabled,
    this.zoomEnabled,
    this.idleBuilder,
    this.loadingBuilder,
    this.errorBuilder,
    this.passwordBuilder,
    this.partDecoration = const OfficePartDecoration(),
    this.partOverlayBuilder,
    this.partPlaceholderBuilder,
    this.onLinkTap,
    this.onExternalLink,
    this.onTap,
    this.onFindRequested,
    this.onCopied,
    this.selectionControls,
    this.selectionHandleBuilder,
    this.focusNode,
    this.autofocus = false,
    this.backgroundColor,
    this.strings = const OfficeViewerStrings(),
  });

  final OfficeDocumentController controller;

  /// Optional override for [OfficeViewOptions.panEnabled]. Null: the
  /// controller's options.
  final bool? panEnabled;

  /// Optional override for [OfficeViewOptions.zoomEnabled].
  final bool? zoomEnabled;

  /// Shown while nothing is loaded. Default: nothing.
  final WidgetBuilder? idleBuilder;

  /// Shown while a document opens. Default: a centred progress indicator.
  final WidgetBuilder? loadingBuilder;

  /// Shown when loading failed. `retry` opens the document again. Default:
  /// the error message with a "Try again" button.
  final Widget Function(
    BuildContext context,
    OfficeError error,
    VoidCallback retry,
  )?
  errorBuilder;

  /// Shown when the document needs a password; call `unlock` with it.
  /// Default: an inline password prompt that also handles wrong passwords.
  final Widget Function(
    BuildContext context,
    LoadPasswordNeeded needed,
    Future<void> Function(String password) unlock,
  )?
  passwordBuilder;

  /// Paper colour, shadow, border and spacing of the parts.
  final OfficePartDecoration partDecoration;

  /// Content drawn over each visible part (watermarks, annotations ...).
  final OfficePartOverlayBuilder? partOverlayBuilder;

  /// Content of the slot of a part that has not arrived yet.
  final OfficePartPlaceholderBuilder? partPlaceholderBuilder;

  /// Called when a link is tapped, before anything else happens. Return true
  /// to handle it yourself; false (or null callback) follows the link.
  final bool Function(PartLink link)? onLinkTap;

  /// Called with the target of a tapped external link. The viewer never opens
  /// addresses itself, and never passes `javascript:`, `file:` or `data:`.
  final ValueChanged<Uri>? onExternalLink;

  /// A tap that was not on a link.
  final VoidCallback? onTap;

  /// Ctrl/Cmd+F was pressed: show your search UI.
  final VoidCallback? onFindRequested;

  /// The selection was copied to the clipboard (toolbar or Ctrl/Cmd+C), with
  /// the copied text: a hook for "Copied" feedback. Not called when the
  /// document forbids copying.
  final ValueChanged<String>? onCopied;

  /// Look and size of the touch selection handles. Null: Cupertino on iOS and
  /// macOS, Material elsewhere.
  final TextSelectionControls? selectionControls;

  /// Replaces the drawing of the touch selection handles.
  final OfficeSelectionHandleBuilder? selectionHandleBuilder;

  final FocusNode? focusNode;
  final bool autofocus;

  /// The canvas colour behind the parts. Default: a light (or dark) grey.
  final Color? backgroundColor;

  /// The viewer's texts, for localisation.
  final OfficeViewerStrings strings;

  @override
  State<OfficeDocumentView> createState() => _OfficeDocumentViewState();
}

class _OfficeDocumentViewState extends State<OfficeDocumentView>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  late ViewportController _viewport;
  late DocumentSelectionInteraction _interaction;
  FocusNode? _ownedFocus;
  OfficeDocumentHandle? _handle;
  TilePipeline? _pipeline;
  DocumentLinks? _links;
  bool _wasFinal = true;
  OfficeViewOptions? _lastOptions;
  double _dpr = 1;
  final ValueNotifier<MouseCursor> _cursor = ValueNotifier(MouseCursor.defer);

  FocusNode get _focus =>
      widget.focusNode ??
      (_ownedFocus ??= FocusNode(debugLabel: 'OfficeDocumentView'));

  OfficeDocumentController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bind();
  }

  void _bind() {
    _viewport = ViewportController(owner: _controller, vsync: this);
    _interaction = DocumentSelectionInteraction(_viewport);
    _controller.attachViewport(_viewport);
    _controller.statusListenable.addListener(_onStatus);
    _controller.partsListenable.addListener(_onParts);
    _controller.addListener(_onController);
    _lastOptions = _controller.viewOptions;
  }

  void _unbind(OfficeDocumentController controller) {
    controller.statusListenable.removeListener(_onStatus);
    controller.partsListenable.removeListener(_onParts);
    controller.removeListener(_onController);
    // Detach first: the controller remembers where the reader was.
    controller.detachViewport(_viewport);
    _teardownDocument();
    _interaction.dispose();
    _viewport.dispose();
  }

  @override
  void didUpdateWidget(covariant OfficeDocumentView old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      _unbind(old.controller);
      _bind();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final dpr = MediaQuery.devicePixelRatioOf(context);
    if (dpr != _dpr) {
      _dpr = dpr;
      final p = _pipeline;
      if (p != null) {
        p.devicePixelRatio = dpr;
        p.refresh();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _unbind(_controller);
    _cursor.dispose();
    _ownedFocus?.dispose();
    super.dispose();
  }

  // --- memory ---------------------------------------------------------------

  @override
  void didHaveMemoryPressure() {
    _controller.renderCaches.trim();
    _handle?.trimMemory();
    _pipeline?.scheduler.clearFailures();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _controller.renderCaches.trim(aggressive: true);
      _handle?.trimMemory(aggressive: true);
    }
  }

  // --- document lifecycle ---------------------------------------------------

  void _onStatus() {
    final status = _controller.status;
    if (status is LoadReady && identical(status.handle, _handle)) return;
    _teardownDocument();
  }

  void _teardownDocument() {
    _pipeline?.dispose();
    _pipeline = null;
    _links?.dispose();
    _links = null;
    _handle = null;
    _viewport.reset();
  }

  void _onParts() {
    if (_pipeline != null) _viewport.syncParts();
    // A progressive document just became final: its links (bookmarks) resolve
    // now, so look them up again.
    final final_ = _controller.partsFinal;
    if (final_ && !_wasFinal) _links?.reset();
    _wasFinal = final_;
  }

  void _onController() {
    final options = _controller.viewOptions;
    if (options == _lastOptions) return;
    _lastOptions = options;
    _viewport.optionsChanged();
    if (mounted) setState(() {});
  }

  void _ensureDocument(OfficeDocumentHandle handle) {
    if (identical(handle, _handle) && _pipeline != null) return;
    _teardownDocument();
    _handle = handle;
    _pipeline = TilePipeline(
      handle: handle,
      viewport: _viewport,
      caches: _controller.renderCaches,
      devicePixelRatio: _dpr,
    );
    _links = DocumentLinks(_viewport);
    _wasFinal = _controller.partsFinal;
    _viewport.syncParts();
  }

  // --- interaction ------------------------------------------------------------

  Future<void> _onTapAt(Offset position) async {
    if (_viewport.options.keyboardEnabled) _focus.requestFocus();
    final links = _links;
    if (links != null && _viewport.options.linksEnabled) {
      final link = await links.linkAtAsync(position);
      if (link != null && mounted) {
        _activate(link);
        return;
      }
    }
    // A tap elsewhere dismisses a touch selection (a mouse click already
    // cleared or replaced it when the button went down).
    if (!_interaction.lastPointerWasMouse && _controller.selection != null) {
      _controller.clearSelection();
    }
    _interaction.hideToolbar();
    widget.onTap?.call();
  }

  // "Select all" (Ctrl/Cmd+A and the toolbar) selects the text of the current
  // page, slide or sheet; `controller.selectAll()` selects the whole document.
  Future<void> _selectAllInCurrentPart() =>
      _controller.selectAllInPart(_controller.currentPart);

  Future<void> _copy() async {
    final text = await _controller.selectedText();
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    widget.onCopied?.call(text);
  }

  void _activate(PartLink link) {
    if (widget.onLinkTap?.call(link) == true) return;
    switch (link.target) {
      case UriTarget(:final uri):
        if (DocumentLinks.isAllowed(uri)) {
          widget.onExternalLink?.call(uri);
        } else {
          debugPrint('office_viewer: blocked link scheme "${uri.scheme}"');
        }
      case PartTarget() || NamedTarget():
        unawaited(
          _controller.goToTarget(link.target).then((followed) {
            if (!followed) {
              debugPrint('office_viewer: link target ${link.target} not found');
            }
          }),
        );
    }
  }

  void _onHover(PointerHoverEvent event) {
    final link = _links?.linkAt(event.localPosition);
    if (link != null) {
      _cursor.value = SystemMouseCursors.click;
    } else if (_interaction.isOverText(event.localPosition)) {
      _cursor.value = SystemMouseCursors.text;
    } else {
      _cursor.value = MouseCursor.defer;
    }
  }

  // --- build ------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    _viewport.reduceMotion = MediaQuery.disableAnimationsOf(context);
    _viewport.setDecoration(widget.partDecoration);
    final dark = MediaQuery.platformBrightnessOf(context) == Brightness.dark;
    final background =
        widget.backgroundColor ??
        (dark ? const Color(0xFF2B2B2B) : const Color(0xFFE9ECEF));
    final controller = _controller;
    return ColoredBox(
      color: background,
      child: ListenableBuilder(
        listenable: controller.statusListenable,
        builder: (context, _) {
          switch (controller.status) {
            case LoadIdle():
              return widget.idleBuilder?.call(context) ??
                  const SizedBox.shrink();
            case LoadLoading():
              return widget.loadingBuilder?.call(context) ??
                  OfficeLoadingView(strings: widget.strings);
            case LoadFailed(:final error):
              final retry = controller.reload;
              return widget.errorBuilder?.call(context, error, retry) ??
                  OfficeErrorView(
                    error: error,
                    onRetry: retry,
                    strings: widget.strings,
                  );
            case LoadPasswordNeeded needed:
              return widget.passwordBuilder?.call(
                    context,
                    needed,
                    controller.unlock,
                  ) ??
                  OfficePasswordPrompt(
                    needed: needed,
                    onUnlock: controller.unlock,
                    onCancel: controller.cancelUnlock,
                    strings: widget.strings,
                  );
            case LoadReady(:final handle):
              return LayoutBuilder(
                builder: (context, constraints) {
                  _ensureDocument(handle);
                  _viewport.setViewSize(constraints.biggest);
                  return _surface(context);
                },
              );
          }
        },
      ),
    );
  }

  Widget _surface(BuildContext context) {
    final options = _controller.viewOptions;
    final pan = widget.panEnabled;
    final zoom = widget.zoomEnabled;
    if ((pan != null && pan != options.panEnabled) ||
        (zoom != null && zoom != options.zoomEnabled)) {
      // Widget-level overrides win over the controller's options.
      _viewport.optionOverrides = (pan: pan, zoom: zoom);
    } else {
      _viewport.optionOverrides = null;
    }
    final pipeline = _pipeline!;
    final stack = Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: TileLayer(
            viewport: _viewport,
            pipeline: pipeline,
            decoration: widget.partDecoration,
            devicePixelRatio: _dpr,
          ),
        ),
        HighlightLayer(viewport: _viewport, interaction: _interaction),
        if (widget.partOverlayBuilder != null ||
            widget.partPlaceholderBuilder != null)
          PartOverlayLayer(
            viewport: _viewport,
            overlayBuilder: widget.partOverlayBuilder,
            placeholderBuilder: widget.partPlaceholderBuilder,
          ),
        DocumentScrollbars(viewport: _viewport),
      ],
    );
    final core = DocumentSemantics(
      viewport: _viewport,
      strings: widget.strings,
      announce: options.announcePartChanges,
      child: DocumentKeyboard(
        viewport: _viewport,
        focusNode: _focus,
        autofocus: widget.autofocus,
        onCopy: options.selectionEnabled ? () => unawaited(_copy()) : null,
        onSelectAll: options.selectionEnabled
            ? () => unawaited(_selectAllInCurrentPart())
            : null,
        onFind: widget.onFindRequested,
        child: DocumentPointerSignals(
          viewport: _viewport,
          child: ValueListenableBuilder<MouseCursor>(
            valueListenable: _cursor,
            builder: (context, cursor, child) =>
                MouseRegion(cursor: cursor, onHover: _onHover, child: child),
            child: DocumentGestures(
              viewport: _viewport,
              doubleTapEnabled:
                  (zoom ?? options.zoomEnabled) && options.doubleTapZoomEnabled,
              onTap: (p) => unawaited(_onTapAt(p)),
              selection: options.selectionEnabled ? _interaction : null,
              child: stack,
            ),
          ),
        ),
      ),
    );
    // The handles and the toolbar sit outside the gesture detector, so
    // pressing a toolbar button is not held back by the double-tap window.
    return Stack(
      fit: StackFit.expand,
      children: [
        core,
        if (options.selectionEnabled)
          Positioned.fill(
            child: SelectionOverlayLayer(
              viewport: _viewport,
              interaction: _interaction,
              strings: widget.strings,
              controls: widget.selectionControls,
              handleBuilder: widget.selectionHandleBuilder,
              onCopy: () => unawaited(_copy()),
              onSelectAll: () => unawaited(_selectAllInCurrentPart()),
            ),
          ),
      ],
    );
  }
}
