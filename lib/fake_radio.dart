import 'dart:math' as math;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Shows the fake FM radio on top of the real app until you swipe right.
class LockGate extends StatefulWidget {
  final Widget child;
  const LockGate({super.key, required this.child});

  @override
  State<LockGate> createState() => _LockGateState();
}

class _LockGateState extends State<LockGate> with WidgetsBindingObserver {
  static const Duration _grace = Duration(seconds: 30);

  bool _locked = true; // cold start always shows the radio
  bool _wasUnlockedBeforePause = false;
  DateTime? _pausedAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      if (_pausedAt == null) {
        _pausedAt = DateTime.now();
        _wasUnlockedBeforePause = !_locked;
      }
      if (!_locked) {
        FocusManager.instance.primaryFocus?.unfocus();
        // Show the radio right away so the Recents preview shows it.
        setState(() => _locked = true);
      }
    } else if (state == AppLifecycleState.resumed) {
      final away =
          _pausedAt == null
              ? Duration.zero
              : DateTime.now().difference(_pausedAt!);
      final wasOpen = _wasUnlockedBeforePause;
      _pausedAt = null;
      _wasUnlockedBeforePause = false;

      // Short trip to a system dialog (encrypt confirm, share, permission):
      // go straight back into the real app.
      if (wasOpen && away < _grace) {
        setState(() => _locked = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        widget.child,
        if (_locked)
          Positioned.fill(
            child: PopScope(
              canPop: false,
              onPopInvokedWithResult: (didPop, _) {
                if (!didPop) SystemNavigator.pop();
              },
              child: FakeRadioScreen(
                onUnlock: () => setState(() => _locked = false),
              ),
            ),
          ),
      ],
    );
  }
}

class FakeRadioScreen extends StatefulWidget {
  final VoidCallback onUnlock;
  const FakeRadioScreen({super.key, required this.onUnlock});

  @override
  State<FakeRadioScreen> createState() => _FakeRadioScreenState();
}

class _FakeRadioScreenState extends State<FakeRadioScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _eq = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  );

  double _freq = 98.3;
  bool _playing = false;
  double _drag = 0;

  static const _presets = [93.5, 98.3, 101.1, 104.0, 106.4];

  @override
  void dispose() {
    _eq.dispose();
    super.dispose();
  }

  void _tune(double delta) {
    setState(() => _freq = (_freq + delta).clamp(87.5, 108.0));
  }

  void _toggle() {
    setState(() => _playing = !_playing);
    if (_playing) {
      _eq.repeat();
    } else {
      _eq.stop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;

    return Material(
      color: const Color(0xFF14181F),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        // Long swipe to the right (35% of the screen width) opens the real app.
        onHorizontalDragStart: (_) => _drag = 0,
        onHorizontalDragUpdate: (d) => _drag += d.delta.dx,
        onHorizontalDragEnd: (_) {
          if (_drag > width * 0.35) widget.onUnlock();
          _drag = 0;
        },
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              children: [
                const SizedBox(height: 8),
                const Text(
                  'FM Radio',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                Text(
                  _freq.toStringAsFixed(1),
                  style: const TextStyle(
                    color: Color(0xFF4FC3F7),
                    fontSize: 72,
                    fontWeight: FontWeight.w300,
                  ),
                ),
                const Text('MHz', style: TextStyle(color: Colors.white54)),
                const SizedBox(height: 16),
                // Equalizer bars
                SizedBox(
                  height: 44,
                  child: AnimatedBuilder(
                    animation: _eq,
                    builder:
                        (_, _) => Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            for (int i = 0; i < 9; i++)
                              Container(
                                width: 6,
                                margin: const EdgeInsets.symmetric(
                                  horizontal: 3,
                                ),
                                height:
                                    _playing
                                        ? 8 +
                                            34 *
                                                math
                                                    .sin(
                                                      _eq.value * 2 * math.pi +
                                                          i,
                                                    )
                                                    .abs()
                                        : 8,
                                decoration: BoxDecoration(
                                  color: const Color(0xFF4FC3F7),
                                  borderRadius: BorderRadius.circular(3),
                                ),
                              ),
                          ],
                        ),
                  ),
                ),
                const SizedBox(height: 24),
                // Frequency ruler
                SizedBox(
                  height: 36,
                  width: double.infinity,
                  child: CustomPaint(painter: _RulerPainter(_freq)),
                ),
                const SizedBox(height: 24),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    IconButton(
                      onPressed: () => _tune(-0.1),
                      icon: const Icon(Icons.skip_previous),
                      color: Colors.white,
                      iconSize: 36,
                    ),
                    InkWell(
                      onTap: _toggle,
                      customBorder: const CircleBorder(),
                      child: Container(
                        width: 76,
                        height: 76,
                        decoration: const BoxDecoration(
                          color: Color(0xFF2878D0),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          _playing ? Icons.pause : Icons.play_arrow,
                          color: Colors.white,
                          size: 42,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () => _tune(0.1),
                      icon: const Icon(Icons.skip_next),
                      color: Colors.white,
                      iconSize: 36,
                    ),
                  ],
                ),
                const Spacer(),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final p in _presets)
                      ActionChip(
                        label: Text(p.toStringAsFixed(1)),
                        backgroundColor:
                            p == _freq
                                ? const Color(0xFF2878D0)
                                : const Color(0xFF232A35),
                        labelStyle: const TextStyle(color: Colors.white),
                        side: BorderSide.none,
                        onPressed: () => setState(() => _freq = p),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RulerPainter extends CustomPainter {
  final double freq;
  _RulerPainter(this.freq);

  @override
  void paint(Canvas canvas, Size size) {
    final tick =
        Paint()
          ..color = Colors.white38
          ..strokeWidth = 1.5;
    const span = 6.0; // MHz visible on each side
    final perMhz = size.width / (span * 2);

    for (double f = (freq - span).ceilToDouble(); f <= freq + span; f += 0.5) {
      final x = size.width / 2 + (f - freq) * perMhz;
      final big = (f % 1 == 0);
      canvas.drawLine(
        Offset(x, size.height),
        Offset(x, size.height - (big ? 22 : 12)),
        tick,
      );
    }
    canvas.drawLine(
      Offset(size.width / 2, 0),
      Offset(size.width / 2, size.height),
      Paint()
        ..color = const Color(0xFFFF5252)
        ..strokeWidth = 2.5,
    );
  }

  @override
  bool shouldRepaint(_RulerPainter old) => old.freq != freq;
}
