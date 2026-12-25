import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Swipe inward from the right edge of the screen to run [onSwipe].
/// A small gallery icon follows the finger.
class EdgeSwipe extends StatefulWidget {
  final bool enabled;
  final Future<void> Function() onSwipe;
  final Widget child;

  const EdgeSwipe({
    super.key,
    required this.enabled,
    required this.onSwipe,
    required this.child,
  });

  @override
  State<EdgeSwipe> createState() => _EdgeSwipeState();
}

class _EdgeSwipeState extends State<EdgeSwipe> {
  static const MethodChannel _channel = MethodChannel('token_taker/edge');

  static const double _zone = 20; // touch must start this close to the edge
  static const double _distance = 40; // how far the finger must slide

  final ValueNotifier<Offset?> _finger = ValueNotifier<Offset?>(null);
  Offset? _start;
  bool _busy = false;
  String _sent = '';

  @override
  void dispose() {
    _setBackBlocked(false);
    _finger.dispose();
    super.dispose();
  }

  // Stops Android's Back gesture on part of the right edge.
  Future<void> _setBackBlocked(bool blocked) async {
    try {
      await _channel.invokeMethod('set', blocked);
    } catch (e) {
      debugPrint('Edge swipe: $e');
    }
  }

  void _cancel() {
    _start = null;
    _finger.value = null;
  }

  void _onPointerDown(PointerDownEvent e) {
    _cancel();
    if (!widget.enabled || _busy) return;

    final media = MediaQuery.of(context);
    final onEdge = e.position.dx >= media.size.width - _zone;
    final onKeyboard =
        e.position.dy >= media.size.height - media.viewInsets.bottom;

    if (onEdge && !onKeyboard) _start = e.position;
  }

  void _onPointerMove(PointerMoveEvent e) {
    final start = _start;
    if (start == null) return;

    final d = e.position - start;

    // Mostly up/down means scrolling.
    if (d.dy.abs() > 20 && d.dy.abs() > -d.dx) {
      _cancel();
      return;
    }

    if (-d.dx > 6) _finger.value = e.localPosition;

    if (-d.dx >= _distance && -d.dx >= d.dy.abs() * 2) {
      _start = null;
      _run();
    }
  }

  Future<void> _run() async {
    _busy = true;
    HapticFeedback.lightImpact();

    try {
      final opened = widget.onSwipe(); // opens at once
      _finger.value = null;
      await opened;
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    // Block Back only while this screen is on top and the setting is on.
    final blocked =
        widget.enabled && (ModalRoute.of(context)?.isCurrent ?? true);
    final size = MediaQuery.sizeOf(context);
    final state = '$blocked $size';

    if (state != _sent) {
      _sent = state;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _setBackBlocked(blocked);
      });
    }

    return Listener(
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: (_) => _cancel(),
      onPointerCancel: (_) => _cancel(),
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child,
          ValueListenableBuilder<Offset?>(
            valueListenable: _finger,
            builder: (context, pos, _) {
              if (pos == null) return const SizedBox.shrink();
              return Positioned(
                left: pos.dx - 48,
                top: pos.dy - 18,
                child: const IgnorePointer(
                  child: CircleAvatar(
                    radius: 18,
                    backgroundColor: Color(0xFF2878D0),
                    child: Icon(
                      Icons.photo_library_outlined,
                      size: 18,
                      color: Colors.white,
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}
