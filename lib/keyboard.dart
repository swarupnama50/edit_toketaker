import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_tts/flutter_tts.dart';

/// Speaks numbers and amounts typed on the app keyboard.
class KeyboardTalkback {
  final FlutterTts _tts = FlutterTts();
  bool enabled = false;

  static const List<String> _words = [
    'zero',
    'one',
    'two',
    'three',
    'four',
    'five',
    'six',
    'seven',
    'eight',
    'nine',
    'ten',
    'eleven',
    'twelve',
    'thirteen',
    'fourteen',
    'fifteen',
    'sixteen',
    'seventeen',
    'eighteen',
    'nineteen',
  ];

  static const List<String> _tens = [
    '',
    '',
    'twenty',
    'thirty',
    'forty',
    'fifty',
    'sixty',
    'seventy',
    'eighty',
    'ninety',
  ];

  // 1010 -> "one thousand ten". Given digits, the speech engine may read
  // them like a year ("ten ten"), so send words instead. Up to 99999.
  static String numberToWords(int n) {
    if (n < 20) return _words[n];

    if (n < 100) {
      final tens = _tens[n ~/ 10];
      return n % 10 == 0 ? tens : '$tens ${_words[n % 10]}';
    }

    final unit = n < 1000 ? 100 : 1000;
    final name = n < 1000 ? 'hundred' : 'thousand';
    final head = '${numberToWords(n ~/ unit)} $name';
    final rest = n % unit;

    return rest == 0 ? head : '$head ${numberToWords(rest)}';
  }

  // Google's male English voices on Android, first choice first.
  // To try an Indian accent, put 'en-in-x-ene-local' at the top.
  static const List<String> _maleVoices = [
    'en-us-x-iom-local',
    'en-us-x-tpd-local',
    'en-us-x-iol-local',
  ];

  Future<void> init() async {
    try {
      // Google's engine usually sounds more natural than the others.
      if (defaultTargetPlatform == TargetPlatform.android) {
        final engines = await _tts.getEngines as List<dynamic>;
        if (engines.contains('com.google.android.tts')) {
          await _tts.setEngine('com.google.android.tts');
        }
      }

      await _tts.setLanguage('en-US');
      await _setMaleVoice();
    } catch (e) {
      debugPrint('Could not set the male voice: $e');
    }

    await _tts.setSpeechRate(0.5);
    await _tts.setVolume(1.0);
  }

  Future<void> _setMaleVoice() async {
    final voices = [
      for (final v in await _tts.getVoices as List<dynamic>)
        (v as Map).map((key, value) => MapEntry('$key', '$value')),
    ];

    // Skip voices that are listed but not downloaded on this phone.
    voices.removeWhere((v) => (v['features'] ?? '').contains('notInstalled'));

    Map<String, String>? male;

    // Android: pick by name.
    for (final name in _maleVoices) {
      final matches = voices.where((v) => v['name'] == name);
      if (matches.isNotEmpty) {
        male = matches.first;
        break;
      }
    }

    // iPhone: voices say their gender.
    if (male == null) {
      final matches = voices.where(
        (v) => v['gender'] == 'male' && v['locale'] == 'en-US',
      );
      if (matches.isNotEmpty) male = matches.first;
    }

    if (male != null) {
      await _tts.setVoice({'name': male['name']!, 'locale': male['locale']!});
    } else {
      await _tts.setPitch(0.8); // no male voice found: deepen the default
    }
  }

  void setEnabled(bool value) {
    enabled = value;
    if (!value) stop(); // cut off anything still being spoken
  }

  void stop() => _tts.stop();

  // Stops anything still being spoken first.
  Future<void> say(String text) async {
    if (!enabled) return;
    await _tts.stop();
    await _tts.speak(text);
  }

  // Num box: talk only after a complete number.
  void speakNum(String value) {
    final v = value.trim().toUpperCase();

    if (v == 'AP') {
      say('All pair');
    } else if (v == 'HP') {
      say('Half Pair');
    } else if (RegExp(r'^\d{2}V$').hasMatch(v)) {
      say('value');
    } else if (RegExp(r'^\dH$').hasMatch(v)) {
      say('${v[0]} House');
    } else if (RegExp(r'^\dE$').hasMatch(v)) {
      say('${v[0]} Ending');
    } else if (RegExp(r'^(\d)\1$').hasMatch(v)) {
      say('double ${_words[int.parse(v[0])]}'); // 00 -> double zero
    } else if (RegExp(r'^\d{2}$').hasMatch(v)) {
      say(v.startsWith('0') ? 'zero ${v[1]}' : '${int.parse(v)}');
    }
    // A single digit is not spoken.
  }

