import 'dart:async';
import 'package:material_ui/material_ui.dart';

/// Small message shown just below the app bar.
/// Pass [actionLabel] and [onAction] to show a tappable button (e.g. "View").
class TopSnack {
  static OverlayEntry? _entry;
  static Timer? _timer;

  static void hide() {
    _timer?.cancel();
    _timer = null;
    _entry?.remove();
    _entry = null;
  }

  static void show(
    BuildContext context,
    String message, {
    Duration duration = const Duration(seconds: 2),
    String? actionLabel,
    VoidCallback? onAction,
    GlobalKey? aboveKey,
  }) {
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;

    hide();

    final top = MediaQuery.of(context).padding.top + kToolbarHeight + 6;
    final hasAction = actionLabel != null && onAction != null;
    // If aboveKey is given, show the snackbar just above that widget.
    double? bottom;
    if (aboveKey != null) {
      final box = aboveKey.currentContext?.findRenderObject();
      if (box is RenderBox && box.attached) {
        final y = box.localToGlobal(Offset.zero).dy;
        bottom = MediaQuery.sizeOf(context).height - y + 35;
      }
    }

    _entry = OverlayEntry(
      builder:
          (_) => Positioned(
            top: bottom == null ? top : null,
            bottom: bottom,
            left: 0,
            right: 0,
            child: SwipeDismiss(
              enabled: bottom != null,
              onDismiss: hide,
              child: IgnorePointer(
                // Only snackbars with a button accept touches.
                ignoring: !hasAction,
                child: Center(
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: 1),
                    duration: const Duration(milliseconds: 180),
                    builder:
                        (_, v, child) => Opacity(
                          opacity: v,
                          child: Transform.translate(
                            offset: Offset(0, (1 - v) * -8),
                            child: child,
                          ),
                        ),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: hasAction ? 270 : 240,
                      ),
                      child: Material(
                        color: const Color(0xFF323232),
                        elevation: 4,
                        borderRadius: BorderRadius.circular(10),
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            14,
                            hasAction ? 6 : 9,
                            hasAction ? 8 : 14,
                            hasAction ? 6 : 9,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  message,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: hasAction ? 11.5 : 13,
                                  ),
                                ),
                              ),
                              if (hasAction) ...[
                                const SizedBox(width: 12),
                                Material(
                                  color: const Color(0xFF2878D0),
                                  borderRadius: BorderRadius.circular(8),
                                  child: InkWell(
                                    // Never takes focus, so the keyboard is not affected.
                                    canRequestFocus: false,
                                    borderRadius: BorderRadius.circular(8),
                                    onTap: () {
                                      hide();
                                      onAction();
                                    },
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 22,
                                        vertical: 11,
                                      ),
                                      child: Text(
                                        actionLabel,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 14,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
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
    );

    overlay.insert(_entry!);
    _timer = Timer(duration, hide);
  }
}

/// Lets a snackbar be dismissed by dragging it down.
class SwipeDismiss extends StatefulWidget {
  final Widget child;
  final VoidCallback onDismiss;
  final bool enabled;

  const SwipeDismiss({
    super.key,
    required this.child,
    required this.onDismiss,
    this.enabled = true,
  });

  @override
  State<SwipeDismiss> createState() => _SwipeDismissState();
}

class _SwipeDismissState extends State<SwipeDismiss> {
  double _dy = 0;

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onVerticalDragUpdate: (d) {
        setState(() => _dy = (_dy + d.delta.dy).clamp(0.0, 200.0));
      },
      onVerticalDragEnd: (d) {
        if (_dy > 24 || d.velocity.pixelsPerSecond.dy > 300) {
          widget.onDismiss();
        } else {
          setState(() => _dy = 0);
        }
      },
      child: Transform.translate(offset: Offset(0, _dy), child: widget.child),
    );
  }
}
