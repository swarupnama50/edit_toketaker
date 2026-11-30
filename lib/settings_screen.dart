import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:token_taker/receipttotal_calculate_sharehelper.dart';
import 'package:token_taker/thermal_print_helper.dart'; // file with ThermalPrinterService

/// All settings keys and defaults in one place.
class SettingsKeys {
  static const String saveToDeviceGallery = 'save_to_device_gallery';
  static const String saveDestination = 'save_destination';
  static const String autoTrEnabled = 'auto_tr_enabled';
  static const String autoTrHour = 'auto_tr_hour';
  static const String autoTrMinute = 'auto_tr_minute';
  static const String autoTrLastOn = 'auto_tr_last_on_date';
  static const String autoTrPendingOff = 'auto_tr_pending_off';
  static const String keepNameOnClear = 'keep_name_on_clear';
  static const String customKeyboard = 'use_custom_keyboard';

  static const bool autoTrDefaultEnabled = true;
  static const int autoTrDefaultHour = 17;
  static const int autoTrDefaultMinute = 45;

  // TR mode is switched off automatically at 7:00 PM.
  static const int autoTrEndMinutes = 19 * 60;
}

class SettingsScreen extends StatefulWidget {
  final bool appKeyboard;
  final ValueChanged<bool> onAppKeyboardChanged;
  final Future<void> Function() onAutoTrChanged;
  final void Function(String message) showMessage;