  // Amount boxes: of the single digits, only 5 is spoken.
  void speakAmount(String value) {
    final v = value.trim().toUpperCase();
    if (v.isEmpty) return;

    if (v.endsWith('I')) {
      say('fill');
      return;
    }

    final n = int.tryParse(v);
    if (n == null || (v.length == 1 && v != '5')) return;
    say(numberToWords(n));
  }
}

class NumKeyboardRules {
  NumKeyboardRules._();

  static bool isAllowed(String t) {
    return t.length <= 4 &&
        (RegExp(r'^[0-9]$').hasMatch(t) ||
            t == 'AP' ||
            t == 'HP' ||
            RegExp(r'^[0-9]{2}$').hasMatch(t) ||
            RegExp(r'^[0-9][HE]$').hasMatch(t) ||
            RegExp(r'^[0-9]{2}V$').hasMatch(t));
  }

  static String? applyKey(String current, String key) {
    final text = current.toUpperCase();

    final String? candidate =
        (key == 'AP' || key == 'HP') ? (text.isEmpty ? key : null) : text + key;

    if (candidate == null || !isAllowed(candidate)) return null;
    return candidate;
  }
}

class AmountKeyboardRules {
  AmountKeyboardRules._();

  // Same rule as AmountInputFormatter (without the trailing space).
  static String? applyKey(String current, String key) {
    final candidate = current + key.toUpperCase();
    if (RegExp(r'^[1-9]\d{0,4}I?$').hasMatch(candidate)) return candidate;
    return null;
  }
}

class AppKeyboard extends StatelessWidget {
  const AppKeyboard({
    super.key,
    required this.onKey,
    required this.onBackspace,
    required this.onSpace,
    required this.onEnter,
    this.amountMode = false,
    this.primaryColor = const Color(0xFF2878D0),
    this.keyHeight = 40,
  });

  final bool amountMode;
  final ValueChanged<String> onKey;
  final VoidCallback onBackspace;
  final VoidCallback onSpace;
  final VoidCallback onEnter;
  final Color primaryColor;

  /// Height of one key. Fonts and icons scale with it (44 = base size).
  final double keyHeight;

  static const Color _background = Color(0xFFE6EAF0);
  static const Color _letterColor = Color(0xFFE6F4FF);
  static const Color _actionColor = Color(0xFFCBD2DD);
  static const Color _popupColor = Color(0xFFE0E0E0); // light gray

  double get _scale => keyHeight / 44;

