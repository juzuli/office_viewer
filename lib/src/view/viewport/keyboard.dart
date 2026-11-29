import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../view_options.dart';
import 'document_layout.dart';
import 'viewport_controller.dart';

/// Keyboard navigation: arrows, PageUp/PageDown, Space, Home/End and
/// Ctrl/Cmd +, -, 0. Ctrl/Cmd+C, A and F call the hooks (selection and
/// search are completed by a later release).
class DocumentKeyboard extends StatelessWidget {
  const DocumentKeyboard({
    super.key,
    required this.viewport,
    required this.child,
    this.focusNode,
    this.autofocus = false,
    this.onCopy,
    this.onSelectAll,
    this.onFind,
  });

  final ViewportController viewport;
  final Widget child;
  final FocusNode? focusNode;
  final bool autofocus;
  final VoidCallback? onCopy;
  final VoidCallback? onSelectAll;
  final VoidCallback? onFind;

  /// Logical pixels one arrow key press scrolls.
  static const double arrowStep = 48;

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: focusNode,
      autofocus: autofocus,
      onKeyEvent: (node, event) {
        // Zoom and page keys go through the controller; their view changes
        // still report as the user's.
        var used = false;
        viewport.runAsUser(() => used = handle(event));
        return used ? KeyEventResult.handled : KeyEventResult.ignored;
      },
      child: child,
    );
  }

  /// Handles one key event; returns whether it was used.
  bool handle(KeyEvent event) {
    if (event is KeyUpEvent) return false;
    if (!viewport.options.keyboardEnabled || !viewport.isInitialized) {
      return false;
    }
    final kb = HardwareKeyboard.instance;
    final command = kb.isControlPressed || kb.isMetaPressed;
    final shift = kb.isShiftPressed;
    final key = event.logicalKey;
    final owner = viewport.owner;

    if (command) {
      if (key == LogicalKeyboardKey.equal ||
          key == LogicalKeyboardKey.add ||
          key == LogicalKeyboardKey.numpadAdd) {
        owner.zoomIn();
        return true;
      }
      if (key == LogicalKeyboardKey.minus ||
          key == LogicalKeyboardKey.numpadSubtract) {
        owner.zoomOut();
        return true;
      }
      if (key == LogicalKeyboardKey.digit0 ||
          key == LogicalKeyboardKey.numpad0) {
        owner.fitWidth();
        return true;
      }
      if (key == LogicalKeyboardKey.keyC && onCopy != null) {
        onCopy!();
        return true;
      }
      if (key == LogicalKeyboardKey.keyA && onSelectAll != null) {
        onSelectAll!();
        return true;
      }
      if (key == LogicalKeyboardKey.keyF && onFind != null) {
        onFind!();
        return true;
      }
      return false;
    }

    final viewSize = viewport.size;
    final paged = viewport.isPaged;
    final layout = viewport.layout;
    final vertical = layout is! StripLayout || layout.isVertical;
    final current = viewport.currentPart;

    void page(int delta) {
      if (paged || viewport.scrollMode == OfficeScrollMode.singlePart) {
        owner.goToPart((current + delta).clamp(0, owner.parts.length - 1));
      } else {
        final dy = viewSize.height * 0.9 * delta;
        viewport.scrollBy(Offset(0, dy), animate: true);
      }
    }

    // Arrows along a pager's main axis turn the page when it fits.
    bool arrowPage(int delta) {
      if (!paged || !viewport.partFits(current)) return false;
      owner.goToPart((current + delta).clamp(0, owner.parts.length - 1));
      return true;
    }

    if (key == LogicalKeyboardKey.arrowDown) {
      if (vertical && arrowPage(1)) return true;
      viewport.scrollBy(const Offset(0, arrowStep), animate: true);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      if (vertical && arrowPage(-1)) return true;
      viewport.scrollBy(const Offset(0, -arrowStep), animate: true);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      if (!vertical && arrowPage(1)) return true;
      viewport.scrollBy(const Offset(arrowStep, 0), animate: true);
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      if (!vertical && arrowPage(-1)) return true;
      viewport.scrollBy(const Offset(-arrowStep, 0), animate: true);
    } else if (key == LogicalKeyboardKey.pageDown) {
      page(1);
    } else if (key == LogicalKeyboardKey.pageUp) {
      page(-1);
    } else if (key == LogicalKeyboardKey.space) {
      page(shift ? -1 : 1);
    } else if (key == LogicalKeyboardKey.home) {
      viewport.scrollToExtreme(end: false);
    } else if (key == LogicalKeyboardKey.end) {
      viewport.scrollToExtreme(end: true);
    } else {
      return false;
    }
    return true;
  }
}
