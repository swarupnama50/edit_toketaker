import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:token_taker/auto_encrypt.dart';
import 'package:token_taker/saved_tokens.dart';
import 'package:token_taker/second_screen.dart';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'dart:convert';
import 'dart:async';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:token_taker/payment_dialog.dart';
import 'package:token_taker/values_screen.dart';
import 'package:token_taker/keyboard.dart';
import 'package:token_taker/top_snack.dart';
import 'package:token_taker/settings_screen.dart';
import 'package:token_taker/pastetokendata.dart';
import 'package:token_taker/draft.dart';
import 'package:token_taker/device_images.dart';
import 'package:token_taker/vault.dart';
import 'package:token_taker/app_menu.dart';
import 'package:token_taker/edge_swipe.dart';

class FirstScreen extends StatefulWidget {
  const FirstScreen({super.key});

  @override
  State<FirstScreen> createState() => _FirstScreenState();
}

class _FirstScreenState extends State<FirstScreen> with WidgetsBindingObserver {
  bool isTRMode = false;
  bool _modeLoaded = false;

  Timer? _workingSaveTimer;

  static const String _workingStateKey = 'token_taker_current_working_state';
  static const String _lastGalleryViewedKey = 'token_taker_last_gallery_viewed';
  static const Color _pageColor = Color(0xFFF5F6F8);
  static const Color _primaryColor = Color(0xFF2878D0);
  static const Color _borderColor = Color(0xFFD5D9E0);
  static const TextStyle _headerStyle = TextStyle(
    fontSize: 12, // same size as before
    fontWeight: FontWeight.w800, // was w700
    letterSpacing: 1,
    color: Color(0xFF1B4F8F), // navy blue
  );

  // ===== In-app keyboard (NEW) =====
  final KeyboardTalkback _talkback = KeyboardTalkback();
  // Num and amount boxes always use the app keyboard.
  static const bool _useCustomKeyboard = true;
  final ValueNotifier<bool> _customKbVisible = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _kbAmountMode = ValueNotifier<bool>(false);

  Timer? _autoTrTimer;

  // Remembers the last text length of each Num box (to know typing vs deleting).
  final Map<TextEditingController, int> _lastNumLen = {};

  // V pressed in an empty Num box: 45 in the row above becomes 45V.
  bool _applyVToRowAbove(int index) {
    if (index <= 0 || index >= numControllers.length) return false;

    final aboveCtrl = numControllers[index - 1];
    final above = aboveCtrl.text.trim().toUpperCase();

    // Only a plain 2-digit number can become 45V.
    if (!RegExp(r'^\d{2}$').hasMatch(above)) return false;

    final newValue = '${above}V';
    aboveCtrl.value = TextEditingValue(
      text: newValue,
      selection: TextSelection.collapsed(offset: newValue.length),
    );
    _lastNumLen[aboveCtrl] = newValue.length;

    checkDuplicateNumber(newValue, index - 1);
    return true;
  }

  String _todayKey() {
    final n = DateTime.now();
    return '${n.year}-${n.month}-${n.day}';
  }

  Future<void> _autoEncrypt() async {
    final done = await AutoEncrypt.run();
    // Show the message only if this screen is on top.
    if (!mounted || done == 0) return;
    if (ModalRoute.of(context)?.isCurrent ?? false) {
      _showAppSnackBar('$done ${done == 1 ? 'image' : 'images'} encrypted.');
    }
  }

  Future<void> _setModeAutomatically(bool tr, String message) async {
    if (!mounted) return;

    setState(() {
      if (tr) {
        _convertAmountsForTRMode();
      } else {
        _convertAmountsForFRSRMode();
      }
      isTRMode = tr;
    });
    _resetHistory();

    await _saveMode(tr);
    _scheduleWorkingSave();

    if (!mounted) return;

    _showAppSnackBar(message);
  }

  bool _checkingAutoTr = false;
  bool _saving = false;
  final GlobalKey _bottomBarKey = GlobalKey();

  Future<void> _checkAutoTrSchedule() async {
    if (_checkingAutoTr || !_modeLoaded || !mounted) return;
    _checkingAutoTr = true;

    try {
      final prefs = await SharedPreferences.getInstance();
      final autoTrOn =
          prefs.getBool(SettingsKeys.autoTrEnabled) ??
          SettingsKeys.autoTrDefaultEnabled;
      if (!autoTrOn) {
        return;
      }

      final startMinutes =
          (prefs.getInt(SettingsKeys.autoTrHour) ??
                  SettingsKeys.autoTrDefaultHour) *
              60 +
          (prefs.getInt(SettingsKeys.autoTrMinute) ??
              SettingsKeys.autoTrDefaultMinute);

      final now = DateTime.now();
      final nowMinutes = now.hour * 60 + now.minute;
      final today = _todayKey();

      final lastOn = prefs.getString(SettingsKeys.autoTrLastOn);
      final pendingOff = prefs.getBool(SettingsKeys.autoTrPendingOff) ?? false;

      if (pendingOff &&
          (nowMinutes >= SettingsKeys.autoTrEndMinutes || lastOn != today)) {
        await prefs.setBool(SettingsKeys.autoTrPendingOff, false);
        if (isTRMode) {
          await _setModeAutomatically(false, 'TR mode turned off (FR, SR)');
        }
      }

      if (nowMinutes >= startMinutes &&
          nowMinutes < SettingsKeys.autoTrEndMinutes &&
          lastOn != today) {
        await prefs.setString(SettingsKeys.autoTrLastOn, today);
        await prefs.setBool(SettingsKeys.autoTrPendingOff, true);
        if (!isTRMode) {
          await _setModeAutomatically(true, 'TR mode turned on');
        }
      }
    } finally {
      _checkingAutoTr = false;
    }
  }

  bool _restoringWorkingState = false;

  final List<int> allowedValues = List.generate(20, (i) => (i + 1) * 5);
  final List<TextEditingController> numControllers = [];
  final List<TextEditingController> frControllers = [];
  final List<TextEditingController> srControllers = [];
  final List<FocusNode> numFocusNodes = [];
  final List<FocusNode> frFocusNodes = [];
  final List<FocusNode> srFocusNodes = [];
  final Set<int> warnedDuplicateRows = {};
  final Map<TextEditingController, bool> _numberWasEmpty = {};
  final ValueNotifier<int> amountRevision = ValueNotifier<int>(0);
  final FocusNode _undoFocus = FocusNode(canRequestFocus: false);
  final FocusNode _redoFocus = FocusNode(canRequestFocus: false);
  final TextEditingController nameController = TextEditingController();
  final ScrollController _listScroll = ScrollController();
  final FocusNode _snackCancelFocus = FocusNode(canRequestFocus: false);
  final FocusNode _snackPasteFocus = FocusNode(canRequestFocus: false);

  // ================= UNDO / REDO =================

  static const int _maxHistory = 50;

  final List<String> _undoStack = [];
  final List<String> _redoStack = [];
  String _currentSnap = '[]';
  Timer? _historyTimer;
  bool _applyingHistory = false;

  String _buildSnapshot() {
    final rows = <Map<String, String>>[];

    for (int i = 0; i < numControllers.length; i++) {
      final num = numControllers[i].text.trim();
      final fr = frControllers[i].text.trim();
      final sr = srControllers[i].text.trim();

      if (num.isNotEmpty || fr.isNotEmpty || sr.isNotEmpty) {
        rows.add({'num': num, 'fr': fr, 'sr': sr});
      }
    }

    return jsonEncode(rows);
  }

  // Rows whose TR amount was moved from the FR box.
  final Set<TextEditingController> _trFromFr = {};

  // FR amounts hidden when switching to TR mode (row had both FR and SR).
  final Map<TextEditingController, String> _hiddenFr = {};

  // Switching to TR mode:
  // FR only   -> FR amount goes to TR (remembered, so it returns to FR later)
  // SR only   -> SR amount stays as TR
  // FR and SR -> SR amount stays as TR, FR is remembered and returns later
  void _convertAmountsForTRMode() {
    _trFromFr.clear();
    _hiddenFr.clear();

    for (int i = 0; i < numControllers.length; i++) {
      final fr = frControllers[i].text.trim();
      final sr = srControllers[i].text.trim();

      if (fr.isEmpty) continue;

      if (sr.isEmpty) {
        // FR only -> becomes TR, goes back to FR later
        srControllers[i].text = fr;
        _trFromFr.add(srControllers[i]);
      } else {
        // FR and SR -> SR stays as TR, remember FR so it can come back
        _hiddenFr[srControllers[i]] = fr;
      }

      frControllers[i].clear();
    }

    warnedDuplicateRows.clear();
    amountRevision.value++;
  }

  // ================= IN-APP KEYBOARD (NEW) =================
  // Which box currently has focus: 'num', 'fr' or 'sr' (sr also means TR).
  ({String type, int index})? _focusedField() {
    for (int i = 0; i < numFocusNodes.length; i++) {
      if (numFocusNodes[i].hasFocus) return (type: 'num', index: i);
      if (frFocusNodes[i].hasFocus) return (type: 'fr', index: i);
      if (srFocusNodes[i].hasFocus) return (type: 'sr', index: i);
    }
    return null;
  }

  TextEditingController _controllerFor(String type, int i) {
    if (type == 'num') return numControllers[i];
    if (type == 'fr') return frControllers[i];
    return srControllers[i];
  }