  Widget _key(
    String label,
    VoidCallback onTap, {
    IconData? icon,
    Color? color,
    Color? textColor,
    double fontSize = 18,
    int flex = 3,
    bool popup = false,
    double? height, // overrides keyHeight (used by the tall Enter key)
  }) {
    final Widget keyBody = Material(
      color: color ?? Colors.white,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        canRequestFocus: false,
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: SizedBox(
          height: height ?? keyHeight,
          child: Center(
            child:
                icon != null
                    ? Icon(
                      icon,
                      size: 22 * _scale,
                      color: textColor ?? Colors.black87,
                    )
                    : FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        label,
                        maxLines: 1,
                        textScaler: TextScaler.noScaling,
                        style: TextStyle(
                          fontSize: fontSize * _scale,
                          fontWeight: FontWeight.w600,
                          color: textColor ?? Colors.black87,
                        ),
                      ),
                    ),
          ),
        ),
      ),
    );

    return Expanded(
      flex: flex,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
        child:
            popup
                ? _KeyPopup(
                  label: label,
                  color: _popupColor, // light gray popup
                  textColor: textColor ?? Colors.black87,
                  child: keyBody,
                )
                : keyBody,
      ),
    );
  }

  // Digits
  Widget _digit(String k) =>
      _key(k, () => onKey(k), fontSize: 21, flex: 3, popup: true);

  // Side letters
  Widget _letter(String k, {int flex = 2}) => _key(
    k,
    () => onKey(k),
    color: _letterColor,
    textColor: primaryColor,
    fontSize: 15,
    flex: flex,
    popup: true,
  );

  Widget _spacer() => const Expanded(flex: 2, child: SizedBox());

  // Row 1 left slot: HP in normal mode, empty in amountMode.
  Widget _hpOrIKey() {
    if (amountMode) return _spacer();
    return _letter('HP');
  }

  Widget _backspace() => _key(
    '',
    onBackspace,
    icon: Icons.backspace_outlined,
    color: _actionColor,
    flex: 2,
  );

  @override
  Widget build(BuildContext context) {
    return Container(
      color: _background,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Row 1: [HP]  1  2  3  Back
            Row(
              children: [
                _hpOrIKey(),
                _digit('1'),
                _digit('2'),
                _digit('3'),
                _backspace(),
              ],
            ),

            // Row 2: [AP / i]  4  5  6  V
            Row(
              children: [
                amountMode
                    ? _key(
                      'Fill',
                      () => onKey('i'),
                      color: _letterColor,
                      textColor: primaryColor,
                      fontSize: 15,
                      flex: 2,
                    )
                    : _letter('AP'),
                _digit('4'),
                _digit('5'),
                _digit('6'),
                amountMode ? _spacer() : _letter('V'),
              ],
            ),

            // Rows 3-4:
            // Left (flex 11): [H, 7, 8, 9] on row 3; [E, 0, SPACE] on row 4
            // Right (flex 2): tall ENTER spanning rows 3-4
            Row(
              children: [
                Expanded(
                  flex: 11, // 2 + 3 + 3 + 3
                  child: Column(
                    children: [
                      Row(
                        children: [
                          amountMode ? _spacer() : _letter('H'),
                          _digit('7'),
                          _digit('8'),
                          _digit('9'),
                        ],
                      ),
                      Row(
                        children: [
                          amountMode
                              ? const Expanded(flex: 4, child: SizedBox())
                              : _letter('E', flex: 4),
                          _key(
                            '0',
                            () => onKey('0'),
                            fontSize: 21,
                            flex: 9,
                            popup: true,
                          ),
                          _key(
                            'SPACE',
                            onSpace,
                            color: _actionColor,
                            textColor: Colors.black,
                            fontSize: 15,
                            flex: 9,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                _key(
                  '',
                  onEnter,
                  icon: Icons.keyboard_return,
                  color: primaryColor,
                  textColor: Colors.white,
                  flex: 2,
                  // two key rows (each keyHeight + 4 padding) minus own 4 padding
                  height: keyHeight * 2 + 2,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _KeyPopup extends StatefulWidget {
  const _KeyPopup({
    required this.label,
    required this.child,
    required this.color,
    required this.textColor,
  });

  final String label;
  final Widget child;
  final Color color;
  final Color textColor;

  @override
  State<_KeyPopup> createState() => _KeyPopupState();
}

class _KeyPopupState extends State<_KeyPopup> {
  OverlayEntry? _entry;

  void _show() {
    _hide();
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.attached) return;

    final pos = box.localToGlobal(Offset.zero);
    final size = box.size;
    final screenW = MediaQuery.of(context).size.width;

    const double popW = 56;
    const double popH = 64;

    // Centered above the key, clamped inside the screen.
    final double left = (pos.dx + size.width / 2 - popW / 2).clamp(
      4.0,
      screenW - popW - 4,
    );
    final double top = pos.dy - popH - 4;

    _entry = OverlayEntry(
      builder:
          (_) => Positioned(
            left: left,
            top: top,
            width: popW,
            height: popH,
            child: IgnorePointer(
              child: Material(
                color: widget.color,
                elevation: 6,
                borderRadius: BorderRadius.circular(12),
                child: Center(
                  child: Text(
                    widget.label,
                    textScaler: TextScaler.noScaling,
                    style: TextStyle(
                      fontSize: widget.label.length > 1 ? 24 : 30,
                      fontWeight: FontWeight.w600,
                      color: widget.textColor,
                    ),
                  ),
                ),
              ),
            ),
          ),
    );
    Overlay.of(context, rootOverlay: true).insert(_entry!);
  }

  void _hide() {
    _entry?.remove();
    _entry = null;
  }

  @override
  void dispose() {
    _hide();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => _show(),
      onPointerUp: (_) => _hide(),
      onPointerCancel: (_) => _hide(),
      child: widget.child,
    );
  }
}
