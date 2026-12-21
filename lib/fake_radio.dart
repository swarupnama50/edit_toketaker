import 'dart:math' as math;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Shows the FM radio on top of the real app until you slide up
/// or double tap the frequency.
class LockGate extends StatefulWidget {
  final Widget child;
  const LockGate({super.key, required this.child});

  @override
  State<LockGate> createState() => _LockGateState();
}

class _LockGateState extends State<LockGate> with WidgetsBindingObserver {
  static const Duration _grace = Duration(seconds: 30);

  bool _locked = true;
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
      if (wasOpen && away < _grace) setState(() => _locked = false);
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
    with TickerProviderStateMixin, WidgetsBindingObserver {
  static const _accent = Color(0xFF3A9BD1);
  static const _panel = Color(0xFFBFE2F6);
  static const _ink = Color(0xFF1F4A63);
  static const _presets = [93.5, 98.3, 101.1, 104.0, 106.4];

  late final AnimationController _eq = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );
  static const _sound = MethodChannel('token_taker/buzz');

  double _freq = 98.3;
  bool _playing = false;
  double _drag = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sound.invokeMethod('stop');
    _eq.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _playing) _toggle();
  }

  void _toggle() {
    setState(() => _playing = !_playing);
    if (_playing) {
      _eq.repeat();
      _sound.invokeMethod('play');
    } else {
      _eq.stop();
      _sound.invokeMethod('stop');
    }
  }

  void _setFreq(double f) {
    setState(() => _freq = (f.clamp(87.5, 108.0) * 10).round() / 10);
  }

  Widget _round(IconData icon, VoidCallback onTap) {
    return IconButton.filled(
      onPressed: onTap,
      icon: Icon(icon),
      iconSize: 30,
      padding: const EdgeInsets.all(14),
      style: IconButton.styleFrom(
        backgroundColor: _panel,
        foregroundColor: _ink,
      ),
    );
  }

  Widget _bars() {
    return SizedBox(
      height: 40,
      child: AnimatedBuilder(
        animation: _eq,
        builder:
            (_, _) => Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (int i = 0; i < 21; i++)
                  Container(
                    width: 4,
                    margin: const EdgeInsets.symmetric(horizontal: 2),
                    height:
                        _playing
                            ? 6 +
                                34 *
                                    math
                                        .sin(_eq.value * 2 * math.pi + i * 1.7)
                                        .abs()
                            : 4,
                    color: _accent,
                  ),
              ],
            ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.dark,
      child: Material(
        color: const Color(0xFFDCF0FC),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onVerticalDragStart: (_) => _drag = 0,
          onVerticalDragUpdate: (d) => _drag += d.delta.dy,
          onVerticalDragEnd: (_) {
            if (-_drag > height * 0.25) widget.onUnlock();
          },
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                children: [
                  const Row(
                    children: [
                      Icon(Icons.radio, color: _accent),
                      SizedBox(width: 10),
                      Text(
                        'FM Radio',
                        style: TextStyle(color: _ink, fontSize: 20),
                      ),
                      Spacer(),
                      Icon(Icons.headphones, color: _ink),
                    ],
                  ),
                  const Spacer(),
                  // Radio display. Double tap opens the app.
                  GestureDetector(
                    onDoubleTap: widget.onUnlock,
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(vertical: 24),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF4FAFE),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: _panel, width: 3),
                      ),
                      child: Column(
                        children: [
                          Text(
                            _playing ? 'Searching signal…' : 'Paused',
                            style: const TextStyle(color: _ink),
                          ),
                          Text(
                            _freq.toStringAsFixed(1),
                            style: const TextStyle(
                              color: _accent,
                              fontSize: 76,
                              fontWeight: FontWeight.w300,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                          const Text('MHz  FM', style: TextStyle(color: _ink)),
                          const SizedBox(height: 20),
                          _bars(),
                        ],
                      ),
                    ),
                  ),
                  const Spacer(),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      _round(Icons.skip_previous, () => _setFreq(_freq - 0.1)),
                      IconButton.filled(
                        onPressed: _toggle,
                        icon: Icon(_playing ? Icons.pause : Icons.play_arrow),
                        iconSize: 46,
                        padding: const EdgeInsets.all(18),
                        style: IconButton.styleFrom(
                          backgroundColor: _accent,
                          foregroundColor: Colors.white,
                        ),
                      ),
                      _round(Icons.skip_next, () => _setFreq(_freq + 0.1)),
                    ],
                  ),
                  const Spacer(),
                  Wrap(
                    spacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      for (final p in _presets)
                        ActionChip(
                          label: Text(p.toStringAsFixed(1)),
                          backgroundColor: p == _freq ? _accent : _panel,
                          labelStyle: TextStyle(
                            color: p == _freq ? Colors.white : _ink,
                          ),
                          side: BorderSide.none,
                          onPressed: () => _setFreq(p),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
