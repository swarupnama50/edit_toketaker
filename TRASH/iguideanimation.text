import 'dart:async';

import 'package:material_ui/material_ui.dart';

/// Animated preview: typing "10i" fills the blank boxes below it.
class IGuideAnimation extends StatefulWidget {
  final bool showFr;

  const IGuideAnimation({super.key, required this.showFr});

  @override
  State<IGuideAnimation> createState() => _IGuideAnimationState();
}

class _IGuideAnimationState extends State<IGuideAnimation> {
  static const Color _primary = Color(0xFF2878D0);
  static const Color _border = Color(0xFFD5D9E0);
  static const Color _numFill = Color(0xFFE6F4FF);
  static const Color _filledFlash = Color(0xFFE3F6E8);

  static const List<String> _nums = ['10', '11', '12', '13'];

  // Steps:
  // 0 empty | 1 "1" | 2 "10" | 3 "10i"
  // 4 row 2 filled | 5 row 3 filled | 6 row 4 filled
  static const int _totalSteps = 7;

  Timer? _timer;
  int _step = 0;

  @override
  void initState() {
    super.initState();

    _timer = Timer.periodic(const Duration(milliseconds: 400), (_) {
      if (!mounted) return;
      setState(() {
        _step = (_step + 1) % _totalSteps;
      });
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  // Text shown in the animated amount box of each row.
  String _amountFor(int row) {
    if (row == 0) {
      if (_step == 0) return '';
      if (_step == 1) return '1';
      if (_step == 2) return '10';
      if (_step == 3) return '10i';
      return '10'; // "i" disappears at the same moment the boxes fill
    }

    // Every box below fills at the same time, right after "10i".
    return _step >= 4 ? '10' : '';
  }

  Widget _label(String text) {
    return Expanded(
      child: Center(
        child: Text(
          text,
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            letterSpacing: 1,
            color: Color(0xFF687282),
          ),
        ),
      ),
    );
  }

  Widget _box({
    required String text,
    bool isNum = false,
    bool focused = false,
    bool justFilled = false,
  }) {
    final hasI = text.endsWith('i');
    final amount = hasI ? text.substring(0, text.length - 1) : text;

    return Expanded(
      child: AnimatedScale(
        scale: justFilled ? 1.07 : 1.0,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOutBack,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 250),
          height: 38,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color:
                isNum
                    ? _numFill
                    : justFilled
                    ? _filledFlash
                    : Colors.white,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: focused ? _primary : _border,
              width: focused ? 1.7 : 1,
            ),
          ),
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(text: amount),
                if (hasI)
                  const TextSpan(text: 'i', style: TextStyle(color: _primary)),
              ],
            ),
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isTyping = _step >= 1 && _step <= 3;

    return Column(
      children: [
        Row(
          children: [
            _label('Num'),
            const SizedBox(width: 5),
            if (widget.showFr) ...[_label('FR'), const SizedBox(width: 5)],
            _label(widget.showFr ? 'SR' : 'TR'),
          ],
        ),
        const SizedBox(height: 6),
        for (int row = 0; row < _nums.length; row++) ...[
          Row(
            children: [
              _box(text: _nums[row], isNum: true),
              const SizedBox(width: 5),

              // The animated amount box is the first amount column:
              // FR in FR/SR mode, TR in TR mode.
              _box(
                text: _amountFor(row),
                focused: row == 0 && isTyping,
                justFilled: row > 0 && _step == 4,
              ),

              // The second amount column (SR) stays empty in FR/SR mode.
              if (widget.showFr) ...[const SizedBox(width: 5), _box(text: '')],
            ],
          ),
          if (row != _nums.length - 1) const SizedBox(height: 6),
        ],
      ],
    );
  }
}
