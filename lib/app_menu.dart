import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// One row of the menu.
class AppMenuItem {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool dividerAbove;

  const AppMenuItem(
    this.icon,
    this.label,
    this.onTap, {
    this.dividerAbove = false,
  });
}

/// Menu button with an open/close animation.
///
/// Tap: the menu opens and stays open until you tap outside or press Back.
/// Slide: press the button, slide to an item and lift the finger.
class AppMenuButton extends StatefulWidget {
  final List<AppMenuItem> items;
  final Color color;
  final VoidCallback? onOpen;

  const AppMenuButton({
    super.key,
    required this.items,
    required this.color,
    this.onOpen,
  });

  @override
  State<AppMenuButton> createState() => _AppMenuButtonState();
}

class _AppMenuButtonState extends State<AppMenuButton>
    with SingleTickerProviderStateMixin {
  final OverlayPortalController _portal = OverlayPortalController();

  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
    reverseDuration: const Duration(milliseconds: 130),
  );

  late final CurvedAnimation _curve = CurvedAnimation(
    parent: _anim,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );

  final List<GlobalKey> _keys = [];

  bool _open = false;
  int? _hover; // item under the sliding finger
  Offset? _down; // where the finger first touched the button
  bool _sliding = false;
  double _top = 0;

  @override
  void dispose() {
    _curve.dispose();
    _anim.dispose();
    super.dispose();
  }

  void _show() {
    widget.onOpen?.call();

    // Place the menu just under the button.
    final box = context.findRenderObject() as RenderBox;
    _top = box.localToGlobal(Offset(0, box.size.height)).dy;

    setState(() {
      _open = true;
      _hover = null;
    });
    _portal.show();
    _anim.forward();
  }

  Future<void> _close() async {
    if (!_open) return;

    setState(() {
      _open = false;
      _hover = null;
    });

    try {
      await _anim.reverse().orCancel;
    } on TickerCanceled {
      return; // opened again while closing
    }

    if (mounted && !_open) _portal.hide();
  }

  // ---------- slide select ----------

  bool _contains(RenderObject? box, Offset global) =>
      box is RenderBox &&
      box.attached &&
      (Offset.zero & box.size).contains(box.globalToLocal(global));

  int? _itemAt(Offset global) {
    for (var i = 0; i < widget.items.length; i++) {
      if (_contains(_keys[i].currentContext?.findRenderObject(), global)) {
        return i;
      }
    }
    return null;
  }

  void _onPointerDown(PointerDownEvent e) {
    _down = e.position;
    _sliding = false;
    _show();
  }

  void _onPointerMove(PointerMoveEvent e) {
    final start = _down;
    if (start == null || !_open) return;

    if (!_sliding && (e.position - start).distance > kTouchSlop) {
      _sliding = true;
    }
    if (!_sliding) return;

    final index = _itemAt(e.position);
    if (index == _hover) return;

    if (index != null) HapticFeedback.selectionClick();
    setState(() => _hover = index);
  }

  void _onPointerUp(PointerUpEvent e) {
    final wasSliding = _down != null && _sliding;
    _down = null;
    if (!wasSliding || !_open) return; // a simple tap keeps it open

    final index = _itemAt(e.position);
    if (index != null) {
      setState(() => _hover = null);
      widget.items[index].onTap();
    } else if (!_contains(context.findRenderObject(), e.position)) {
      _close(); // lifted outside the menu
    }
  }

  void _onPointerCancel(PointerCancelEvent e) {
    _down = null;
    if (_hover != null) setState(() => _hover = null);
  }

  // ---------- UI ----------

  Widget _buildMenu(BuildContext context) {
    final maxHeight = MediaQuery.sizeOf(context).height - _top - 16;

    return Stack(
      children: [
        // Tap outside to close.
        Positioned.fill(
          child: IgnorePointer(
            ignoring: !_open,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _close,
              child: FadeTransition(
                opacity: _curve,
                child: const ColoredBox(color: Colors.black12),
              ),
            ),
          ),
        ),
        Positioned(
          left: 8,
          top: _top + 2,
          child: IgnorePointer(
            ignoring: !_open,
            child: FadeTransition(
              opacity: _curve,
              child: ScaleTransition(
                scale: Tween<double>(begin: 0.8, end: 1).animate(_curve),
                alignment: Alignment.topLeft,
                child: Material(
                  elevation: 8,
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  clipBehavior: Clip.antiAlias,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: maxHeight),
                    child: IntrinsicWidth(
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (var i = 0; i < widget.items.length; i++) ...[
                              if (widget.items[i].dividerAbove)
                                const Divider(height: 1),
                              KeyedSubtree(
                                key: _keys[i],
                                child: ListTile(
                                  dense: true,
                                  tileColor:
                                      _hover == i
                                          ? const Color(0xFFE6F0FB)
                                          : null,
                                  leading: Icon(widget.items[i].icon),
                                  title: Text(
                                    widget.items[i].label,
                                    style: const TextStyle(fontSize: 15),
                                  ),
                                  onTap: widget.items[i].onTap,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    while (_keys.length < widget.items.length) {
      _keys.add(GlobalKey());
    }

    return PopScope(
      canPop: !_open,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: OverlayPortal(
        controller: _portal,
        overlayChildBuilder: _buildMenu,
        child: Semantics(
          button: true,
          label: 'Menu',
          onTap: () => _open ? _close() : _show(),
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: _onPointerDown,
            onPointerMove: _onPointerMove,
            onPointerUp: _onPointerUp,
            onPointerCancel: _onPointerCancel,
            child: SizedBox(
              width: 48,
              height: 42,
              child: Icon(Icons.menu, color: widget.color, size: 22),
            ),
          ),
        ),
      ),
    );
  }
}
