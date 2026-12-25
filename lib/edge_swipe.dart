import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Swipe inward from the right edge of the screen to run [onSwipe].
/// A gallery icon slides in first.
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

class _EdgeSwipeState extends State<EdgeSwipe>
    with SingleTickerProviderStateMixin {
  static const MethodChannel _channel = MethodChannel('token_taker/edge');

  static const double _zone = 20; // touch must start this close to the edge
  static const double _distance = 50; // how far the finger must slide

  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 300),
  );

  Offset? _start;
  bool _busy = false;
  String _sent = '';

  @override
  void dispose() {
    _setBackBlocked(false);
    _anim.dispose();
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

  void _onPointerDown(PointerDownEvent e) {
    _start = null;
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
    // Sideways only, so scrolling up and down does nothing.
    if (-d.dx < _distance || -d.dx < d.dy.abs() * 2) return;

    _start = null;
    _run();
  }

  Future<void> _run() async {
    setState(() => _busy = true);
    HapticFeedback.lightImpact();

    try {
      await _anim.forward(from: 0).orCancel;
      if (!mounted) return;
      await widget.onSwipe();
    } on TickerCanceled {
      return;
    } finally {
      if (mounted) {
        _anim.reset();
        setState(() => _busy = false);
      }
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
      onPointerUp: (_) => _start = null,
      onPointerCancel: (_) => _start = null,
      child: Stack(
        children: [
          widget.child,
          if (_busy)
            Positioned.fill(
              child: IgnorePointer(
                child: FadeTransition(
                  opacity: _anim,
                  child: SlideTransition(
                    position: Tween<Offset>(
                      begin: const Offset(0.4, 0),
                      end: Offset.zero,
                    ).animate(
                      CurvedAnimation(
                        parent: _anim,
                        curve: Curves.easeOutCubic,
                      ),
                    ),
                    child: const Center(
                      child: Material(
                        color: Color(0xFF2878D0),
                        shape: CircleBorder(),
                        elevation: 8,
                        child: Padding(
                          padding: EdgeInsets.all(22),
                          child: Icon(
                            Icons.photo_library_outlined,
                            color: Colors.white,
                            size: 40,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
