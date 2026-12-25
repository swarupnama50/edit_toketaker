import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Swipe inward from the right edge of the screen to run [onSwipe].
/// A small gallery icon follows the finger.
class EdgeSwipe extends StatefulWidget {
  final bool enabled;
  final Future<void> Function() onSwipe;
  final Widget child;
  final IconData icon;

  const EdgeSwipe({
    super.key,
    this.icon = Icons.photo_library_outlined,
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

  // The screen that is currently blocking Back.
  static Object? _owner;

  // Stops Android's Back gesture on part of the right edge.
  Future<void> _setBackBlocked(bool blocked) async {
    // A closing screen must not undo the block set by another screen.
    if (blocked) {
      _owner = this;
    } else if (_owner != this) {
      return;
    }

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
                child: IgnorePointer(
                  child: CircleAvatar(
                    radius: 18,
                    backgroundColor: const Color(0xFF2878D0),
                    child: Icon(widget.icon, size: 18, color: Colors.white),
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

/// Slide right anywhere on the screen to go back.
class SwipeToClose extends StatefulWidget {
  final bool enabled;
  final Widget child;

  const SwipeToClose({super.key, this.enabled = true, required this.child});

  @override
  State<SwipeToClose> createState() => _SwipeToCloseState();
}

class _SwipeToCloseState extends State<SwipeToClose> {
  static const double _distance = 70; // how far the finger must slide

  final ValueNotifier<Offset?> _finger = ValueNotifier<Offset?>(null);
  Offset? _start;
  Duration _startTime = Duration.zero;

  @override
  void dispose() {
    _finger.dispose();
    super.dispose();
  }

  void _cancel() {
    _start = null;
    _finger.value = null;
  }

  void _onPointerDown(PointerDownEvent e) {
    _cancel();
    if (!widget.enabled) return;
    _start = e.position;
    _startTime = e.timeStamp;
  }

  void _onPointerMove(PointerMoveEvent e) {
    final start = _start;
    if (start == null || !widget.enabled) return;

    final d = e.position - start;

    // Up/down is scrolling, left is not a close swipe.
    if (d.dx < -20 || (d.dy.abs() > 20 && d.dy.abs() > d.dx)) {
      _cancel();
      return;
    }

    // Held first, then moved: that is press-and-slide, not a swipe.
    if (_finger.value == null &&
        e.timeStamp - _startTime > const Duration(milliseconds: 400)) {
      _cancel();
      return;
    }

    if (d.dx > 12) _finger.value = e.localPosition;

    if (d.dx >= _distance && d.dx >= d.dy.abs() * 2) {
      _cancel();
      HapticFeedback.lightImpact();
      Navigator.maybePop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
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
                left: pos.dx + 12,
                top: pos.dy - 18,
                child: const IgnorePointer(
                  child: CircleAvatar(
                    radius: 18,
                    backgroundColor: Color(0xFF2878D0),
                    child: Icon(
                      Icons.arrow_forward,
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