  void _onKeyboardKey(String key) {
    final f = _focusedField();
    if (f == null) return;

    final c = _controllerFor(f.type, f.index);

    // V in an empty Num box fixes the row above (45 -> 45V).
    if (f.type == 'num' && key == 'V' && c.text.isEmpty) {
      if (_applyVToRowAbove(f.index)) _talkback.say('value');
      return;
    }

    if (f.type == 'num') {
      final next = NumKeyboardRules.applyKey(c.text, key);
      if (next == null) return;

      c.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: next.length),
      );
      _talkback.speakNum(next);
      _onNumChanged(f.index, next);
    } else {
      final next = AmountKeyboardRules.applyKey(c.text, key);
      if (next == null) return;

      c.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: next.length),
      );
      _talkback.speakAmount(next);
      _onAmountChanged(f.index, next, f.type == 'fr');
    }
  }

  // Same work the amount boxes' onChanged does.
  void _onAmountChanged(int index, String val, bool isFr) {
    final controller = isFr ? frControllers[index] : srControllers[index];

    if (val.endsWith(' ')) {
      handleSpaceInput(controller, val, index, isFr ? 'fr' : 'sr');
    } else {
      handleAmountWithI(controller, val, index, isFr);
    }
  }

  void _updateCustomKeyboardVisibility() {
    final numFocus = numFocusNodes.any((n) => n.hasFocus);
    final amountFocus =
        frFocusNodes.any((n) => n.hasFocus) ||
        srFocusNodes.any((n) => n.hasFocus);

    final show = _useCustomKeyboard && (numFocus || amountFocus);
    _kbAmountMode.value = amountFocus && !numFocus;

    if (_customKbVisible.value == show) return;
    _customKbVisible.value = show;

    // Keep the focused row visible after the list shrinks.
    if (show) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final f = _focusedField();
        if (f == null) return;
        final node =
            f.type == 'num'
                ? numFocusNodes[f.index]
                : f.type == 'fr'
                ? frFocusNodes[f.index]
                : srFocusNodes[f.index];
        final ctx = node.context;
        if (ctx != null && ctx.mounted) {
          Scrollable.ensureVisible(
            ctx,
            duration: const Duration(milliseconds: 150),
          );
        }
      });
    }
  }

  void _onKeyboardBackspace() {
    final f = _focusedField();
    if (f == null) return;

    final c = _controllerFor(f.type, f.index);

    if (c.text.isEmpty) {
      handleBackspace(c, f.index, f.type); // same as device keyboard
      return;
    }

    final t = c.text.substring(0, c.text.length - 1);
    c.value = TextEditingValue(
      text: t,
      selection: TextSelection.collapsed(offset: t.length),
    );
    if (f.type == 'num') _onNumChanged(f.index, t);
  }

  // SPACE: same as pressing Space on the device keyboard.
  void _onKeyboardSpace() {
    final f = _focusedField();
    if (f == null) return;

    if (f.type == 'num') {
      final value = numControllers[f.index].text.trim().toUpperCase();

      // Do not navigate when the Num box contains an incomplete value.
      if (value.isNotEmpty && !isValidCompletedNumber(value)) return;

      if (value.isNotEmpty) {
        checkDuplicateNumber(value, f.index);
      }
    }

    moveToNextField(f.index, f.type);
  }

  // ENTER: same as the device keyboard's Enter action.
  void _onKeyboardEnter() {
    final f = _focusedField();
    if (f == null) return;

    if (f.type == 'num') {
      final value = numControllers[f.index].text.trim().toUpperCase();
      if (!isValidCompletedNumber(value)) return;
      checkDuplicateNumber(value, f.index);
      moveToNextAmount(f.index, 'num');
    } else if (f.type == 'fr') {
      moveToNextAmount(f.index, 'fr');
    } else {
      moveToNextAmount(f.index, isTRMode ? 'tr' : 'sr');
    }
  }

  // Same work the Num box's onChanged used to do.
  void _onNumChanged(int index, String val, {bool autoJump = true}) {
    if (index >= numControllers.length) return;

    final ctrl = numControllers[index];
    final value = val.trim().toUpperCase();

    // Jump only while typing, not while deleting.
    final grew = val.length > (_lastNumLen[ctrl] ?? 0);
    _lastNumLen[ctrl] = val.length;

    if (value.length >= 2 && isValidCompletedNumber(value)) {
      checkDuplicateNumber(value, index);
    } else {
      warnedDuplicateRows.remove(index);
    }

    if (val.endsWith(' ')) {
      handleSpaceInput(ctrl, val, index, 'num');
      return;
    }

    if (val.isEmpty) {
      compactRowsAfterDelete(index);
      return;
    }

    // Complete number (45, 4H, AP, 45V ...) -> jump to the Num box below.
    if (autoJump && grew && isValidCompletedNumber(value)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (index >= numControllers.length) return;
        if (!numFocusNodes[index].hasFocus) return;
        moveToNextNum(index);
      });
    }
  }

  // Switching back to FR, SR mode:
  // TR amounts that came from FR go back to FR.
  // Hidden FR amounts are restored. All other TR amounts stay in SR.
  void _convertAmountsForFRSRMode() {
    for (int i = 0; i < numControllers.length; i++) {
      final tr = srControllers[i].text.trim();

      if (tr.isNotEmpty && _trFromFr.contains(srControllers[i])) {
        frControllers[i].text = tr;
        srControllers[i].clear();
      } else {
        final hidden = _hiddenFr[srControllers[i]];
        if (hidden != null && hidden.isNotEmpty) {
          frControllers[i].text = hidden;
        }
      }
    }

    _trFromFr.clear();
    _hiddenFr.clear();
    warnedDuplicateRows.clear();
    amountRevision.value++;
  }

  void _scheduleHistoryRecord() {
    if (_applyingHistory) return;

    _historyTimer?.cancel();
    _historyTimer = Timer(const Duration(milliseconds: 500), _recordHistory);
  }

  void _recordHistory() {
    _historyTimer?.cancel();
    _historyTimer = null;

    if (_applyingHistory) return;

    final snap = _buildSnapshot();
    if (snap == _currentSnap) return;

    _undoStack.add(_currentSnap);
    if (_undoStack.length > _maxHistory) {
      _undoStack.removeAt(0);
    }

    _currentSnap = snap;
    _redoStack.clear();

    amountRevision.value++;
  }

  // Call when a different token is loaded or the list is cleared.
  void _resetHistory() {
    _historyTimer?.cancel();
    _historyTimer = null;
    _undoStack.clear();
    _redoStack.clear();
    _currentSnap = _buildSnapshot();

    amountRevision.value++;
  }

  void _applySnapshot(String snap) {
    final previousFocus = FocusManager.instance.primaryFocus;
    _applyingHistory = true;

    try {
      final rows =
          (jsonDecode(snap) as List<dynamic>)
              .map((item) => Map<String, dynamic>.from(item as Map))
              .toList();

      while (numControllers.length < rows.length + 1 &&
          numControllers.length < 200) {
        addNewRow();
      }

      for (final c in numControllers) {
        c.clear();
      }
      for (final c in frControllers) {
        c.clear();
      }
      for (final c in srControllers) {
        c.clear();
      }

      for (int i = 0; i < rows.length && i < numControllers.length; i++) {
        numControllers[i].text = rows[i]['num'] as String? ?? '';
        frControllers[i].text = rows[i]['fr'] as String? ?? '';
        srControllers[i].text = rows[i]['sr'] as String? ?? '';
      }

      warnedDuplicateRows.clear();
      _currentSnap = snap;
    } finally {
      _applyingHistory = false;
    }

    if (mounted) setState(() {});
    amountRevision.value++;
    _scheduleWorkingSave();

    // Keep the keyboard open on the field the user was typing in.
    if (previousFocus != null && previousFocus.canRequestFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) previousFocus.requestFocus();
      });
    }
  }

  void _undo() {
    _recordHistory(); // save any pending typing first

    if (_undoStack.isEmpty) return;

    _redoStack.add(_currentSnap);
    _applySnapshot(_undoStack.removeLast());
  }

  void _redo() {
    _recordHistory();

    if (_redoStack.isEmpty) return;

    _undoStack.add(_currentSnap);
    if (_undoStack.length > _maxHistory) {
      _undoStack.removeAt(0);
    }
    _applySnapshot(_redoStack.removeLast());
  }

  final DraftManager _draftManager = DraftManager();

  // What was on screen when an auto draft was opened.
  String? _loadedAutoState;

  String _draftState() =>
      jsonEncode([nameController.text.trim(), isTRMode, _currentRows()]);

  // Non-empty rows, used when saving a draft.
  List<Map<String, String>> _currentRows() {
    final rows = <Map<String, String>>[];

    for (int i = 0; i < numControllers.length; i++) {
      final num = numControllers[i].text.trim();
      final fr = frControllers[i].text.trim();
      final sr = srControllers[i].text.trim();

      if (num.isNotEmpty || fr.isNotEmpty || sr.isNotEmpty) {
        rows.add({
          'num': num,
          'fr': fr,
          'sr': sr,
          'hfr': _hiddenFr[srControllers[i]] ?? '',
          'trf': _trFromFr.contains(srControllers[i]) ? '1' : '',
        });
      }
    }

    return rows;
  }

  bool _hasCurrentData() {
    final name = nameController.text.trim();
    return name.isNotEmpty ||
        numControllers.any((c) => c.text.trim().isNotEmpty) ||
        frControllers.any((c) => c.text.trim().isNotEmpty) ||
        srControllers.any((c) => c.text.trim().isNotEmpty);
  }

  int _todayReceiptCount = 0;
  double _discountPercent = 0;
  int _discountMinTotal = 0;
  int _roundStep = SettingsKeys.discountRoundStepDefault;
  bool _edgeSwipe = true;

  Future<void> _copyTokenData() async {
    final lines = <String>[];

    if (isTRMode) {
      lines.add('Num      TR');
    } else {
      lines.add('Num      FR      SR');
    }

    for (int i = 0; i < numControllers.length; i++) {
      final num = numControllers[i].text.trim();
      final fr = frControllers[i].text.trim();
      final sr = srControllers[i].text.trim();

      if (num.isEmpty && fr.isEmpty && sr.isEmpty) continue;

      if (isTRMode) {
        final amount = sr.isEmpty ? 'x' : sr;
        lines.add('${num.padRight(9)}${amount.padRight(8)}');
      } else {
        final frAmount = fr.isEmpty ? 'x' : fr;
        final srAmount = sr.isEmpty ? 'x' : sr;

        lines.add(
          '${num.padRight(9)}'
          '${frAmount.padRight(8)}'
          '$srAmount',
        );
      }
    }

    // Use exactly the same calculation as the displayed total.
    final total = getTotalAmount();

    lines.add('');
    lines.add('Total- $total');

    await Clipboard.setData(ClipboardData(text: lines.join('\n')));

    if (!mounted) return;

    _showAppSnackBar('Copied token data');
  }

  Future<void> _loadTodayReceiptCount() async {
    try {
      final prefs = await SharedPreferences.getInstance();

      int? lastViewed = prefs.getInt(_lastGalleryViewedKey);

      // First launch: don't count receipts saved before this feature.
      if (lastViewed == null) {
        lastViewed = DateTime.now().millisecondsSinceEpoch;
        await prefs.setInt(_lastGalleryViewedKey, lastViewed);
      }

      final appDir = await getApplicationDocumentsDirectory();
      final directory = Directory('${appDir.path}/saved_receipts');

      int count = 0;

      if (await directory.exists()) {
        for (final file in directory.listSync().whereType<File>()) {
          if (!file.path.toLowerCase().endsWith('.jpg')) continue;

          final modified = await file.lastModified();

          if (modified.millisecondsSinceEpoch > lastViewed) {
            count++;
          }
        }
      }

      if (mounted) {
        setState(() {
          _todayReceiptCount = count;
        });
      }
    } catch (e) {
      debugPrint('Could not count new receipts: $e');
    }
  }

  Future<void> _toggleMode() async {
    final newMode = !isTRMode;

    setState(() {
      if (newMode) {
        _convertAmountsForTRMode();
      } else {
        _convertAmountsForFRSRMode();
      }
      isTRMode = newMode;
    });
    _resetHistory();
    await _saveMode(newMode);
    _scheduleWorkingSave();
  }

  Future<void> showSettingsDialog() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder:
            (_) => SettingsScreen(
              talkback: _talkback.enabled,
              onTalkbackChanged: _talkback.setEnabled,
              onAutoTrChanged: _checkAutoTrSchedule,
              showMessage: _showAppSnackBar,
            ),
      ),
    );
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _discountPercent = SettingsKeys.activeDiscount(prefs);
      _discountMinTotal = prefs.getInt(SettingsKeys.discountMinTotal) ?? 0;
      _roundStep =
          prefs.getInt(SettingsKeys.discountRoundStep) ??
          SettingsKeys.discountRoundStepDefault;
      _edgeSwipe = prefs.getBool(SettingsKeys.edgeSwipeGallery) ?? true;
    });
  }

  Future<void> _refreshDrafts() async {
    await _draftManager.load();
    if (mounted) setState(() {});
  }

  Future<void> _purgeExpiredDrafts() async {
    if (await _draftManager.deleteExpired() && mounted) {
      setState(() {});
    }
  }

  // ================= AUTO-SAVE CURRENT TOKEN =================

  void _scheduleWorkingSave() {
    if (_restoringWorkingState) return;
    _scheduleHistoryRecord();

    _workingSaveTimer?.cancel();

    _workingSaveTimer = Timer(const Duration(milliseconds: 400), () {
      if (mounted) {
        _saveWorkingState();
      }
    });
  }

  Future<void> _saveWorkingState() {
    if (_restoringWorkingState) return Future<void>.value();

    final rows = <Map<String, String>>[];

    for (int i = 0; i < numControllers.length; i++) {
      rows.add({
        'num': numControllers[i].text,
        'fr': frControllers[i].text,
        'sr': srControllers[i].text,
        'hfr': _hiddenFr[srControllers[i]] ?? '',
        'trf': _trFromFr.contains(srControllers[i]) ? '1' : '',
      });
    }

    final state = <String, dynamic>{
      'name': nameController.text,
      'isTRMode': isTRMode,
      'rows': rows,
      'updatedAt': DateTime.now().millisecondsSinceEpoch,
    };

    final encodedState = jsonEncode(state);

    _workingSaveQueue = _workingSaveQueue.then((_) async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_workingStateKey, encodedState);
    });

    return _workingSaveQueue;
  }

  Future<void> _restoreWorkingState(bool savedMode) async {
    final prefs = await SharedPreferences.getInstance();

    final saved = prefs.getString(_workingStateKey);

    if (!mounted) return;

    if (saved == null || saved.isEmpty) {
      setState(() {
        isTRMode = savedMode;
        _modeLoaded = true;
      });
      return;
    }

    try {
      final decoded = jsonDecode(saved) as Map<String, dynamic>;

      final rows =
          (decoded['rows'] as List<dynamic>? ?? [])
              .map((item) => Map<String, dynamic>.from(item as Map))
              .toList();

      _restoringWorkingState = true;

      // Ignore blank rows at the end, so old saved extras are dropped too.
      while (rows.isNotEmpty &&
          (rows.last['num'] as String? ?? '').trim().isEmpty &&
          (rows.last['fr'] as String? ?? '').trim().isEmpty &&
          (rows.last['sr'] as String? ?? '').trim().isEmpty) {
        rows.removeLast();
      }

      // Filled rows + exactly one blank row below.
      final requiredRows = (rows.length + 1).clamp(1, 200);

      while (numControllers.length < requiredRows) {
        addNewRow();
      }

      for (final controller in numControllers) {
        controller.clear();
      }

      for (final controller in frControllers) {
        controller.clear();
      }

      for (final controller in srControllers) {
        controller.clear();
      }

      for (int i = 0; i < rows.length && i < numControllers.length; i++) {
        numControllers[i].text = rows[i]['num'] as String? ?? '';
        frControllers[i].text = rows[i]['fr'] as String? ?? '';
        srControllers[i].text = rows[i]['sr'] as String? ?? '';
      }

      // Restore FR amounts that were hidden while in TR mode.
      _hiddenFr.clear();
      _trFromFr.clear();
      for (int i = 0; i < rows.length && i < srControllers.length; i++) {
        if (rows[i]['trf'] == '1') _trFromFr.add(srControllers[i]);
        final hfr = rows[i]['hfr'] as String? ?? '';
        if (hfr.isNotEmpty) _hiddenFr[srControllers[i]] = hfr;
      }

      nameController.text = decoded['name'] as String? ?? '';

      setState(() {
        isTRMode = decoded['isTRMode'] as bool? ?? savedMode;
        _modeLoaded = true;
        amountRevision.value++;
      });
    } catch (_) {
      // If the saved state is invalid, start with an empty list.
      if (mounted) {
        setState(() {
          isTRMode = savedMode;
          _modeLoaded = true;
        });
      }
    } finally {
      _restoringWorkingState = false;
      _resetHistory();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkAutoTrSchedule();
      _purgeExpiredDrafts();
      _autoEncrypt();
    }
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _workingSaveTimer?.cancel();
      _saveWorkingState();
    }
  }

  Future<void> pasteTokenData() async {
    // Capture keyboard state before anything changes it.
    // (Also counts the in-app keyboard.)
    final keyboardWasOpen =
        MediaQuery.of(context).viewInsets.bottom > 0 || _customKbVisible.value;
    final previousFocus = FocusManager.instance.primaryFocus;

    final clipboardData = await Clipboard.getData(Clipboard.kTextPlain);
    final rawText = clipboardData?.text;

    if (rawText == null || rawText.trim().isEmpty) return;

    final parsedRows = PasteTokenData.parse(rawText, isTRMode: isTRMode);

    if (parsedRows.isEmpty || !mounted) return;

    // If the list already has entries, ask before pasting more.
    if (numControllers.any((c) => c.text.trim().isNotEmpty)) {
      final confirmed = await PasteTokenData.confirm(
        context,
        parsedRows.length,
        cancelFocus: _snackCancelFocus,
        pasteFocus: _snackPasteFocus,
        aboveKey: _bottomBarKey,
      );

      if (!mounted) return;

      if (!confirmed) {
        // Cancelled or timed out: put the cursor/keyboard back as it was.
        _restoreKeyboardAfterPaste(keyboardWasOpen, previousFocus, false);
        return;
      }
    }

    int startIndex = numControllers.indexWhere(
      (controller) => controller.text.trim().isEmpty,
    );

    if (startIndex == -1) startIndex = numControllers.length;

    while (numControllers.length < startIndex + parsedRows.length &&
        numControllers.length < 200) {
      addNewRow();
    }

    final availableRows = numControllers.length - startIndex;
    final rowsToPaste =
        parsedRows.length < availableRows ? parsedRows.length : availableRows;

    setState(() {
      for (int i = 0; i < rowsToPaste; i++) {
        final rowIndex = startIndex + i;
        final row = parsedRows[i];

        numControllers[rowIndex].text = row['num'] ?? '';
        frControllers[rowIndex].text = isTRMode ? '' : (row['fr'] ?? '');
        srControllers[rowIndex].text = row['sr'] ?? '';
      }

      amountRevision.value++;
    });

    _scheduleWorkingSave();

    // Keyboard open -> focus the last empty Num box. Closed -> stay closed.
    _restoreKeyboardAfterPaste(keyboardWasOpen, previousFocus, true);
  }

  void _restoreKeyboardAfterPaste(
    bool keyboardWasOpen,
    FocusNode? previousFocus,
    bool goToEmptyNum,
  ) {
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;

      // Keyboard was closed: keep it closed.
      if (!keyboardWasOpen) {
        hideKeyboard();
        return;
      }

      // Cancel: go back to the field the user was in.
      if (!goToEmptyNum) {
        if (previousFocus != null && previousFocus.canRequestFocus) {
          FocusScope.of(context).requestFocus(previousFocus);
          if (!_useCustomKeyboard) {
            SystemChannels.textInput.invokeMethod('TextInput.show');
          }
        }
        return;
      }

      // Paste: the last empty Num row may not be built yet (lazy list).
      // Scroll to the bottom, wait for it to be built, then focus it.
      for (int attempt = 0; attempt < 3; attempt++) {
        if (_listScroll.hasClients) {
          _listScroll.jumpTo(_listScroll.position.maxScrollExtent);
        }
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted) return;
      }

      final emptyIndex = numControllers.indexWhere(
        (c) => c.text.trim().isEmpty,
      );
      if (emptyIndex == -1) return;

      final node = numFocusNodes[emptyIndex];

      if (node.canRequestFocus) {
        FocusScope.of(context).requestFocus(node);
        if (!_useCustomKeyboard) {
          SystemChannels.textInput.invokeMethod('TextInput.show');
        }
      }
    });
  }

  Future<void> _saveCurrentDraft() async {
    if (!_hasCurrentData()) return;

    await _draftManager.save(
      name: nameController.text,
      isTRMode: isTRMode,
      rows: _currentRows(),
    );

    if (mounted) setState(() {});
  }

  void _clearCurrentToken() {
    hideKeyboard();

    for (final controller in numControllers) {
      controller.clear();
    }

    for (final controller in frControllers) {
      controller.clear();
    }

    for (final controller in srControllers) {
      controller.clear();
    }

    nameController.clear();
    warnedDuplicateRows.clear();
    _trFromFr.clear();
    _hiddenFr.clear();
    _draftManager.activeDraftId = null;
    _resetHistory();

    amountRevision.value++;

    if (mounted) setState(() {});
    _scheduleWorkingSave();
  }

  Future<void> _createNewToken() async {
    hideKeyboard();

    // Save a draft only when at least one Num field contains text.
    if (_hasCurrentData()) {
      await _saveCurrentDraft();
    }

    if (!mounted) return;

    _clearCurrentToken();

    _showAppSnackBar('Saved to Draft', duration: const Duration(seconds: 1));
  }

  Future<void> _openDraft(Map<String, dynamic> draft) async {
    final targetId = draft['id'] as String?;

    // Save the current list only if it is different from the selected draft.
    // If the selected draft is already open, save its latest changes
    // and keep the current screen as it is.
    if (_draftManager.activeDraftId == targetId) {
      await _saveCurrentDraft();
      return;
    }

    // Save the current token before switching to another draft,
    // but don't copy an unchanged auto draft into Manual.
    if (_hasCurrentData() && _draftState() != _loadedAutoState) {
      await _saveCurrentDraft();
    }

    if (!mounted) return;

    // Keep the remaining existing _openDraft code here.

    final rows =
        (draft['rows'] as List<dynamic>? ?? [])
            .map((item) => Map<String, dynamic>.from(item as Map))
            .toList();

    hideKeyboard();

    // Clear existing data.
    for (final controller in numControllers) {
      controller.clear();
    }

    for (final controller in frControllers) {
      controller.clear();
    }

    for (final controller in srControllers) {
      controller.clear();
    }

    // Ensure there are enough rows for the selected draft.
    while (numControllers.length < rows.length + 1 &&
        numControllers.length < 200) {
      addNewRow();
    }

    final draftIsTR = draft['isTRMode'] as bool? ?? false;
    final stayInTR = isTRMode; // TR is on right now

    setState(() {
      isTRMode = stayInTR || draftIsTR;
      nameController.text = draft['name'] as String? ?? '';
      _draftManager.activeDraftId = draft['id'] as String?;
      _trFromFr.clear();
      _hiddenFr.clear();

      for (int i = 0; i < rows.length && i < numControllers.length; i++) {
        numControllers[i].text = rows[i]['num'] as String? ?? '';
        frControllers[i].text = rows[i]['fr'] as String? ?? '';
        srControllers[i].text = rows[i]['sr'] as String? ?? '';

        // Bring back the FR details saved with a TR draft.
        if (rows[i]['trf'] == '1') _trFromFr.add(srControllers[i]);
        final hfr = rows[i]['hfr'] as String? ?? '';
        if (hfr.isNotEmpty) _hiddenFr[srControllers[i]] = hfr;
      }

      // FR, SR draft opened while TR is on: move the amounts to TR.
      if (stayInTR && !draftIsTR) _convertAmountsForTRMode();

      warnedDuplicateRows.clear();
      amountRevision.value++;
    });
    _resetHistory();

    if (draft['auto'] == true) {
      _draftManager.activeDraftId = null;
      _loadedAutoState = _draftState();
    } else {
      _loadedAutoState = null;
    }

    await _saveMode(isTRMode);
    _scheduleWorkingSave();
  }

  Future<void> _openDraftsList() async {
    hideKeyboard();

    await _draftManager.load();
    if (!mounted) return;

    await DraftsDialog.show(
      context,
      manager: _draftManager,
      onOpen: _openDraft,
      onChanged: () {
        if (mounted) setState(() {});
      },
    );
  }

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addObserver(this);
    _talkback.init();
    addNewRow();
    _loadMode();
    _refreshDrafts();
    _loadTodayReceiptCount();

    // Check every 20 seconds while the app is open.
    _autoTrTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      _checkAutoTrSchedule();
      _purgeExpiredDrafts();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _autoEncrypt());
  }

  Future<void> _loadMode() async {
    final prefs = await SharedPreferences.getInstance();
    final savedMode = prefs.getBool('isTRMode') ?? false;

    _talkback.enabled =
        prefs.getBool(SettingsKeys.keyboardTalkback) ??
        SettingsKeys.keyboardTalkbackDefault;
    _discountPercent = SettingsKeys.activeDiscount(prefs);
    _discountMinTotal = prefs.getInt(SettingsKeys.discountMinTotal) ?? 0;
    _roundStep =
        prefs.getInt(SettingsKeys.discountRoundStep) ??
        SettingsKeys.discountRoundStepDefault;
    _edgeSwipe = prefs.getBool(SettingsKeys.edgeSwipeGallery) ?? true;
    if (!mounted) return;

    await _restoreWorkingState(savedMode);
    // Note the current mode the first time, so TR already on is counted.
    await TrHistory.record(isTRMode, onlyIfEmpty: true);
    await _checkAutoTrSchedule();
  }

  Future<void> _saveMode(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('isTRMode', value);
    await TrHistory.record(value); // for screenshot and download counts
  }

  void handleBackspace(
    TextEditingController controller,
    int rowIndex,
    String fieldType,
  ) {
    if (controller.text.isNotEmpty) return;

    FocusNode? previousFocus;
    TextEditingController? previousController;

    if (fieldType == 'num') {
      // Num -> previous row's amount box, skipping blank rows.
      for (int i = rowIndex - 1; i >= 0; i--) {
        if (!isFirstFilled(i)) continue;

        if (isTRMode) {
          if (srControllers[i].text.trim().isNotEmpty) {
            previousController = srControllers[i];
            previousFocus = srFocusNodes[i];
            break;
          }
        } else {
          if (srControllers[i].text.trim().isNotEmpty) {
            previousController = srControllers[i];
            previousFocus = srFocusNodes[i];
            break;
          }

          if (frControllers[i].text.trim().isNotEmpty) {
            previousController = frControllers[i];
            previousFocus = frFocusNodes[i];
            break;
          }
        }

        previousController = numControllers[i];
        previousFocus = numFocusNodes[i];
        break;
      }
    } else if (fieldType == 'sr') {
      if (isTRMode) {
        // TR -> same row's Num.
        previousController = numControllers[rowIndex];
        previousFocus = numFocusNodes[rowIndex];
      } else {
        // SR -> FR if filled; otherwise Num.
        if (frControllers[rowIndex].text.trim().isNotEmpty) {
          previousController = frControllers[rowIndex];
          previousFocus = frFocusNodes[rowIndex];
        } else {
          previousController = numControllers[rowIndex];
          previousFocus = numFocusNodes[rowIndex];
        }
      }
    } else if (fieldType == 'fr') {
      // FR -> same row's Num.
      previousController = numControllers[rowIndex];
      previousFocus = numFocusNodes[rowIndex];
    }

    if (previousController != null && previousFocus != null) {
      FocusScope.of(context).requestFocus(previousFocus);

      previousController.selection = TextSelection.collapsed(
        offset: previousController.text.length,
      );
    }
  }

  void hideKeyboard() {
    FocusManager.instance.primaryFocus?.unfocus();
    SystemChannels.textInput.invokeMethod('TextInput.hide');
  }

  // ================= SPACE NAVIGATION =================

  bool isValidCompletedNumber(String value) {
    return RegExp(r'^\d{2}$').hasMatch(value) ||
        RegExp(r'^\d[HE]$').hasMatch(value) ||
        RegExp(r'^\d{2}V$').hasMatch(value) ||
        value == 'AP' ||
        value == 'HP';
  }

  // From SR, jump to the next blank box below.
  // Priority inside a row: blank Num -> blank FR -> blank SR.
  // Rows that are completely filled are skipped.
  void _focusBelowFromSr(int rowIndex) {
    final sortedIndexes = getSortedRowIndexes();
    final position = sortedIndexes.indexOf(rowIndex);

    if (position == -1) return;

    for (int i = position + 1; i < sortedIndexes.length; i++) {
      final index = sortedIndexes[i];

      // 1st priority: Num box is blank or not a complete number yet.
      if (!isFirstFilled(index)) {
        FocusScope.of(context).requestFocus(numFocusNodes[index]);
        return;
      }

      // 2nd priority: FR box is blank.
      if (frControllers[index].text.trim().isEmpty) {
        FocusScope.of(context).requestFocus(frFocusNodes[index]);
        return;
      }

      // 3rd priority: SR box is blank.
      if (srControllers[index].text.trim().isEmpty) {
        FocusScope.of(context).requestFocus(srFocusNodes[index]);
        return;
      }

      // Row is completely filled, check the next row.
    }
  }

  // When Space is pressed on an empty Num box,
  // go back to the previous row's first amount box:
  //   FR/SR mode -> FR box (even if it already has an amount or is empty)
  //   TR mode    -> TR box (even if it already has an amount or is empty)
  // Set while going down through filled boxes with Space.
  FocusNode? _reviewNode;

  // Space on an empty Num box:
  // nearest empty FR above -> nearest empty SR above -> top FR (TR in TR mode).
  void _focusPreviousAvailableAmount(int rowIndex) {
    // Filled rows above, ordered from the TOP down.
    final rows = [
      for (int i = 0; i < rowIndex; i++)
        if (isFirstFilled(i)) i,
    ];
    if (rows.isEmpty) return;

    final columns = [
      if (!isTRMode) (frControllers, frFocusNodes),
      (srControllers, srFocusNodes),
    ];

    _reviewNode = null;

    for (final (controllers, nodes) in columns) {
      for (final i in rows) {
        if (controllers[i].text.trim().isEmpty) {
          _focusRowField(nodes[i], i);
          return;
        }
      }
    }

    // Everything is filled: start at the top row (first item now).
    final nodes = isTRMode ? srFocusNodes : frFocusNodes;
    final top = rows.first; // was rows.last
    _reviewNode = nodes[top];
    _focusRowField(nodes[top], top);
  }

  // Rows far off screen aren't built yet, so scroll to them first.
  Future<void> _focusRowField(FocusNode node, int index) async {
    if (node.context == null && _listScroll.hasClients) {
      final p = _listScroll.position;
      final rowHeight =
          (p.maxScrollExtent + p.viewportDimension) / numControllers.length;

      _listScroll.jumpTo((index * rowHeight).clamp(0.0, p.maxScrollExtent));
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }

    FocusScope.of(context).requestFocus(node);
  }

  void moveToNextField(int rowIndex, String currentField) {
    if (currentField == 'num') {
      final value = numControllers[rowIndex].text.trim().toUpperCase();

      // Empty Num box: return to the previous row's available amount box.
      if (!isValidCompletedNumber(value)) {
        if (value.isEmpty) {
          _focusPreviousAvailableAmount(rowIndex);
        }
        return;
      }

      if (isTRMode) {
        FocusScope.of(context).requestFocus(srFocusNodes[rowIndex]);
      } else {
        FocusScope.of(context).requestFocus(frFocusNodes[rowIndex]);
      }
      return;
    }
    final columnNodes = currentField == 'fr' ? frFocusNodes : srFocusNodes;

    if (columnNodes[rowIndex] == _reviewNode) {
      // FR -> SR of the same row.
      if (!isTRMode && currentField == 'fr') {
        _reviewNode = srFocusNodes[rowIndex];
        _focusRowField(srFocusNodes[rowIndex], rowIndex);
        return;
      }

      // SR (or TR) -> FR (or TR) of the next filled row.
      final nextNodes = isTRMode ? srFocusNodes : frFocusNodes;
      for (int i = rowIndex + 1; i < numControllers.length; i++) {
        if (isFirstFilled(i)) {
          _reviewNode = nextNodes[i];
          _focusRowField(nextNodes[i], i);
          return;
        }
      }

      // Reached the bottom: go back to the empty Num box.
      _reviewNode = null;
      final next = numControllers.indexWhere((c) => c.text.trim().isEmpty);
      if (next != -1) _focusRowField(numFocusNodes[next], next);
      return;
    }
    if (currentField == 'fr') {
      FocusScope.of(context).requestFocus(srFocusNodes[rowIndex]);
      return;
    }

    if (!isTRMode && currentField == 'sr') {
      _focusBelowFromSr(rowIndex);
      return;
    }

    final sortedIndexes = getSortedRowIndexes();
    final position = sortedIndexes.indexOf(rowIndex);

    for (int i = position + 1; i < sortedIndexes.length; i++) {
      final nextIndex = sortedIndexes[i];

      if (isNumEnabled(nextIndex)) {
        FocusScope.of(context).requestFocus(numFocusNodes[nextIndex]);
        return;
      }
    }
  }

  void moveToNextNum(int rowIndex) {
    final sortedIndexes = getSortedRowIndexes();
    final position = sortedIndexes.indexOf(rowIndex);

    for (int i = position + 1; i < sortedIndexes.length; i++) {
      final nextIndex = sortedIndexes[i];

      if (isNumEnabled(nextIndex)) {
        FocusScope.of(context).requestFocus(numFocusNodes[nextIndex]);
        return;
      }
    }
  }

  void moveToNextAmount(int rowIndex, String fieldType) {
    // NEW: in FR/SR mode, SR jumps to the row below (FR if empty, else SR).
    if (!isTRMode && fieldType == 'sr') {
      _focusBelowFromSr(rowIndex);
      return;
    }
    final sortedIndexes = getSortedRowIndexes();
    final position = sortedIndexes.indexOf(rowIndex);

    for (int i = position + 1; i < sortedIndexes.length; i++) {
      final nextIndex = sortedIndexes[i];

      if (fieldType == 'num') {
        FocusScope.of(context).requestFocus(numFocusNodes[nextIndex]);
        return;
      }

      if (fieldType == 'fr') {
        if (!isTRMode && isFirstFilled(nextIndex)) {
          FocusScope.of(context).requestFocus(frFocusNodes[nextIndex]);
        } else {
          FocusScope.of(context).requestFocus(numFocusNodes[nextIndex]);
        }
        return;
      }

      if (fieldType == 'sr' || fieldType == 'tr') {
        if (isFirstFilled(nextIndex)) {
          FocusScope.of(context).requestFocus(srFocusNodes[nextIndex]);
        } else {
          FocusScope.of(context).requestFocus(numFocusNodes[nextIndex]);
        }
        return;
      }
    }
  }

  void checkDuplicateNumber(String value, int currentIndex) {
    value = value.trim().toUpperCase();

    if (!isValidCompletedNumber(value)) {
      warnedDuplicateRows.remove(currentIndex);
      return;
    }

    final exists = numControllers.asMap().entries.any(
      (entry) =>
          entry.key != currentIndex &&
          entry.value.text.trim().toUpperCase() == value,
    );

    if (exists && !warnedDuplicateRows.contains(currentIndex) && mounted) {
      warnedDuplicateRows.add(currentIndex);

      _showAppSnackBar('Number $value already exists');
    } else if (!exists) {
      warnedDuplicateRows.remove(currentIndex);
    }
  }

  void _showAppSnackBar(
    String message, {
    Duration duration = const Duration(seconds: 2),
    VoidCallback? onView,
  }) {
    if (!mounted) return;
    TopSnack.show(
      context,
      message,
      duration: duration,
      actionLabel: onView == null ? null : 'View',
      onAction: onView,
      aboveKey: onView == null ? null : _bottomBarKey,
    );
  }

  void handleSpaceInput(
    TextEditingController controller,
    String value,
    int rowIndex,
    String fieldType,
  ) {
    if (!value.endsWith(' ')) return;

    final text = value.substring(0, value.length - 1);
    final upperText = text.toUpperCase();

    if (fieldType == 'num') {
      // Allow Space on an empty Num box, but not on an incomplete number.
      if (upperText.isNotEmpty && !isValidCompletedNumber(upperText)) {
        controller.value = TextEditingValue(
          text: upperText,
          selection: TextSelection.collapsed(offset: upperText.length),
        );
        return;
      }

      if (upperText.isNotEmpty) {
        checkDuplicateNumber(upperText, rowIndex);
      }
    }

    controller.value = TextEditingValue(
      text: upperText,
      selection: TextSelection.collapsed(offset: upperText.length),
    );

    moveToNextField(rowIndex, fieldType);
  }

  // HP, AP, H, E -> dark blue. V -> green. Everything else -> black.
  Color _numTextColor(String text) {
    final v = text.trim().toUpperCase();
    if (v.endsWith('V')) return const Color(0xFF2E7D32); // light green
    if (v == 'AP' || v == 'HP' || v.endsWith('H') || v.endsWith('E')) {
      return const Color.fromARGB(255, 10, 67, 133); // dark blue
    }
    return Colors.black;
  }

  Widget spaceAwareField({
    required TextEditingController controller,
    required FocusNode focusNode,
    required int rowIndex,
    required String fieldType,
    required InputDecoration decoration,
    required double width,
    required bool enabled,
    bool highlight = false,
    required TextInputType keyboardType,
    List<TextInputFormatter>? inputFormatters,
    TextAlign textAlign = TextAlign.center,
    ValueChanged<String>? onChanged,
    VoidCallback? onEditingComplete,
    ValueChanged<String>? onSubmitted,
    TextInputAction textInputAction = TextInputAction.next,
  }) {
    final isNumber = fieldType == 'num';

    return SizedBox(
      width: width,
      child: Focus(
        onKeyEvent: (node, event) {
          if ((event is KeyDownEvent || event is KeyRepeatEvent) &&
              event.logicalKey == LogicalKeyboardKey.backspace &&
              controller.text.isEmpty) {
            handleBackspace(controller, rowIndex, fieldType);
            return KeyEventResult.handled;
          }

          return KeyEventResult.ignored;
        },
        child: TextField(
          controller: controller,
          focusNode: focusNode,
          enabled: enabled,
          keyboardType: keyboardType,
          textInputAction: textInputAction,
          textAlign: textAlign,
          style: TextStyle(
            fontSize: 23,
            height: 1.0, // tight line height keeps the box size the same
            fontWeight: isNumber ? FontWeight.w700 : FontWeight.w600,
            color:
                !enabled
                    ? Colors.grey.shade400
                    // Num and amount boxes take the colour of this row's Num.
                    : _numTextColor(numControllers[rowIndex].text),
          ),
          inputFormatters: inputFormatters,
          onChanged: onChanged,
          onEditingComplete: onEditingComplete,
          onSubmitted: onSubmitted,
          decoration: decoration.copyWith(
            filled: true,
            fillColor:
                !enabled
                    ? const Color(0xFFF8F9FB)
                    : isNumber
                    ? const Color(0xFFE6F4FF)
                    : Colors.white,
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 5,
              vertical: 6.9,
            ),
            prefixStyle: const TextStyle(
              fontSize: 19,
              height: 1.0,
              fontWeight: FontWeight.w500,
              color: Color(0xFF656D78),
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(9),
              borderSide: const BorderSide(color: _borderColor, width: 1),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(9),
              borderSide: BorderSide(
                color: highlight ? _primaryColor : _borderColor,
                width: highlight ? 1.7 : 1,
              ),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(9),
              borderSide: const BorderSide(color: _primaryColor, width: 1.7),
            ),
            disabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(9),
              borderSide: const BorderSide(color: Color(0xFFE7E9ED), width: 1),
            ),
          ),
        ),
      ),
    );
  }

  // ================= V GENERATOR =================

  List<String> generateVNumbers(String value) {
    if (value.length != 3 || !value.endsWith('V')) return [];

    String base = value.substring(0, 2);

    int a = int.parse(base[0]);
    int b = int.parse(base[1]);

    int cA = (a >= 5) ? a - 5 : a + 5;
    int cB = (b >= 5) ? b - 5 : b + 5;

    Set<String> numbers = {};

    numbers.add("$a$b");
    numbers.add("$b$a");
    numbers.add("$cA$cB");
    numbers.add("$cB$cA");
    numbers.add("$a$cB");
    numbers.add("$cB$a");
    numbers.add("$cA$b");
    numbers.add("$b$cA");

    return numbers.toList();
  }

  void showVNumbersPopup(String value) {
    List<String> numbers = generateVNumbers(value);

    showDialog(
      context: context,
      builder:
          (_) => AlertDialog(
            title: const Text("Values"),
            content: Wrap(
              spacing: 10,
              children: numbers.map((e) => Chip(label: Text(e))).toList(),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text("Close"),
              ),
            ],
          ),
    );
  }

  bool _openingGallery = false;

  Future<List<File>> _loadGalleryFiles() async {
    // Let the gallery screen appear first.
    await WidgetsBinding.instance.endOfFrame;

    // Mark all receipts saved up to now as viewed.
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(
      _lastGalleryViewedKey,
      DateTime.now().millisecondsSinceEpoch,
    );
    if (mounted) setState(() => _todayReceiptCount = 0);

    final appDir = await getApplicationDocumentsDirectory();
    final directory = Directory('${appDir.path}/saved_receipts');

    final receipts =
        await directory.exists()
            ? directory
                .listSync()
                .whereType<File>()
                .where((file) => file.path.toLowerCase().endsWith('.jpg'))
                .toList()
            : <File>[];

    // Device images already copied into the app.
    final encrypted = await Vault.names();
    final exported = await Vault.exports();
    final now = DateTime.now();
    final device =
        (await DeviceImages.cached()).where((f) {
          final m = f.lastModifiedSync();
          final isToday =
              m.year == now.year && m.month == now.month && m.day == now.day;
          final name = f.path.split(Platform.pathSeparator).last;
          return isToday ||
              encrypted.contains(name) ||
              exported.containsKey(name);
        }).toList();

    return [...receipts, ...device];
  }

  Future<void> _openSavedReceipts() async {
    if (_openingGallery) return;
    _openingGallery = true;
    hideKeyboard();

    final files = _loadGalleryFiles();

    try {
      await Navigator.push(
        context,
        PageRouteBuilder(
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder:
              (_, _, _) => FutureBuilder<List<File>>(
                future: files,
                builder: (_, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return Scaffold(
                      appBar: AppBar(),
                      body: const Center(child: CircularProgressIndicator()),
                    );
                  }
                  return SavedReceiptsScreen(receipts: snapshot.data ?? []);
                },
              ),
        ),
      );

      if (!mounted) return;
      await _loadTodayReceiptCount();
      hideKeyboard();
    } finally {
      _openingGallery = false;
    }
  }

  Future<void> _workingSaveQueue = Future<void>.value();

  Future<void> _confirmClearAll() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (dialogContext) => AlertDialog(
            title: const Text('Clear all?'),
            content: const Text(
              'Clear all entered data and remove the extra blank rows? '
              'Your saved drafts will not be deleted.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                style: TextButton.styleFrom(foregroundColor: Colors.red),
                child: const Text('Clear All'),
              ),
            ],
          ),
    );

    if (confirmed != true || !mounted) return;
    // Drop focus BEFORE the focus nodes are disposed.
    hideKeyboard();
    _customKbVisible.value = false;
    _kbAmountMode.value = false;

    // Cancel any pending auto-save.
    _workingSaveTimer?.cancel();

    final prefs = await SharedPreferences.getInstance();
    final keepName =
        prefs.getBool(SettingsKeys.keepNameOnClear) ??
        SettingsKeys.keepNameOnClearDefault;

    if (!mounted) return;

    setState(() {
      _trFromFr.clear();
      _hiddenFr.clear();

      // Dispose all existing controllers and focus nodes.
      for (final controller in numControllers) {
        _numberWasEmpty.remove(controller);
        controller.dispose();
      }

      for (final controller in frControllers) {
        controller.dispose();
      }

      for (final controller in srControllers) {
        controller.dispose();
      }

      for (final node in numFocusNodes) {
        node.dispose();
      }

      for (final node in frFocusNodes) {
        node.dispose();
      }

      for (final node in srFocusNodes) {
        node.dispose();
      }

      numControllers.clear();
      frControllers.clear();
      srControllers.clear();

      numFocusNodes.clear();
      frFocusNodes.clear();
      srFocusNodes.clear();

      // Keep or clear the name according to Settings.
      if (!keepName) {
        nameController.clear();
      }

      warnedDuplicateRows.clear();
      _draftManager.activeDraftId = null;

      addNewRow();
      amountRevision.value++;
    });
    _resetHistory();

    // Save the fresh state so reopening the app keeps it blank.
    await _saveWorkingState();
    _customKbVisible.value = false;
    _kbAmountMode.value = false;

    if (!mounted) return;

    hideKeyboard();

    _showAppSnackBar(
      'All cleared. Fresh token ready.',
      duration: const Duration(seconds: 1),
    );
  }

  Future<void> _clearAfterSave() async {
    final prefs = await SharedPreferences.getInstance();

    final enabled =
        prefs.getBool(SettingsKeys.clearAfterSave) ??
        SettingsKeys.clearAfterSaveDefault;
    if (!enabled) return; // feature turned off in Settings
    final keepName =
        prefs.getBool(SettingsKeys.keepNameOnClear) ??
        SettingsKeys.keepNameOnClearDefault;

    if (!mounted) return;

    hideKeyboard();
    _customKbVisible.value = false;
    _kbAmountMode.value = false;
    _workingSaveTimer?.cancel();

    setState(() {
      _trFromFr.clear();
      _hiddenFr.clear();

      for (final controller in numControllers) {
        _numberWasEmpty.remove(controller);
        controller.dispose();
      }
      for (final controller in frControllers) {
        controller.dispose();
      }
      for (final controller in srControllers) {
        controller.dispose();
      }
      for (final node in numFocusNodes) {
        node.dispose();
      }
      for (final node in frFocusNodes) {
        node.dispose();
      }
      for (final node in srFocusNodes) {
        node.dispose();
      }

      numControllers.clear();
      frControllers.clear();
      srControllers.clear();
      numFocusNodes.clear();
      frFocusNodes.clear();
      srFocusNodes.clear();

      if (!keepName) nameController.clear();

      warnedDuplicateRows.clear();
      _draftManager.activeDraftId = null;

      addNewRow();
      amountRevision.value++;
    });

    _resetHistory();
    await _saveWorkingState(); // so reopening the app also shows a blank list
  }
  // ================= TOTAL LOGIC =================

  int getTotalAmount() {
    int total = 0;

    for (int i = 0; i < numControllers.length; i++) {
      final numText = numControllers[i].text.trim();
      final fr = isTRMode ? 0 : (int.tryParse(frControllers[i].text) ?? 0);
      final sr = int.tryParse(srControllers[i].text) ?? 0;

      bool isSingleWithHE =
          (numText.length == 2 &&
              int.tryParse(numText[0]) != null &&
              (numText[1] == 'H' || numText[1] == 'E')) ||
          numText == 'AP' ||
          numText == 'HP';

      bool isDoubleWithV =
          numText.length == 3 && RegExp(r'^[0-9]{2}V$').hasMatch(numText);

      if (isSingleWithHE) {
        total += (fr * 10) + (sr * 10);
      } else if (isDoubleWithV) {
        int count = generateVNumbers(numText).length;
        total += (fr * count) + (sr * count);
      } else {
        total += fr + sr;
      }
    }

    return total;
  }

  // ================= VALIDATION =================

  bool canProceed() {
    bool hasAtLeastOneNumber = false;

    for (int i = 0; i < numControllers.length; i++) {
      final numText = numControllers[i].text.trim();
      final frText = frControllers[i].text.trim();
      final srText = srControllers[i].text.trim();

      if (numText.isNotEmpty) {
        hasAtLeastOneNumber = true;

        bool isNormalTwoDigit =
            numText.length == 2 && int.tryParse(numText) != null;

        bool isSingleWithHE =
            (numText.length == 2 &&
                int.tryParse(numText[0]) != null &&
                (numText[1] == 'H' || numText[1] == 'E')) ||
            (numText == 'AP' || numText == 'HP');

        bool isDoubleWithV =
            numText.length == 3 && RegExp(r'^[0-9]{2}V$').hasMatch(numText);

        if (!isNormalTwoDigit && !isSingleWithHE && !isDoubleWithV) {
          return false;
        }

        if (frText.isEmpty && srText.isEmpty) return false;

        if (frText.isNotEmpty) {
          final value = int.tryParse(frText);
          if (value == null || value < 1 || value > 15000) {
            return false;
          }
        }

        if (srText.isNotEmpty) {
          final value = int.tryParse(srText);
          if (value == null || value < 1 || value > 15000) {
            return false;
          }
        }
      }
    }

    if (!hasAtLeastOneNumber) return false;

    return true;
  }

  // ================= REAL-TIME ARRANGEMENT =================

  int getNumberType(String value) {
    if (RegExp(r'^\d{2}$').hasMatch(value)) return 0;

    if (RegExp(r'^\d[HE]$').hasMatch(value) || value == 'AP' || value == 'HP') {
      return 1;
    }

    if (RegExp(r'^\d{2}V$').hasMatch(value)) return 2;

    return 0;
  }

  List<int> getSortedRowIndexes() {
    return List.generate(numControllers.length, (i) => i);
  }

  // ================= ROW LOGIC =================

  void addNewRow() {
    if (numControllers.length >= 200) return;

    final numController = TextEditingController();
    final frController = TextEditingController();
    final srController = TextEditingController();

    _numberWasEmpty[numController] = true;

    numController.addListener(() {
      final index = numControllers.indexOf(numController);
      if (index == -1) return;

      final isEmpty = numController.text.isEmpty;
      final wasEmpty = _numberWasEmpty[numController] ?? true;

      // Rebuild the row list only when a row becomes empty/non-empty.
      if (isEmpty != wasEmpty) {
        _numberWasEmpty[numController] = isEmpty;

        if (isEmpty) {
          frController.clear();
          srController.clear();
        } else {
          final isLast = index == numControllers.length - 1;
          if (isLast && numControllers.length < 200) {
            addNewRow();
          }
        }
      }

      // Rebuild on every Num change so amount boxes enable immediately.
      if (mounted) setState(() {});

      // Refresh only the total/Continue area while text is being edited.
      amountRevision.value++;

      _scheduleWorkingSave();
    });

    frController.addListener(() {
      amountRevision.value++;

      _scheduleWorkingSave();
    });

    srController.addListener(() {
      amountRevision.value++;

      _scheduleWorkingSave();
    });

    numControllers.add(numController);
    frControllers.add(frController);
    srControllers.add(srController);

    // Num focus node also drives the in-app keyboard (NEW).
    final numNode = FocusNode();
    numNode.addListener(_updateCustomKeyboardVisibility);
    numFocusNodes.add(numNode);

    frFocusNodes.add(FocusNode()..addListener(_updateCustomKeyboardVisibility));
    srFocusNodes.add(FocusNode()..addListener(_updateCustomKeyboardVisibility));
  }

  // ================= REMOVE ROW =================

  void removeRow(int index) {
    if (numControllers.length <= 1) return;

    _numberWasEmpty.remove(numControllers[index]);
    _trFromFr.remove(srControllers[index]);
    _hiddenFr.remove(srControllers[index]);

    numControllers[index].dispose();
    frControllers[index].dispose();
    srControllers[index].dispose();

    numFocusNodes[index].dispose();
    frFocusNodes[index].dispose();
    srFocusNodes[index].dispose();

    numControllers.removeAt(index);
    frControllers.removeAt(index);
    srControllers.removeAt(index);

    numFocusNodes.removeAt(index);
    frFocusNodes.removeAt(index);
    srFocusNodes.removeAt(index);

    setState(() {});
    _scheduleWorkingSave();
  }

  bool isFirstFilled(int index) {
    final value = numControllers[index].text.trim().toUpperCase();

    return RegExp(r'^\d{2}$').hasMatch(value) ||
        RegExp(r'^\d[HE]$').hasMatch(value) ||
        RegExp(r'^\d{2}V$').hasMatch(value) ||
        value == 'AP' ||
        value == 'HP';
  }

  bool isNumEnabled(int index) {
    if (index == 0) return true;

    // Keep boxes that already have text editable (e.g. after editing a row
    // above), so existing data never gets locked.
    if (numControllers[index].text.trim().isNotEmpty) return true;

    // An empty box opens only after the box above has a complete number.
    return isFirstFilled(index - 1);
  }

  void validateController(TextEditingController controller) {
    final value = int.tryParse(controller.text);

    if (value == null || value < 5 || value > 15000) {
      controller.clear();
    }
  }

  void handleChange(TextEditingController controller, String val) {
    final value = int.tryParse(val);

    if (val.isNotEmpty && (value == null || value < 1 || value > 15000)) {
      controller.clear();
    }
  }

  void compactRowsAfterDelete(int deletedIndex) {
    if (numControllers[deletedIndex].text.isNotEmpty) return;

    int targetIndex = deletedIndex;
    _trFromFr.remove(srControllers[deletedIndex]);
    _hiddenFr.remove(srControllers[deletedIndex]);

    for (
      int sourceIndex = deletedIndex + 1;
      sourceIndex < numControllers.length;
      sourceIndex++
    ) {
      if (numControllers[sourceIndex].text.trim().isEmpty) {
        continue;
      }

      numControllers[targetIndex].text = numControllers[sourceIndex].text;

      frControllers[targetIndex].text = frControllers[sourceIndex].text;

      srControllers[targetIndex].text = srControllers[sourceIndex].text;

      final fromFr = _trFromFr.remove(srControllers[sourceIndex]);
      _trFromFr.remove(srControllers[targetIndex]);
      if (fromFr) _trFromFr.add(srControllers[targetIndex]);

      final hidden = _hiddenFr.remove(srControllers[sourceIndex]);
      _hiddenFr.remove(srControllers[targetIndex]);
      if (hidden != null) _hiddenFr[srControllers[targetIndex]] = hidden;

      numControllers[sourceIndex].clear();
      frControllers[sourceIndex].clear();
      srControllers[sourceIndex].clear();

      targetIndex++;
    }

    amountRevision.value++;
    if (mounted) setState(() {});
  }

  // ================= i AMOUNT LOGIC =================

  void handleAmountWithI(
    TextEditingController controller,
    String val,
    int rowIndex,
    bool isFr,
  ) {
    final upperVal = val.toUpperCase();

    if (!upperVal.endsWith('I')) return;

    final amountText = upperVal.substring(0, upperVal.length - 1);
    final amount = int.tryParse(amountText);

    if (amount == null || amount < 1 || amount > 15000) {
      controller.clear();
      return;
    }

    controller.value = TextEditingValue(
      text: amountText,
      selection: TextSelection.collapsed(offset: amountText.length),
    );

    final controllers = isFr ? frControllers : srControllers;
    final sortedIndexes = getSortedRowIndexes();
    final currentPosition = sortedIndexes.indexOf(rowIndex);

    if (currentPosition == -1) return;

    final numericRowPattern = RegExp(r'^\d{2}$');

    bool isNormalNumericRow(String value) {
      return numericRowPattern.hasMatch(value);
    }

    int lastBlankNumericPosition = -1;

    for (
      int position = currentPosition + 1;
      position < sortedIndexes.length;
      position++
    ) {
      final index = sortedIndexes[position];
      final numberText = numControllers[index].text.trim();

      if (isNormalNumericRow(numberText) &&
          controllers[index].text.trim().isEmpty) {
        lastBlankNumericPosition = position;
      }
    }

    for (
      int position = currentPosition + 1;
      position < sortedIndexes.length;
      position++
    ) {
      final belowIndex = sortedIndexes[position];
      final numberText = numControllers[belowIndex].text.trim();

      if (!isNormalNumericRow(numberText)) continue;

      if (controllers[belowIndex].text.trim().isEmpty) {
        controllers[belowIndex].text = amountText;
        continue;
      }

      if (lastBlankNumericPosition > position) {
        break;
      }
    }
  }

  Future<void> _saveToken() async {
    if (_saving || !canProceed()) return;

    final List<Map<String, String>> data = [];

    for (int i = 0; i < numControllers.length; i++) {
      final num = numControllers[i].text.trim();
      if (num.isEmpty) continue;

      final fr = frControllers[i].text.trim();
      final sr = srControllers[i].text.trim();

      if (isTRMode && sr.isEmpty) {
        _showAppSnackBar('Please fill all TR amount boxes before continuing.');
        return;
      }

      data.add({
        'num': num,
        'fr': fr.isEmpty ? 'Nil' : fr,
        'sr': sr.isEmpty ? 'Nil' : sr,
      });
    }

    if (data.isEmpty) return;

    // Overlay dialog: keyboard stays open.
    final ok = await TokenSaver.confirm(
      context,
      TokenSaver.total(data, isTRMode),
    );
    if (!ok || !mounted) return;

    // Spinner starts only after Confirm. Only the bottom bar rebuilds.
    _saving = true;
    amountRevision.value++;

    // Copy now, before the screen can change.
    final draftName = nameController.text.trim();
    final draftTR = isTRMode;
    final draftRows = _currentRows();

    var saved = false;
    try {
      saved = await TokenSaver.save(
        context,
        data: data,
        name: nameController.text.trim(),
        isTRMode: isTRMode,
        notify: (m, {onView}) {
          if (onView == null) {
            _showAppSnackBar(m);
          } else {
            Future.delayed(
              const Duration(milliseconds: 350),
              () => _showAppSnackBar(
                m,
                onView: onView,
                duration: const Duration(seconds: 5),
              ),
            );
          }
        },
      );
    } finally {
      _saving = false;
      if (mounted) amountRevision.value++;
    }

    if (!mounted) return;
    await _loadTodayReceiptCount();
    if (saved) {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(SettingsKeys.autoSaveDraft) ?? true) {
        await _draftManager.addAuto(
          name: draftName,
          isTRMode: draftTR,
          rows: draftRows,
        );
      }
      await _clearAfterSave();
    }
  }

  // ================= UI =================

  // Top bar: "Add / Pay", or "Pay / Save" once the amount is round.
  // Null when there is nothing to show.
  Widget? _roundBox() {
    final total = getTotalAmount();
    if (_discountPercent <= 0 ||
        _roundStep <= 0 ||
        total <= 0 ||
        total < _discountMinTotal) {
      return null;
    }

    final next = SettingsKeys.roundSuggestion(
      total,
      _discountPercent,
      _roundStep,
    );
    final pay = SettingsKeys.payable(total, _discountPercent, _roundStep);
    final done = next == null;
    final color = done ? const Color(0xFF2E7D32) : Colors.orange.shade900;

    Widget column(String label, int value) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: const TextStyle(fontSize: 9, color: Colors.blueGrey),
        ),
        Text(
          '$value',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.bold,
            color: color,
          ),
        ),
      ],
    );

    return Container(
      width: 56,
      padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 2),
      decoration:
          done
              ? BoxDecoration(
                color: const Color(0xFFCDEBFF), // light sky blue
                borderRadius: BorderRadius.circular(6),
              )
              : null,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            column(done ? 'Pay' : 'Add', done ? pay : next.add),
            // Arrow only for "Add → Pay".
            if (done)
              const SizedBox(width: 8)
            else
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Icon(Icons.arrow_forward, size: 12, color: color),
              ),
            column(done ? 'Save' : 'Pay', done ? total - pay : next.pay),
          ],
        ),
      ),
    );
  }

  Widget _headerLine() => Container(
    width: 1,
    height: 24,
    margin: const EdgeInsets.symmetric(horizontal: 3),
    color: _borderColor,
  );

  Widget buildRow(int index) {
    const double gap = 4;
    // The first blank Num box is highlighted, so it is clear where to type.
    final firstEmptyIndex = numControllers.indexWhere(
      (c) => c.text.trim().isEmpty,
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1.4),
      child: Row(
        children: [
          Expanded(
            child: spaceAwareField(
              controller: numControllers[index],
              focusNode: numFocusNodes[index],
              rowIndex: index,
              fieldType: 'num',
              width: double.infinity,
              enabled: isNumEnabled(index),
              highlight: index == firstEmptyIndex,
              // NEW: no device keyboard when the app keyboard is on.
              keyboardType:
                  _useCustomKeyboard ? TextInputType.none : TextInputType.text,
              inputFormatters: [
                LengthLimitingTextInputFormatter(4),
                TextInputFormatter.withFunction((oldValue, newValue) {
                  final text = newValue.text.toUpperCase();
                  final value = TextEditingValue(
                    text: text,
                    selection: newValue.selection,
                  );

                  // V in an empty box: 45 above becomes 45V.
                  if (text == 'V' && oldValue.text.isEmpty) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted) _applyVToRowAbove(index);
                    });
                    return oldValue;
                  }

                  if (text.isEmpty || text.endsWith(' ')) {
                    return value;
                  }

                  if (RegExp(r'^[0-9]$').hasMatch(text) ||
                      RegExp(r'^[AH]$').hasMatch(text) ||
                      text == 'AP' ||
                      text == 'HP' ||
                      RegExp(r'^[0-9]{2}$').hasMatch(text) ||
                      RegExp(r'^[0-9][HE]$').hasMatch(text) ||
                      RegExp(r'^[0-9]{2}V$').hasMatch(text)) {
                    return value;
                  }

                  return oldValue;
                }),
              ],
              onChanged: (val) => _onNumChanged(index, val),
              onSubmitted: (_) {
                final value = numControllers[index].text.trim().toUpperCase();

                if (!isValidCompletedNumber(value)) {
                  FocusScope.of(context).requestFocus(numFocusNodes[index]);
                  return;
                }

                checkDuplicateNumber(value, index);
                moveToNextAmount(index, 'num');
              },
              decoration: const InputDecoration(),
            ),
          ),

          const SizedBox(width: gap),

          if (!isTRMode) ...[
            Expanded(
              child: spaceAwareField(
                controller: frControllers[index],
                focusNode: frFocusNodes[index],
                rowIndex: index,
                fieldType: 'fr',
                width: double.infinity,
                enabled: isFirstFilled(index),
                keyboardType:
                    _useCustomKeyboard
                        ? TextInputType.none
                        : TextInputType.text,
                inputFormatters: [AmountInputFormatter()],
                onChanged: (val) {
                  if (val.endsWith(' ')) {
                    handleSpaceInput(frControllers[index], val, index, 'fr');
                  } else {
                    handleAmountWithI(frControllers[index], val, index, true);
                  }
                },
                onSubmitted: (_) => moveToNextAmount(index, 'fr'),
                decoration: const InputDecoration(prefixText: '₹ '),
              ),
            ),
            const SizedBox(width: gap),
          ],

          Expanded(
            child: spaceAwareField(
              controller: srControllers[index],
              focusNode: srFocusNodes[index],
              rowIndex: index,
              fieldType: 'sr',
              width: double.infinity,
              enabled: isFirstFilled(index),
              keyboardType:
                  _useCustomKeyboard ? TextInputType.none : TextInputType.text,
              inputFormatters: [AmountInputFormatter()],
              onChanged: (val) {
                if (val.endsWith(' ')) {
                  handleSpaceInput(srControllers[index], val, index, 'sr');
                } else {
                  handleAmountWithI(srControllers[index], val, index, false);
                }
              },
              onSubmitted:
                  (_) => moveToNextAmount(index, isTRMode ? 'tr' : 'sr'),
              decoration: const InputDecoration(prefixText: '₹ '),
            ),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _workingSaveTimer?.cancel();
    _historyTimer?.cancel();
    _undoFocus.dispose();
    _redoFocus.dispose();
    _autoTrTimer?.cancel();
    _listScroll.dispose();
    _snackCancelFocus.dispose();
    _snackPasteFocus.dispose();
    _kbAmountMode.dispose();

    // Save the latest working list before disposing.
    _saveWorkingState();

    WidgetsBinding.instance.removeObserver(this);

    for (final c in numControllers) {
      c.dispose();
    }

    for (final c in frControllers) {
      c.dispose();
    }

    for (final c in srControllers) {
      c.dispose();
    }

    for (final node in numFocusNodes) {
      node.dispose();
    }

    for (final node in frFocusNodes) {
      node.dispose();
    }

    for (final node in srFocusNodes) {
      node.dispose();
    }

    nameController.dispose();
    amountRevision.dispose();
    _customKbVisible.dispose();

    _talkback.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_modeLoaded) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final sortedIndexes = getSortedRowIndexes();

    final screen = MediaQuery.sizeOf(context);
    final double keyHeight =
        screen.height < 500
            ? (screen.height * 0.085).clamp(28.0, 40.0) // landscape
            : (screen.height * 0.055).clamp(36.0, 56.0); // portrait, tablet

    return EdgeSwipe(
      enabled: _edgeSwipe,
      onSwipe: _openSavedReceipts,
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.1,
        child: Scaffold(
          resizeToAvoidBottomInset: true,
          backgroundColor: _pageColor,
          appBar: AppBar(
            toolbarHeight: 42, // was 56 (default)
            leadingWidth: _discountPercent > 0 ? 44 : 52,
            leading: AppMenuButton(
              color: _primaryColor,
              onOpen: hideKeyboard,
              items: [
                AppMenuItem(
                  Icons.note_add_outlined,
                  'Save Draft',
                  _createNewToken,
                ),
                AppMenuItem(Icons.drafts_outlined, 'Drafts', _openDraftsList),
                AppMenuItem(Icons.copy, 'Copy', _copyTokenData),
                AppMenuItem(
                  Icons.calculate_outlined,
                  'Values',
                  () => Navigator.push(
                    this.context,
                    MaterialPageRoute(builder: (_) => const ValuesScreen()),
                  ),
                ),
                AppMenuItem(
                  Icons.payment_outlined,
                  'Payment',
                  () => PaymentDialog.show(this.context),
                ),
                AppMenuItem(
                  Icons.settings_outlined,
                  'Settings',
                  showSettingsDialog,
                ),
                AppMenuItem(
                  Icons.swap_horiz,
                  isTRMode ? 'TR' : 'FR, SR',
                  _toggleMode,
                  dividerAbove: true,
                ),
              ],
            ),
            backgroundColor: Colors.white,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
            titleSpacing: _discountPercent > 0 ? 4 : 8,
            title: SizedBox(
              width: _discountPercent > 0 ? 60 : 125,
              height: 32,
              child: TextField(
                controller: nameController,
                textAlignVertical: TextAlignVertical.center,
                style: const TextStyle(fontSize: 15),
                decoration: InputDecoration(
                  hintText: 'Enter name',
                  hintStyle: TextStyle(color: Colors.grey.shade400),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 0,
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: const BorderSide(color: Color(0xFFE3E6EB)),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: const BorderSide(color: Color(0xFF9CC3EA)),
                  ),
                  isDense: true,
                ),
              ),
            ),
            actions: [
              ValueListenableBuilder<int>(
                valueListenable: amountRevision,
                builder: (context, _, child) {
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_discountPercent > 0) ...[
                        SizedBox(
                          width: 36,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Column(
                              children: [
                                const Text(
                                  'Limit',
                                  style: TextStyle(
                                    fontSize: 9,
                                    color: Colors.blueGrey,
                                  ),
                                ),
                                Text(
                                  '₹$_discountMinTotal',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                    color:
                                        getTotalAmount() >= _discountMinTotal
                                            ? const Color(0xFF2E7D32)
                                            : Colors.orange.shade800,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        _headerLine(),
                        if (_roundBox() case final box?) ...[
                          box,
                          _headerLine(),
                        ],
                        SizedBox(
                          width: 52,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Column(
                              children: [
                                Text.rich(
                                  TextSpan(
                                    text:
                                        '${SettingsKeys.percentText(_discountPercent)}% off',
                                    children: [
                                      // Only after the total reaches the limit.
                                      if (getTotalAmount() >= _discountMinTotal)
                                        TextSpan(
                                          text:
                                              ' -${getTotalAmount() - SettingsKeys.afterDiscount(getTotalAmount(), _discountPercent)}',
                                          style: const TextStyle(
                                            fontWeight: FontWeight.bold,
                                            color: Color(0xFF2E7D32),
                                          ),
                                        ),
                                    ],
                                  ),
                                  style: const TextStyle(
                                    fontSize: 9,
                                    color: Colors.blueGrey,
                                  ),
                                ),
                                // Price only after the total reaches the limit.
                                if (getTotalAmount() >= _discountMinTotal)
                                  Text(
                                    '₹${SettingsKeys.afterDiscount(getTotalAmount(), _discountPercent)}',
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.bold,
                                      color: Color(0xFF2E7D32),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                      SizedBox(
                        width: _discountPercent > 0 ? 30 : 34,
                        height: 34,
                        child: IconButton(
                          tooltip: 'Undo',
                          focusNode: _undoFocus,
                          onPressed:
                              (_undoStack.isNotEmpty || _historyTimer != null)
                                  ? _undo
                                  : null,
                          icon: const Icon(Icons.undo),
                          iconSize: 22,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(),
                        ),
                      ),
                      SizedBox(
                        width: _discountPercent > 0 ? 30 : 34,
                        height: 34,
                        child: IconButton(
                          tooltip: 'Redo',
                          focusNode: _redoFocus,
                          onPressed: _redoStack.isNotEmpty ? _redo : null,
                          icon: const Icon(Icons.redo),
                          iconSize: 22,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(),
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                  );
                },
              ),
            ],
          ),
          body: SafeArea(
            top: false,
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 600),
                child: Column(
                  children: [
                    Container(
                      color: const Color(0xFFE6F0FB),
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: Center(
                              child: Text(
                                'Num(${numControllers.where((c) => RegExp(r'^\d{2}$').hasMatch(c.text.trim())).length})',
                                style: _headerStyle,
                              ),
                            ),
                          ),
                          const SizedBox(width: 3),

                          if (!isTRMode) ...[
                            const Expanded(
                              child: Center(
                                child: Text('FR', style: _headerStyle),
                              ),
                            ),
                            const SizedBox(width: 3),
                          ],

                          Expanded(
                            child: Center(
                              child: Text(
                                isTRMode ? 'TR' : 'SR',
                                style: _headerStyle,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),

                    Expanded(
                      child: ListView.builder(
                        controller: _listScroll,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        itemCount: sortedIndexes.length,
                        itemBuilder:
                            (context, index) => buildRow(sortedIndexes[index]),
                      ),
                    ),

                    ValueListenableBuilder<int>(
                      valueListenable: amountRevision,
                      builder: (context, _, child) {
                        return Container(
                          key: _bottomBarKey,
                          padding: const EdgeInsets.only(
                            left: 8,
                            right: 0,
                            top: 2,
                            bottom: 2,
                          ),
                          decoration: const BoxDecoration(
                            color: Colors.white,
                            border: Border(
                              top: BorderSide(color: Color(0xFFE0E3E8)),
                            ),
                          ),
                          child: SizedBox(
                            height: 40,
                            child: Row(
                              children: [
                                // Gallery
                                Expanded(
                                  child: IconButton(
                                    tooltip: 'Tokens',
                                    onPressed: _openSavedReceipts,
                                    icon: Stack(
                                      clipBehavior: Clip.none,
                                      children: [
                                        const Icon(
                                          Icons.photo_library_outlined,
                                        ),
                                        if (_todayReceiptCount > 0)
                                          Positioned(
                                            right: -9,
                                            top: -7,
                                            child: Container(
                                              padding: const EdgeInsets.all(3),
                                              constraints: const BoxConstraints(
                                                minWidth: 17,
                                                minHeight: 17,
                                              ),
                                              decoration: const BoxDecoration(
                                                color: Colors.red,
                                                shape: BoxShape.circle,
                                              ),
                                              child: Text(
                                                '$_todayReceiptCount',
                                                textAlign: TextAlign.center,
                                                style: const TextStyle(
                                                  color: Colors.white,
                                                  fontSize: 10,
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                    iconSize: 25,
                                    padding: EdgeInsets.zero,
                                  ),
                                ),

                                // Clear All
                                Expanded(
                                  child: IconButton(
                                    tooltip: 'Clear all',
                                    onPressed: _confirmClearAll,
                                    icon: const Icon(
                                      Icons.delete_outline,
                                      color: Colors.red,
                                    ),
                                    iconSize: 25,
                                    padding: EdgeInsets.zero,
                                  ),
                                ),

                                // Paste
                                Expanded(
                                  child: IconButton(
                                    tooltip: 'Paste token rows',
                                    onPressed: pasteTokenData,
                                    icon: const Icon(Icons.content_paste),
                                    iconSize: 25,
                                    padding: EdgeInsets.zero,
                                  ),
                                ),

                                // Total
                                Expanded(
                                  child: Center(
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Text(
                                            'Total',
                                            style: TextStyle(
                                              fontSize: 10,
                                              fontWeight: FontWeight.w600,
                                              color: Colors.blueGrey,
                                              height: 1,
                                            ),
                                          ),
                                          Text(
                                            '₹ ${getTotalAmount()}',
                                            style: const TextStyle(
                                              fontSize: 19,
                                              fontWeight: FontWeight.bold,
                                              color: Color.fromARGB(
                                                221,
                                                1,
                                                0,
                                                87,
                                              ),
                                              height: 1.1,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),

                                // Next
                                Padding(
                                  padding: const EdgeInsets.only(left: 6),
                                  child: SizedBox(
                                    width:
                                        84, // change this number to make it wider or shorter
                                    height: 40,
                                    child: ElevatedButton(
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: Colors.blue,
                                        foregroundColor: Colors.white,
                                        disabledBackgroundColor: Colors.grey,
                                        disabledForegroundColor: Colors.white,
                                        elevation: 1,
                                        padding: EdgeInsets.zero,
                                        shape: const RoundedRectangleBorder(
                                          borderRadius: BorderRadius.horizontal(
                                            left: Radius.circular(12),
                                          ),
                                        ),
                                      ),
                                      onPressed:
                                          canProceed() ? _saveToken : null,
                                      child:
                                          _saving
                                              ? const SizedBox(
                                                width: 20,
                                                height: 20,
                                                child:
                                                    CircularProgressIndicator(
                                                      strokeWidth: 2,
                                                      color: Colors.white,
                                                    ),
                                              )
                                              : const Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Icon(
                                                    Icons.save_alt,
                                                    size: 20,
                                                  ),
                                                  SizedBox(width: 4),
                                                  Text(
                                                    'Save',
                                                    style: TextStyle(
                                                      fontSize: 14,
                                                      fontWeight:
                                                          FontWeight.bold,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),

                    // ===== In-app keyboard with Android Back handling =====
                    ListenableBuilder(
                      listenable: Listenable.merge([
                        _customKbVisible,
                        _kbAmountMode,
                      ]),
                      builder: (context, _) {
                        final keyboardVisible = _customKbVisible.value;

                        return PopScope(
                          canPop: !keyboardVisible,
                          onPopInvokedWithResult: (didPop, result) {
                            if (!didPop && keyboardVisible) {
                              _customKbVisible.value = false;
                              FocusManager.instance.primaryFocus?.unfocus();
                            }
                          },
                          child:
                              keyboardVisible
                                  ? AppKeyboard(
                                    keyHeight: keyHeight,
                                    primaryColor: _primaryColor,
                                    amountMode: _kbAmountMode.value,
                                    onKey: _onKeyboardKey,
                                    onBackspace: _onKeyboardBackspace,
                                    onSpace: _onKeyboardSpace,
                                    onEnter: _onKeyboardEnter,
                                  )
                                  : const SizedBox.shrink(),
                        );
                      },
                    ),
                  ],
                ), // Column
              ), // ConstrainedBox
            ), // Align
          ), // SafeArea
        ), // Scaffold
      ),
    ); // MediaQuery
  }
}

class AmountInputFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final text = newValue.text;

    // First digit must be 1-9; after that 0-9 is allowed (1010, 1001, 11020).
    // Up to 5 digits, optional "i" at the end, or one trailing space
    // for keyboard navigation.
    if (RegExp(r'^(?:[1-9]\d{0,4}[Ii]?)?$').hasMatch(text) ||
        RegExp(r'^(?:[1-9]\d{0,4}[Ii]?)? $').hasMatch(text)) {
      return newValue;
    }

    return oldValue;
  }
}
