import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:token_taker/receipttotal_calculate_sharehelper.dart';
import 'package:token_taker/thermal_print_helper.dart'; // file with ThermalPrinterService
import 'package:token_taker/vault_backup.dart';
import 'package:token_taker/app_permissions.dart';

/// All settings keys and defaults in one place.
class SettingsKeys {
  static const String autoTrEnabled = 'auto_tr_enabled';
  static const String autoTrHour = 'auto_tr_hour';
  static const String autoTrMinute = 'auto_tr_minute';
  static const String autoTrLastOn = 'auto_tr_last_on_date';
  static const String autoTrPendingOff = 'auto_tr_pending_off';
  static const String keepNameOnClear = 'keep_name_on_clear';

  static const String keyboardTalkback = 'keyboard_talkback';
  static const bool keyboardTalkbackDefault = false;
  static const bool autoTrDefaultEnabled = true;
  static const int autoTrDefaultHour = 16;
  static const int autoTrDefaultMinute = 35;
  static const String clearAfterSave = 'clear_after_save';
  static const String autoEncrypt = 'auto_encrypt_enabled';
  static const String edgeSwipeGallery = 'edge_swipe_gallery';
  static const bool autoEncryptDefault = false;
  static const String valueSizeLevel = 'value_size_level';
  static const bool clearAfterSaveDefault = true;
  static const String discountEnabled = 'discount_enabled';
  static const String autoSaveDraft = 'auto_save_draft';
  static const String discountPercent = 'discount_percent';
  static const double discountDefaultPercent = 5;
  static const String discountMinTotal = 'discount_min_total';
  static const bool keepNameOnClearDefault = false;

  // Discount for this total. 0 if off or the total is below the limit.
  static double discountFor(SharedPreferences prefs, int total) =>
      total < (prefs.getInt(discountMinTotal) ?? 0) ? 0 : activeDiscount(prefs);

  // 0 means discount is off.
  static double activeDiscount(SharedPreferences prefs) {
    if (!(prefs.getBool(discountEnabled) ?? false)) return 0;
    return prefs.getDouble(discountPercent) ?? discountDefaultPercent;
  }

  static int afterDiscount(int total, double percent) =>
      total - (total * percent / 100).round();

  // Round figure to pay: 0 = off, 50 or 100.
  static const String discountRoundStep = 'discount_round_step';
  static const int discountRoundStepDefault = 50;

  // Amount to pay. Up to 4 rupees above a round figure is given as
  // extra discount.
  static int payable(int total, double percent, int step) {
    final net = afterDiscount(total, percent);
    if (step <= 0 || net < step) return net;
    final extra = net % step;
    return extra <= 4 ? net - extra : net;
  }

  // How much more to add to reach the next round figure.
  // Null if the amount to pay is already round.
  static ({int add, int pay})? roundSuggestion(
    int total,
    double percent,
    int step,
  ) {
    if (step <= 0 || total <= 0 || percent >= 90) return null;
    final now = payable(total, percent, step);
    if (now > 0 && now % step == 0) return null;

    final target = (now ~/ step + 1) * step;
    var next = total;
    while (afterDiscount(next, percent) < target) {
      next += 5; // amounts are entered in steps of 5
    }
    return (add: next - total, pay: target);
  }

  static String percentText(double p) =>
      p == p.roundToDouble() ? p.toInt().toString() : p.toString();
  // TR mode is switched off automatically at 7:00 PM.
  static const int autoTrEndMinutes = 19 * 60;
}

/// One choice shown in a popup sheet.
class _Choice {
  final int value;
  final String title;
  final String subtitle;
  final IconData icon;
  const _Choice(this.value, this.title, this.subtitle, this.icon);
}

class SettingsScreen extends StatefulWidget {
  final Future<void> Function() onAutoTrChanged;
  final void Function(String message) showMessage;

  final bool talkback;
  final ValueChanged<bool> onTalkbackChanged;