  const SettingsScreen({
    super.key,
    required this.appKeyboard,
    required this.onAppKeyboardChanged,
    required this.onAutoTrChanged,
    required this.showMessage,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  static const Color _primaryColor = Color(0xFF2878D0);
  static const Color _borderColor = Color(0xFFD5D9E0);

  static const _saveOptions = [
    (0, 'App only', 'Only in the Saved Tokens screen'),
    (1, 'Device Gallery only', 'Only in your phone gallery'),
    (2, 'App and Device Gallery', 'Save in both places'),
  ];

  static const _shareOptions = [
    (0, 'Send to a WhatsApp number', 'Opens that chat, ready to send'),
    (1, 'Open WhatsApp', 'Choose the person inside WhatsApp'),
    (2, 'Normal share', 'Choose any app'),
  ];

  late SharedPreferences _prefs;
  bool _loaded = false;

  int _saveDestination = 2;
  int _shareMode = ShareHelper.defaultMode;
  bool _shareWithCaption = ShareHelper.defaultCaption;
  bool _appKeyboard = true;
  bool _autoTrEnabled = SettingsKeys.autoTrDefaultEnabled;
  bool _keepNameOnClear = true;
  TimeOfDay _autoTrTime = const TimeOfDay(
    hour: SettingsKeys.autoTrDefaultHour,
    minute: SettingsKeys.autoTrDefaultMinute,
  );
  String? _printerName;

  final TextEditingController _numberController = TextEditingController();
  String _savedNumber = '';

  @override
  void initState() {
    super.initState();
    _appKeyboard = widget.appKeyboard;
    _load();
  }

  @override
  void dispose() {
    _numberController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();

    // Older versions stored a true/false switch.
    final destination =
        prefs.getInt(SettingsKeys.saveDestination) ??
        ((prefs.getBool(SettingsKeys.saveToDeviceGallery) ?? true) ? 2 : 0);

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

    if (!mounted) return;

    setState(() {
      _prefs = prefs;
      _saveDestination = destination;
      _shareMode = prefs.getInt(ShareHelper.modeKey) ?? ShareHelper.defaultMode;
      _shareWithCaption =
          prefs.getBool(ShareHelper.captionKey) ?? ShareHelper.defaultCaption;
      _autoTrEnabled =
          prefs.getBool(SettingsKeys.autoTrEnabled) ??
          SettingsKeys.autoTrDefaultEnabled;
      _keepNameOnClear = prefs.getBool(SettingsKeys.keepNameOnClear) ?? true;
      _autoTrTime = TimeOfDay(
        hour:
            prefs.getInt(SettingsKeys.autoTrHour) ??
            SettingsKeys.autoTrDefaultHour,
        minute:
            prefs.getInt(SettingsKeys.autoTrMinute) ??
            SettingsKeys.autoTrDefaultMinute,
      );
      _printerName = printer;
      _numberController.text = number;
      _savedNumber = number;
      _loaded = true;
    });
  }

  // ---------- helpers ----------

  Widget _sectionTitle(String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 6),
      child: Text(
        text.toUpperCase(),
        style: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          letterSpacing: 1,
          color: Color(0xFF687282),
        ),
      ),
    );
  }

  Widget _radioTile({
    required String title,
    required String subtitle,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return ListTile(
      title: Text(title),
      subtitle: Text(subtitle, style: const TextStyle(fontSize: 12)),
      trailing: Icon(
        selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
        color: selected ? _primaryColor : Colors.grey,
      ),
      onTap: onTap,
    );
  }

  Widget _switchTile({
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return SwitchListTile(
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(subtitle),
      value: value,
      activeTrackColor: _primaryColor,
      onChanged: onChanged,
    );
  }

  // ---------- actions ----------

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
    final numberComplete = _numberController.text.length == 10;
    final numberSaved =
        numberComplete && _numberController.text == _savedNumber;

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body:
          !_loaded
              ? const Center(child: CircularProgressIndicator())
              : SafeArea(
                child: ListView(
                  children: [
                    // ---------- SAVE IMAGE TO ----------
                    _sectionTitle('Save image to'),
                    for (final o in _saveOptions)
                      _radioTile(
                        title: o.$2,
                        subtitle: o.$3,
                        selected: _saveDestination == o.$1,
                        onTap: () async {
                          setState(() => _saveDestination = o.$1);
                          await _prefs.setInt(
                            SettingsKeys.saveDestination,
                            o.$1,
                          );
                        },
                      ),

                    // ---------- WHEN SHARE IS TAPPED ----------
                    _sectionTitle('When Share is tapped'),
                    for (final o in _shareOptions) ...[
                      _radioTile(
                        title: o.$2,
                        subtitle: o.$3,
                        selected: _shareMode == o.$1,
                        onTap: () async {
                          setState(() => _shareMode = o.$1);
                          await _prefs.setInt(ShareHelper.modeKey, o.$1);
                        },
                      ),
                      if (o.$1 == 0 && _shareMode == 0)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _numberController,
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
                                    isDense: true,
                                  ),
                                  onChanged: (_) => setState(() {}),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: ElevatedButton(
                                  onPressed:
                                      (numberComplete && !numberSaved)
                                          ? () async {
                                            final value =
                                                _numberController.text;
                                            await _prefs.setString(
                                              ShareHelper.numberKey,
                                              value,
                                            );
                                            setState(
                                              () => _savedNumber = value,
                                            );
                                          }
                                          : null,
                                  child: Text(numberSaved ? 'Saved' : 'Save'),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],

                    _switchTile(
                      title: 'Share with caption',
                      subtitle: 'Include receipt captions when sharing images.',
                      value: _shareWithCaption,
                      onChanged: (value) async {
                        setState(() => _shareWithCaption = value);
                        await _prefs.setBool(ShareHelper.captionKey, value);
                      },
                    ),

                    // ---------- PRINTER (Android) ----------
                    if (ThermalPrinterService.isSupported) ...[
                      _sectionTitle('Printer'),
                      ListTile(
                        leading: const Icon(Icons.print, color: _primaryColor),
                        title: Text(_printerName ?? 'Not selected'),
                        subtitle: const Text('Bluetooth thermal printer'),
                        trailing: Text(
                          _printerName == null ? 'Select' : 'Change',
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            color: _primaryColor,
                          ),
                        ),
                        onTap: _pickPrinter,
                      ),
                    ],

                    // ---------- KEYBOARD ----------
                    _sectionTitle('Keyboard'),
                    _switchTile(
                      title: 'App keyboard',
                      subtitle:
                          'Use the built-in keyboard for Num and amount boxes. '
                          'Turn off to use the device keyboard.',
                      value: _appKeyboard,
                      onChanged: (value) async {
                        setState(() => _appKeyboard = value);
                        widget.onAppKeyboardChanged(value);
                        await _prefs.setBool(
                          SettingsKeys.customKeyboard,
                          value,
                        );
                      },
                    ),

                    // ---------- AUTO TR MODE ----------
                    _sectionTitle('TR mode'),
                    _switchTile(
                      title: 'Auto TR mode',
                      subtitle:
                          'Switch to TR mode daily at the set time. '
                          'It turns off automatically at 7:00 PM.',
                      value: _autoTrEnabled,
                      onChanged: (value) async {
                        setState(() => _autoTrEnabled = value);
                        await _prefs.setBool(SettingsKeys.autoTrEnabled, value);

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
                      ListTile(
                        leading: const Icon(
                          Icons.access_time,
                          color: _primaryColor,
                        ),
                        title: const Text('TR mode starts at'),
                        subtitle: const Text('Ends daily at 7:00 PM'),
                        trailing: Text(
                          _autoTrTime.format(context),
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            color: _primaryColor,
                          ),
                        ),
                        onTap: _pickTime,
                      ),

                    // ---------- CLEAR ALL ----------
                    _sectionTitle('Clear all'),
                    _switchTile(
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

                    const SizedBox(height: 24),
                  ],
                ),
              ),
    );
  }
}
