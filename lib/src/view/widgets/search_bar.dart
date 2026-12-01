import 'dart:async';

// Flutter 3.50 deprecates this import in favour of the separate material_ui
// package. Widgets built on material_ui do not work in apps that still use
// package:flutter/material.dart, so the package keeps this import; apps on
// material_ui use MaterialUiCompatibilityBridge (README, "Material apps").
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../controller/document_controller.dart';
import '../../controller/search_controller.dart';
import '../strings.dart';

/// A ready-made search field for an [OfficeDocumentController]: type to
/// search (debounced), Enter / Shift+Enter or the arrows step through the
/// hits, Escape closes. It shows "3 of 12", "No results" or a progress
/// indicator while hits are still arriving.
///
/// Optional: the controller's `search` ([OfficeSearchController]) is the whole
/// API, so hosts can build their own bar instead.
///
/// ```dart
/// OfficeSearchBar(controller: controller, onClose: () => setState(() => _find = false))
/// ```
class OfficeSearchBar extends StatefulWidget {
  const OfficeSearchBar({
    super.key,
    required this.controller,
    this.onClose,
    this.autofocus = true,
    this.strings = const OfficeViewerStrings(),
    this.debounce = const Duration(milliseconds: 250),
    this.focusNode,
  });

  final OfficeDocumentController controller;

  /// The close button or Escape was pressed. The search is cleared first.
  final VoidCallback? onClose;
  final bool autofocus;
  final OfficeViewerStrings strings;

  /// How long typing must pause before the search starts.
  final Duration debounce;

  final FocusNode? focusNode;

  @override
  State<OfficeSearchBar> createState() => _OfficeSearchBarState();
}

class _OfficeSearchBarState extends State<OfficeSearchBar> {
  final TextEditingController _text = TextEditingController();
  FocusNode? _ownFocus;
  Timer? _debounce;
  bool _caseSensitive = false;

  OfficeSearchController get _search => widget.controller.search;

  FocusNode get _focus => widget.focusNode ?? (_ownFocus ??= FocusNode());

  @override
  void initState() {
    super.initState();
    _text.text = _search.query?.text ?? '';
    _caseSensitive = _search.query?.caseSensitive ?? false;
    if (widget.autofocus) {
      // `TextField.autofocus` only applies when nothing else in the focus
      // scope is focused; the document view (or the button that opened this
      // bar) usually is, so typing went nowhere. Ask for focus explicitly.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focus.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _text.dispose();
    _ownFocus?.dispose();
    super.dispose();
  }

  void _changed(String value) {
    _debounce?.cancel();
    _debounce = Timer(widget.debounce, _run);
  }

  void _run() {
    final value = _text.text;
    if (value.isEmpty) {
      _search.clear();
    } else {
      unawaited(_search.start(value, caseSensitive: _caseSensitive));
    }
  }

  void _close() {
    _debounce?.cancel();
    _search.clear();
    widget.onClose?.call();
  }

  void _step(bool forward) {
    // A pending edit is applied first so Enter searches what was typed.
    if (_debounce?.isActive ?? false) {
      _debounce!.cancel();
      _run();
      return;
    }
    if (_search.hitCount == 0 &&
        _text.text.isNotEmpty &&
        !_search.isSearching) {
      _run();
      return;
    }
    forward ? _search.next() : _search.previous();
  }

  @override
  Widget build(BuildContext context) {
    final strings = widget.strings;
    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.escape): _CloseIntent(),
        SingleActivator(LogicalKeyboardKey.enter, shift: true):
            _PreviousIntent(),
      },
      child: Actions(
        actions: {
          _CloseIntent: CallbackAction<_CloseIntent>(
            onInvoke: (_) {
              _close();
              return null;
            },
          ),
          _PreviousIntent: CallbackAction<_PreviousIntent>(
            onInvoke: (_) {
              _step(false);
              return null;
            },
          ),
        },
        child: Material(
          type: MaterialType.transparency,
          child: ListenableBuilder(
            listenable: _search,
            builder: (context, _) {
              final theme = Theme.of(context);
              final String status;
              if (!_search.hasQuery) {
                status = '';
              } else if (!_search.isSupported) {
                status = strings.searchNoResults;
              } else if (_search.hitCount == 0) {
                status = _search.isSearching ? '' : strings.searchNoResults;
              } else {
                final total = _search.isTruncated
                    ? '${_search.hitCount}+'
                    : '${_search.hitCount}';
                status = _search.isTruncated
                    ? '${_search.currentIndex + 1} of $total'
                    : strings.searchCount(
                        _search.currentIndex + 1,
                        _search.hitCount,
                      );
              }
              return Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('office-search-field'),
                      controller: _text,
                      focusNode: _focus,
                      autofocus: widget.autofocus,
                      textInputAction: TextInputAction.search,
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: strings.search,
                        prefixIcon: const Icon(Icons.search),
                        suffix: _search.isSearching || status.isNotEmpty
                            ? Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (_search.isSearching)
                                    const Padding(
                                      padding: EdgeInsets.only(right: 6),
                                      child: SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      ),
                                    ),
                                  if (status.isNotEmpty)
                                    Text(
                                      status,
                                      key: const ValueKey(
                                        'office-search-status',
                                      ),
                                      style: theme.textTheme.bodySmall,
                                    ),
                                ],
                              )
                            : null,
                        border: InputBorder.none,
                      ),
                      onChanged: _changed,
                      onSubmitted: (_) {
                        _step(true);
                      },
                    ),
                  ),
                  IconButton(
                    tooltip: 'Aa',
                    visualDensity: VisualDensity.compact,
                    constraints: _compact,
                    padding: EdgeInsets.zero,
                    isSelected: _caseSensitive,
                    icon: const Icon(Icons.text_fields),
                    onPressed: () {
                      setState(() => _caseSensitive = !_caseSensitive);
                      _run();
                    },
                  ),
                  IconButton(
                    key: const ValueKey('office-search-previous'),
                    visualDensity: VisualDensity.compact,
                    constraints: _compact,
                    padding: EdgeInsets.zero,
                    tooltip: strings.searchPrevious,
                    icon: const Icon(Icons.keyboard_arrow_up),
                    onPressed: _search.hitCount == 0 ? null : _search.previous,
                  ),
                  IconButton(
                    key: const ValueKey('office-search-next'),
                    visualDensity: VisualDensity.compact,
                    constraints: _compact,
                    padding: EdgeInsets.zero,
                    tooltip: strings.searchNext,
                    icon: const Icon(Icons.keyboard_arrow_down),
                    onPressed: _search.hitCount == 0 ? null : _search.next,
                  ),
                  IconButton(
                    key: const ValueKey('office-search-close'),
                    visualDensity: VisualDensity.compact,
                    constraints: _compact,
                    padding: EdgeInsets.zero,
                    tooltip: strings.searchClose,
                    icon: const Icon(Icons.close),
                    onPressed: _close,
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

const BoxConstraints _compact = BoxConstraints.tightFor(width: 36, height: 36);

class _CloseIntent extends Intent {
  const _CloseIntent();
}

class _PreviousIntent extends Intent {
  const _PreviousIntent();
}
