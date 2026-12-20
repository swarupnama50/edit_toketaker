import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

Future<List<int>?> askPattern(BuildContext context, String title) {
  var msg = 'Connect at least 4 dots';
  return showDialog<List<int>>(
    context: context,
    barrierDismissible: false,
    builder:
        (dialogContext) => StatefulBuilder(
          builder:
              (_, setInner) => AlertDialog(
                title: Text(title),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(msg),
                    const SizedBox(height: 12),
                    PatternPad(
                      onDone: (p) {
                        if (p.length < 4) {
                          setInner(
                            () => msg = 'Too short. Use at least 4 dots',
                          );
                        } else {
                          Navigator.pop(dialogContext, p);
                        }
                      },
                    ),
                  ],
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialogContext),
                    child: const Text('Cancel'),
                  ),
                ],
              ),
        ),
  );
}

class PatternPad extends StatefulWidget {
  const PatternPad({super.key, required this.onDone});
  final ValueChanged<List<int>> onDone;

  @override
  State<PatternPad> createState() => _PatternPadState();
}

class _PatternPadState extends State<PatternPad> {
  static const double _size = 240;
  final List<int> _sel = [];
  Offset? _cur;

  void _hit(Offset p) {
    const cell = _size / 3;
    for (var i = 0; i < 9; i++) {
      final c = Offset((i % 3 + 0.5) * cell, (i ~/ 3 + 0.5) * cell);
      if (!_sel.contains(i) && (p - c).distance < 30) {
        _sel.add(i);
        HapticFeedback.selectionClick();
        break;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onPanStart:
          (d) => setState(() {
            _sel.clear();
            _cur = d.localPosition;
            _hit(d.localPosition);
          }),
      onPanUpdate:
          (d) => setState(() {
            _cur = d.localPosition;
            _hit(d.localPosition);
          }),
      onPanEnd: (_) {
        final p = List<int>.from(_sel);
        setState(() => _cur = null);
        widget.onDone(p);
        Future.delayed(const Duration(milliseconds: 400), () {
          if (mounted) setState(_sel.clear);
        });
      },
      child: SizedBox(
        width: _size,
        height: _size,
        child: CustomPaint(
          painter: _Painter(_sel, _cur, Theme.of(context).colorScheme.primary),
        ),
      ),
    );
  }
}

class _Painter extends CustomPainter {
  _Painter(this.sel, this.cur, this.color);
  final List<int> sel;
  final Offset? cur;
  final Color color;

  Offset _c(int i, Size s) =>
      Offset((i % 3 + 0.5) * s.width / 3, (i ~/ 3 + 0.5) * s.height / 3);

  @override
  void paint(Canvas canvas, Size size) {
    final line =
        Paint()
          ..color = color
          ..strokeWidth = 5
          ..strokeCap = StrokeCap.round;
    for (var i = 0; i < sel.length - 1; i++) {
      canvas.drawLine(_c(sel[i], size), _c(sel[i + 1], size), line);
    }
    if (sel.isNotEmpty && cur != null) {
      canvas.drawLine(_c(sel.last, size), cur!, line);
    }
    for (var i = 0; i < 9; i++) {
      final on = sel.contains(i);
      canvas.drawCircle(
        _c(i, size),
        on ? 12 : 8,
        Paint()..color = on ? color : Colors.grey,
      );
    }
  }

  @override
  bool shouldRepaint(_Painter old) => true;
}