  const SettingsScreen({
    super.key,

    required this.talkback,
    required this.onTalkbackChanged,
    required this.onAutoTrChanged,
    required this.showMessage,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  static const Color _primaryColor = Color(0xFF2878D0);
  static const Color _primarySoft = Color(0xFFE6F0FB);
  static const Color _borderColor = Color(0xFFD5D9E0);
  static const Color _pageColor = Color(0xFFF4F6F9);
  static const Color _mutedText = Color(0xFF687282);

  bool _clearAfterSave = SettingsKeys.clearAfterSaveDefault;
  bool _talkback = SettingsKeys.keyboardTalkbackDefault;
  int _valueSize = 0; // 0 = default, +1 bigger, -1 smaller
  bool _discountOn = false;
  int _roundStep = SettingsKeys.discountRoundStepDefault;
  bool _autoSaveDraft = true;
  bool _edgeSwipe = true;
  final TextEditingController _discountController = TextEditingController();
  final TextEditingController _minTotalController = TextEditingController();

  static const _shareChoices = [
    _Choice(
      0,
      'WhatsApp number',
      'Opens that chat, ready to send',
      Icons.chat_outlined,
    ),
    _Choice(
      1,
      'WhatsApp Contact List',
      'Choose the person inside WhatsApp',
      Icons.open_in_new,
    ),
    _Choice(2, 'Share to any Apps', 'Choose any app', Icons.share_outlined),
  ];

  late SharedPreferences _prefs;
  bool _loaded = false;

  int _shareMode = ShareHelper.defaultMode;
  bool _shareWithCaption = ShareHelper.defaultCaption;

  bool _autoTrEnabled = SettingsKeys.autoTrDefaultEnabled;
  bool _keepNameOnClear = SettingsKeys.keepNameOnClearDefault;
  bool _autoEncrypt = SettingsKeys.autoEncryptDefault;
  TimeOfDay _autoTrTime = const TimeOfDay(
    hour: SettingsKeys.autoTrDefaultHour,
    minute: SettingsKeys.autoTrDefaultMinute,
  );
  String? _printerName;
  int _printShift = ThermalPrinterService.defaultShiftDots;
  bool _lengthOn = false;
  int _lengthMm = ThermalPrinterService.defaultLengthMm;

  final TextEditingController _numberController = TextEditingController();
  String _savedNumber = '';
  bool _resetTr = false;
  final TextEditingController _resetController = TextEditingController();

  @override
  void initState() {
    super.initState();

    _talkback = widget.talkback;
    _load();
  }

  @override
  void dispose() {
    _numberController.dispose();
    _resetController.dispose();
    _discountController.dispose();
    _minTotalController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();

    // Keep only the last 10 digits (older saves may include 91).
    var number = (prefs.getString(ShareHelper.numberKey) ?? '').replaceAll(
      RegExp(r'\D'),
      '',
    );
    if (number.length > 10) number = number.substring(number.length - 10);

    String? printer;
    if (ThermalPrinterService.isSupported) {
      printer = (await ThermalPrinterService.loadConfig())?.name;
    }
    final shift = await ThermalPrinterService.loadShift();
    final lengthOn = await ThermalPrinterService.loadLengthOn();
    final lengthMm = await ThermalPrinterService.loadLengthMm();
    if (!mounted) return;

    setState(() {
      _prefs = prefs;

      _shareMode = prefs.getInt(ShareHelper.modeKey) ?? ShareHelper.defaultMode;
      _shareWithCaption =
          prefs.getBool(ShareHelper.captionKey) ?? ShareHelper.defaultCaption;
      _autoTrEnabled =
          prefs.getBool(SettingsKeys.autoTrEnabled) ??
          SettingsKeys.autoTrDefaultEnabled;
      _keepNameOnClear =
          prefs.getBool(SettingsKeys.keepNameOnClear) ??
          SettingsKeys.keepNameOnClearDefault;
      _autoEncrypt =
          prefs.getBool(SettingsKeys.autoEncrypt) ??
          SettingsKeys.autoEncryptDefault;
      _autoTrTime = TimeOfDay(
        hour:
            prefs.getInt(SettingsKeys.autoTrHour) ??
            SettingsKeys.autoTrDefaultHour,
        minute:
            prefs.getInt(SettingsKeys.autoTrMinute) ??
            SettingsKeys.autoTrDefaultMinute,
      );
      _printerName = printer;
      _printShift = shift;
      _lengthOn = lengthOn;
      _lengthMm = lengthMm;
      _valueSize = (prefs.getInt(SettingsKeys.valueSizeLevel) ?? 2).clamp(
        -4,
        4,
      );
      _numberController.text = number;
      _savedNumber = number;
      _loaded = true;
      _clearAfterSave =
          prefs.getBool(SettingsKeys.clearAfterSave) ??
          SettingsKeys.clearAfterSaveDefault;
      _discountOn = prefs.getBool(SettingsKeys.discountEnabled) ?? false;
      _autoSaveDraft = prefs.getBool(SettingsKeys.autoSaveDraft) ?? true;
      _roundStep =
          prefs.getInt(SettingsKeys.discountRoundStep) ??
          SettingsKeys.discountRoundStepDefault;
      _edgeSwipe = prefs.getBool(SettingsKeys.edgeSwipeGallery) ?? true;
      final minTotal = prefs.getInt(SettingsKeys.discountMinTotal) ?? 0;
      _minTotalController.text = minTotal > 0 ? '$minTotal' : '';
      _discountController.text = SettingsKeys.percentText(
        prefs.getDouble(SettingsKeys.discountPercent) ??
            SettingsKeys.discountDefaultPercent,
      );
    });
  }

  // ---------- reusable UI pieces ----------

  /// A titled card. Each group of settings lives in its own card.
  Widget _card({
    required IconData icon,
    required String title,
    required List<Widget> children,
  }) {
    // Put thin dividers between the rows.
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) {
        rows.add(const Divider(height: 1, indent: 66, color: _borderColor));
      }
      rows.add(children[i]);
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: Container(
          decoration: BoxDecoration(
            border: Border.all(color: _borderColor),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
                child: Row(
                  children: [
                    Icon(icon, size: 18, color: _primaryColor),
                    const SizedBox(width: 8),
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF1F2933),
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1, color: _borderColor),
              ...rows,
            ],
          ),
        ),
      ),
    );
  }

  Widget _leadingIcon(IconData icon) {
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: _primarySoft,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(icon, color: _primaryColor, size: 22),
    );
  }

  /// Row that shows the current value and opens a popup when tapped.
  Widget _valueTile({
    required IconData icon,
    required String title,
    required String value,
    required VoidCallback? onTap,
    bool highlightValue = false,
    String? extraValue,
    bool highlightExtra = false,
  }) {
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
      leading: _leadingIcon(icon),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              value,
              style: TextStyle(
                fontSize: 13,
                color: highlightValue ? _primaryColor : _mutedText,
                fontWeight:
                    highlightValue ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
            if (extraValue != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  extraValue,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: highlightExtra ? Colors.red : _primaryColor,
                  ),
                ),
              ),
          ],
        ),
      ),
      trailing: const Icon(Icons.chevron_right, color: Colors.grey),
      enabled: onTap != null,
      onTap: onTap,
    );
  }

  Widget _switchTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return SwitchListTile(
      contentPadding: const EdgeInsets.fromLTRB(16, 2, 12, 2),
      secondary: _leadingIcon(icon),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(
        subtitle,
        style: const TextStyle(fontSize: 13, color: _mutedText),
      ),
      value: value,
      activeTrackColor: _primaryColor,
      onChanged: onChanged,
    );
  }

  String _labelFor(List<_Choice> choices, int value) =>
      choices
          .firstWhere((c) => c.value == value, orElse: () => choices.first)
          .title;

  // ---------- popups ----------

  /// Centered popup with radio-style options. Returns the picked value.
  Future<int?> _showChoiceDialog({
    required String title,
    required List<_Choice> choices,
    required int current,
  }) {
    return showDialog<int>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          backgroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
          contentPadding: const EdgeInsets.only(bottom: 4),
          title: Text(
            title,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          content: SizedBox(
            width: double.maxFinite,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final c in choices)
                    ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 20,
                      ),
                      leading: _leadingIcon(c.icon),
                      title: Text(
                        c.title,
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: c.value == current ? _primaryColor : null,
                        ),
                      ),
                      subtitle: Text(
                        c.subtitle,
                        style: const TextStyle(fontSize: 13),
                      ),
                      trailing: Icon(
                        c.value == current
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                        color: c.value == current ? _primaryColor : Colors.grey,
                      ),
                      onTap: () => Navigator.pop(dialogContext, c.value),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _pickShareMode() async {
    final picked = await _showChoiceDialog(
      title: 'Share to',
      choices: _shareChoices,
      current: _shareMode,
    );
    if (picked == null || !mounted) return;

    // WhatsApp number: ask for the number first.
    // If no valid number is saved, keep the previous mode.
    if (picked == 0) {
      await _editNumber();
      if (!mounted || _savedNumber.length != 10) return;
    }

    setState(() => _shareMode = picked);
    await _prefs.setInt(ShareHelper.modeKey, picked);
  }

  Future<void> _editNumber() async {
    _numberController.text = _savedNumber;
    _numberController.selection = TextSelection.fromPosition(
      TextPosition(offset: _numberController.text.length),
    );

    final saved = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final complete = _numberController.text.length == 10;
            return AlertDialog(
              backgroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              title: const Text('WhatsApp number'),
              content: TextField(
                controller: _numberController,
                autofocus: true,
                keyboardType: TextInputType.phone,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(10),
                ],
                decoration: const InputDecoration(
                  labelText: 'Enter WhatsApp No.',
                  prefixText: '+91 ',
                  helperText: '10 digits only',
                  border: OutlineInputBorder(),
                ),
                onChanged: (_) => setDialogState(() {}),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: _primaryColor),
                  onPressed:
                      complete
                          ? () => Navigator.pop(
                            dialogContext,
                            _numberController.text,
                          )
                          : null,
                  child: const Text('Save'),
                ),
              ],
            );
          },
        );
      },
    );

    if (saved == null || !mounted) return;

    await _prefs.setString(ShareHelper.numberKey, saved);
    setState(() => _savedNumber = saved);
  }

  bool _restoring = false;

  Future<void> _restoreEncrypted() async {
    if (_restoring) return; // ignore a double tap
    _restoring = true;
    try {
      if (!await AppPermissions.ensure(context) || !mounted) return;
      final message = await VaultBackup.restoreFromSettings(context);
      if (message != null && mounted) widget.showMessage(message);
    } finally {
      _restoring = false;
    }
  }

  Future<void> _pickPrinter() async {
    final ready = await ThermalPrinterService.ensureBluetoothOn(
      context,
      notify: widget.showMessage,
    );
    if (!ready || !mounted) return;

    final picked = await ThermalPrinterService.pickPrinter(context);
    if (picked != null && mounted) {
      setState(() => _printerName = picked.name);
    }
  }

  // Current image number for today. 0 means nothing saved yet.
  int _currentNo({required bool tr}) {
    final now = DateTime.now();
    final today = '${now.year}-${now.month}-${now.day}';
    final savedDay = _prefs.getString(
      tr ? 'receipt_counter_tr_day' : 'receipt_counter_day',
    );
    if (savedDay != today) return 0; // new day starts from 0
    return _prefs.getInt(
          tr ? 'receipt_counter_tr_value' : 'receipt_counter_value',
        ) ??
        0;
  }

  // Sets the number printed on the NEXT saved image (before the name).
  // Uses the same counters TokenSaver reads. The gallery position
  // numbers are not affected.
  Future<void> _applyNumberReset() async {
    final n = int.tryParse(_resetController.text.trim());
    if (n == null || n < 1) {
      widget.showMessage('Enter a number 1 or more');
      return;
    }

    final now = DateTime.now();
    final today = '${now.year}-${now.month}-${now.day}';

    await _prefs.setString(
      _resetTr ? 'receipt_counter_tr_day' : 'receipt_counter_day',
      today,
    );
    await _prefs.setInt(
      _resetTr ? 'receipt_counter_tr_value' : 'receipt_counter_value',
      n - 1,
    );

    _resetController.clear();
    if (mounted) {
      FocusScope.of(context).unfocus();
      setState(() {});
    }
    widget.showMessage(
      'Next ${_resetTr ? 'TR' : 'FR, SR'} image will start at $n',
    );
  }

  Future<void> _saveDiscount() async {
    final p = double.tryParse(_discountController.text) ?? 0;
    final value = p > 0 ? p : SettingsKeys.discountDefaultPercent;
    final minTotal = int.tryParse(_minTotalController.text) ?? 0;

    await _prefs.setDouble(SettingsKeys.discountPercent, value);
    await _prefs.setInt(SettingsKeys.discountMinTotal, minTotal);
    if (!mounted) return;

    FocusScope.of(context).unfocus(); // close the keyboard
    _discountController.text = SettingsKeys.percentText(value);

    final percent = SettingsKeys.percentText(value);
    widget.showMessage(
      minTotal > 0
          ? 'Discount $percent% saved for totals of ₹$minTotal and above'
          : 'Discount $percent% saved for all totals',
    );
  }

  Future<void> _changeValueSize(int delta) async {
    final next = (_valueSize + delta).clamp(-4, 4);
    setState(() => _valueSize = next);
    await _prefs.setInt(SettingsKeys.valueSizeLevel, next);
  }

  String get _valueSizeText {
    if (_valueSize == 2) return 'Default (+2)';
    if (_valueSize == 0) return 'Normal (0)';
    return _valueSize > 0 ? 'Bigger (+$_valueSize)' : 'Smaller ($_valueSize)';
  }

  Future<void> _changeShift(int delta) async {
    final next = (_printShift + delta).clamp(
      -ThermalPrinterService.maxShiftDots,
      ThermalPrinterService.maxShiftDots,
    );
    setState(() => _printShift = next);
    await ThermalPrinterService.saveShift(next);
  }

  String get _shiftText {
    if (_printShift == 0) return 'Centered (0 mm)';
    final mm = (_printShift.abs() / 8).toStringAsFixed(1);
    return _printShift > 0 ? 'Moved right $mm mm' : 'Moved left $mm mm';
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _autoTrTime,
      helpText: 'TR mode start time (before 7:00 PM)',
      initialEntryMode: TimePickerEntryMode.input,
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: Theme.of(
              context,
            ).colorScheme.copyWith(primary: _primaryColor),
            timePickerTheme: TimePickerThemeData(
              dayPeriodColor: WidgetStateColor.resolveWith(
                (states) =>
                    states.contains(WidgetState.selected)
                        ? _primaryColor
                        : Colors.transparent,
              ),
              dayPeriodTextColor: WidgetStateColor.resolveWith(
                (states) =>
                    states.contains(WidgetState.selected)
                        ? Colors.white
                        : Colors.grey.shade600,
              ),
              dayPeriodBorderSide: const BorderSide(color: _borderColor),
            ),
          ),
          child: child!,
        );
      },
    );

    if (picked == null) return;

    if (picked.hour * 60 + picked.minute >= SettingsKeys.autoTrEndMinutes) {
      widget.showMessage('Please choose a time before 7:00 PM');
      return;
    }

    setState(() => _autoTrTime = picked);

    await _prefs.setInt(SettingsKeys.autoTrHour, picked.hour);
    await _prefs.setInt(SettingsKeys.autoTrMinute, picked.minute);

    // Re-apply today if the new time is already inside the window.
    await _prefs.remove(SettingsKeys.autoTrLastOn);
    await widget.onAutoTrChanged();
  }

  // ---------- build ----------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _pageColor,
      appBar: AppBar(title: const Text('Settings')),
      body:
          !_loaded
              ? const Center(child: CircularProgressIndicator())
              : SafeArea(
                child: ListView(
                  padding: const EdgeInsets.only(top: 14, bottom: 24),
                  children: [
                    _card(
                      icon: Icons.format_size,
                      title: 'Receipt text size',
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Num, FR, SR, TR values',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                _valueSizeText,
                                style: const TextStyle(
                                  fontSize: 13,
                                  color: _primaryColor,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 10),
                              Row(
                                children: [
                                  Expanded(
                                    child: OutlinedButton.icon(
                                      onPressed:
                                          _valueSize > -4
                                              ? () => _changeValueSize(-1)
                                              : null,
                                      icon: const Icon(Icons.remove),
                                      label: const Text('Smaller'),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: OutlinedButton.icon(
                                      onPressed:
                                          _valueSize < 4
                                              ? () => _changeValueSize(1)
                                              : null,
                                      icon: const Icon(Icons.add),
                                      label: const Text('Bigger'),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              const Text(
                                'Changes the size of the values on newly saved '
                                'images. Headers and Total stay the same.',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: _mutedText,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    _card(
                      icon: Icons.percent,
                      title: 'Discount',
                      children: [
                        _switchTile(
                          icon: Icons.local_offer_outlined,
                          title: 'Discount',
                          subtitle:
                              'Show discounted total on screen and image.',
                          value: _discountOn,
                          onChanged: (value) async {
                            setState(() => _discountOn = value);
                            await _prefs.setBool(
                              SettingsKeys.discountEnabled,
                              value,
                            );
                          },
                        ),
                        if (_discountOn)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: TextField(
                                        controller: _minTotalController,
                                        keyboardType: TextInputType.number,
                                        inputFormatters: [
                                          FilteringTextInputFormatter
                                              .digitsOnly,
                                          LengthLimitingTextInputFormatter(7),
                                        ],
                                        style: const TextStyle(fontSize: 14),
                                        decoration: const InputDecoration(
                                          labelText: 'Min total',
                                          prefixText: '₹ ',
                                          border: OutlineInputBorder(),
                                          isDense: true,
                                          contentPadding: EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 10,
                                          ),
                                        ),
                                        onSubmitted: (_) => _saveDiscount(),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: TextField(
                                        controller: _discountController,
                                        keyboardType:
                                            const TextInputType.numberWithOptions(
                                              decimal: true,
                                            ),
                                        inputFormatters: [
                                          TextInputFormatter.withFunction(
                                            (oldV, newV) =>
                                                RegExp(
                                                      r'^(100|\d{0,2}(\.\d{0,2})?)$',
                                                    ).hasMatch(newV.text)
                                                    ? newV
                                                    : oldV,
                                          ),
                                        ],
                                        style: const TextStyle(fontSize: 14),
                                        decoration: const InputDecoration(
                                          labelText: 'Discount',
                                          suffixText: '%',
                                          border: OutlineInputBorder(),
                                          isDense: true,
                                          contentPadding: EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 10,
                                          ),
                                        ),
                                        onSubmitted: (_) => _saveDiscount(),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    FilledButton(
                                      style: FilledButton.styleFrom(
                                        backgroundColor: _primaryColor,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 14,
                                        ),
                                        visualDensity: VisualDensity.compact,
                                      ),
                                      onPressed: _saveDiscount,
                                      child: const Text('Save'),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                const Text(
                                  'No discount below min total. Empty or 0% uses 5%.',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: _mutedText,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                const Text(
                                  'Round amount to pay',
                                  style: TextStyle(fontWeight: FontWeight.w600),
                                ),
                                const SizedBox(height: 6),
                                Wrap(
                                  spacing: 8,
                                  children: [
                                    for (final step in const [0, 50, 100])
                                      ChoiceChip(
                                        label: Text(
                                          step == 0 ? 'Off' : '₹$step',
                                        ),
                                        selected: _roundStep == step,
                                        onSelected: (_) async {
                                          setState(() => _roundStep = step);
                                          await _prefs.setInt(
                                            SettingsKeys.discountRoundStep,
                                            step,
                                          );
                                        },
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                    // ---------- SHARING ----------
                    _card(
                      icon: Icons.share_outlined,
                      title: 'Sharing',
                      children: [
                        _valueTile(
                          icon: Icons.send_outlined,
                          title: 'Share to',
                          value: _labelFor(_shareChoices, _shareMode),
                          extraValue:
                              _shareMode == 0
                                  ? (_savedNumber.length == 10
                                      ? '+91 $_savedNumber'
                                      : 'Number not set')
                                  : null,
                          highlightExtra:
                              _shareMode == 0 && _savedNumber.length != 10,
                          onTap: _pickShareMode,
                        ),

                        _switchTile(
                          icon: Icons.subtitles_outlined,
                          title: 'Share with caption',
                          subtitle:
                              'Include receipt captions when sharing images.',
                          value: _shareWithCaption,
                          onChanged: (value) async {
                            setState(() => _shareWithCaption = value);
                            await _prefs.setBool(ShareHelper.captionKey, value);
                          },
                        ),
                      ],
                    ),
                    // ---------- TR MODE ----------
                    _card(
                      icon: Icons.schedule,
                      title: 'TR mode',
                      children: [
                        _switchTile(
                          icon: Icons.autorenew,
                          title: 'Auto TR mode',
                          subtitle:
                              'Switch to TR mode daily at the set time. '
                              'It turns off automatically at 7:00 PM.',
                          value: _autoTrEnabled,
                          onChanged: (value) async {
                            setState(() => _autoTrEnabled = value);
                            await _prefs.setBool(
                              SettingsKeys.autoTrEnabled,
                              value,
                            );

                            if (value) {
                              // Allow it to apply today if inside the window.
                              await _prefs.remove(SettingsKeys.autoTrLastOn);
                              await widget.onAutoTrChanged();
                            } else {
                              await _prefs.setBool(
                                SettingsKeys.autoTrPendingOff,
                                false,
                              );
                            }
                          },
                        ),
                        if (_autoTrEnabled)
                          _valueTile(
                            icon: Icons.access_time,
                            title: 'TR mode starts at',
                            value:
                                '${_autoTrTime.format(context)}  -  ends daily at 7:00 PM',
                            highlightValue: true,
                            onTap: _pickTime,
                          ),
                      ],
                    ),

                    _card(
                      icon: Icons.save_alt,
                      title: 'Saving',
                      children: [
                        _switchTile(
                          icon: Icons.cleaning_services_outlined,
                          title: 'Clear after saving',
                          subtitle:
                              'Clear the entered rows on the first screen after the image is saved.',
                          value: _clearAfterSave,
                          onChanged: (value) async {
                            setState(() => _clearAfterSave = value);
                            await _prefs.setBool(
                              SettingsKeys.clearAfterSave,
                              value,
                            );
                          },
                        ),
                      ],
                    ),

                    _card(
                      icon: Icons.lock_outline,
                      title: 'Encryption',
                      children: [
                        _switchTile(
                          icon: Icons.enhanced_encryption_outlined,
                          title: 'Auto encrypt',
                          subtitle:
                              'Encrypt today\'s screenshots and downloads and '
                              'remove them from the gallery. App images are '
                              'always encrypted.',
                          value: _autoEncrypt,
                          onChanged: (value) async {
                            setState(() => _autoEncrypt = value);
                            await _prefs.setBool(
                              SettingsKeys.autoEncrypt,
                              value,
                            );
                          },
                        ),
                        _valueTile(
                          icon: Icons.restore,
                          title: 'Restore encrypted images',
                          value:
                              'Bring back images after reinstalling the app.',
                          onTap: _restoreEncrypted,
                        ),
                      ],
                    ),
                    _card(
                      icon: Icons.drafts_outlined,
                      title: 'Drafts',
                      children: [
                        _switchTile(
                          icon: Icons.history,
                          title: 'Auto save draft',
                          subtitle: 'Keep a draft of every saved token image.',
                          value: _autoSaveDraft,
                          onChanged: (value) async {
                            setState(() => _autoSaveDraft = value);
                            await _prefs.setBool(
                              SettingsKeys.autoSaveDraft,
                              value,
                            );
                          },
                        ),
                      ],
                    ),

                    // ---------- KEYBOARD & INPUT ----------
                    _card(
                      icon: Icons.keyboard_outlined,
                      title: 'Keyboard',
                      children: [
                        _switchTile(
                          icon: Icons.record_voice_over_outlined,
                          title: 'Keyboard talkback',
                          subtitle:
                              'Speak numbers and amounts aloud while typing.',
                          value: _talkback,
                          onChanged: (value) async {
                            setState(() => _talkback = value);
                            widget.onTalkbackChanged(value);
                            await _prefs.setBool(
                              SettingsKeys.keyboardTalkback,
                              value,
                            );
                          },
                        ),
                      ],
                    ),

                    // ---------- CLEAR ALL ----------
                    _card(
                      icon: Icons.cleaning_services_outlined,
                      title: 'Clear all',
                      children: [
                        _switchTile(
                          icon: Icons.badge_outlined,
                          title: 'Keep name when clearing',
                          subtitle: 'Keep the name when using Clear All.',
                          value: _keepNameOnClear,
                          onChanged: (value) async {
                            setState(() => _keepNameOnClear = value);
                            await _prefs.setBool(
                              SettingsKeys.keepNameOnClear,
                              value,
                            );
                          },
                        ),
                      ],
                    ),

                    _card(
                      icon: Icons.format_list_numbered,
                      title: 'Receipt no. reset',
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  ChoiceChip(
                                    label: Text(
                                      'FR, SR : ${_currentNo(tr: false)}',
                                    ),
                                    selected: !_resetTr,
                                    onSelected:
                                        (_) => setState(() => _resetTr = false),
                                  ),
                                  const SizedBox(width: 8),
                                  ChoiceChip(
                                    label: Text('TR : ${_currentNo(tr: true)}'),
                                    selected: _resetTr,
                                    onSelected:
                                        (_) => setState(() => _resetTr = true),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              Row(
                                children: [
                                  Expanded(
                                    child: TextField(
                                      controller: _resetController,
                                      keyboardType: TextInputType.number,
                                      inputFormatters: [
                                        FilteringTextInputFormatter.digitsOnly,
                                        LengthLimitingTextInputFormatter(4),
                                      ],
                                      decoration: const InputDecoration(
                                        labelText: 'Next image number',
                                        border: OutlineInputBorder(),
                                        isDense: true,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  FilledButton(
                                    style: FilledButton.styleFrom(
                                      backgroundColor: _primaryColor,
                                    ),
                                    onPressed: _applyNumberReset,
                                    child: const Text('Set'),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              const Text(
                                'Changes only the number printed before the '
                                'name on the next saved image.',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: _mutedText,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),

                    // ---------- GALLERY SWIPE ----------
                    _card(
                      icon: Icons.photo_library_outlined,
                      title: 'Gallery',
                      children: [
                        _switchTile(
                          icon: Icons.swipe_left_outlined,
                          title: 'Gallery swipe',
                          subtitle:
                              'Slide in from the right edge to open, slide right to close.',
                          value: _edgeSwipe,
                          onChanged: (value) async {
                            setState(() => _edgeSwipe = value);
                            await _prefs.setBool(
                              SettingsKeys.edgeSwipeGallery,
                              value,
                            );
                          },
                        ),
                      ],
                    ),

                    // ---------- PRINTER (Android) ----------
                    if (ThermalPrinterService.isSupported)
                      _card(
                        icon: Icons.print_outlined,
                        title: 'Printer',
                        children: [
                          ListTile(
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 2,
                            ),
                            leading: _leadingIcon(Icons.print),
                            title: Text(
                              _printerName ?? 'Not selected',
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: const Padding(
                              padding: EdgeInsets.only(top: 2),
                              child: Text(
                                'Bluetooth thermal printer',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: _mutedText,
                                ),
                              ),
                            ),
                            trailing: Text(
                              _printerName == null ? 'Select' : 'Change',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                color: _primaryColor,
                              ),
                            ),
                            onTap: _pickPrinter,
                          ),
                          Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Print position',
                                  style: TextStyle(fontWeight: FontWeight.w600),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  _shiftText,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    color: _primaryColor,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Row(
                                  children: [
                                    Expanded(
                                      child: OutlinedButton.icon(
                                        onPressed:
                                            _printShift >
                                                    -ThermalPrinterService
                                                        .maxShiftDots
                                                ? () => _changeShift(
                                                  -ThermalPrinterService
                                                      .stepDots,
                                                )
                                                : null,
                                        icon: const Icon(Icons.arrow_back),
                                        label: const Text('Left'),
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: OutlinedButton.icon(
                                        onPressed:
                                            _printShift <
                                                    ThermalPrinterService
                                                        .maxShiftDots
                                                ? () => _changeShift(
                                                  ThermalPrinterService
                                                      .stepDots,
                                                )
                                                : null,
                                        icon: const Icon(Icons.arrow_forward),
                                        label: const Text('Right'),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                const Text(
                                  'Each tap moves the print 0.5 mm. '
                                  'Maximum 3 mm each way.',
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: _mutedText,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Column(
                            children: [
                              _switchTile(
                                icon: Icons.straighten,
                                title: 'Fixed print length',
                                subtitle:
                                    'Make short prints longer so they are easy to tear.',
                                value: _lengthOn,
                                onChanged: (value) async {
                                  setState(() => _lengthOn = value);
                                  await ThermalPrinterService.saveLengthOn(
                                    value,
                                  );
                                },
                              ),
                              if (_lengthOn) ...[
                                Text(
                                  _lengthMm == 0
                                      ? 'Default'
                                      : '${(_lengthMm / 10).toStringAsFixed(1)} cm',
                                  style: const TextStyle(
                                    color: _primaryColor,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                Slider(
                                  value: _lengthMm.toDouble(),
                                  min: 0,
                                  max:
                                      ThermalPrinterService.maxLengthMm
                                          .toDouble(),
                                  divisions: 14, // 0.5 cm steps
                                  activeColor: _primaryColor,
                                  onChanged:
                                      (v) =>
                                          setState(() => _lengthMm = v.round()),
                                  onChangeEnd:
                                      (v) => ThermalPrinterService.saveLengthMm(
                                        v.round(),
                                      ),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                  ],
                ),
              ),
    );
  }
}
