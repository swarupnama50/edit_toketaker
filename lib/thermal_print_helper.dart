import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:esc_pos_utils_plus/esc_pos_utils_plus.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart' show FlutterBluePlus;
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:print_bluetooth_thermal/print_bluetooth_thermal.dart';
import 'package:shared_preferences/shared_preferences.dart';

class PrinterConfig {
  final String name;
  final String address; // Bluetooth MAC address

  const PrinterConfig({required this.name, required this.address});
}

/// Prints the saved JPG on a paired Bluetooth thermal printer (58 mm, ESC/POS).
class ThermalPrinterService {
  ThermalPrinterService._();

  static const String _shiftKey = 'print_shift_dots';
  static const int maxShiftDots = 24; // 3 mm
  static const int stepDots = 4; // 0.5 mm per tap
  static const int defaultShiftDots = -16; // 2 mm, moved left

  static Future<int> loadShift() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getInt(_shiftKey) ?? defaultShiftDots).clamp(
      -maxShiftDots,
      maxShiftDots,
    );
  }

  static Future<void> saveShift(int dots) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_shiftKey, dots.clamp(-maxShiftDots, maxShiftDots));
  }

  // ---------- MINIMUM PRINT LENGTH ----------

  static const String _lengthOnKey = 'print_min_length_on';
  static const String _lengthMmKey = 'print_min_length_mm';
  static const int maxLengthMm = 70; // 7 cm
  static const int defaultLengthMm = 50; // used when first turned on

  static const int _dotsPerMm = 8; // 203 dpi printer
  static const int _feedDots = 90; // paper added by generator.feed(3)

  static Future<bool> loadLengthOn() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_lengthOnKey) ?? false;
  }

  static Future<void> saveLengthOn(bool on) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_lengthOnKey, on);
  }

  static Future<int> loadLengthMm() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getInt(_lengthMmKey) ?? defaultLengthMm).clamp(
      0,
      maxLengthMm,
    );
  }

  static Future<void> saveLengthMm(int mm) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_lengthMmKey, mm.clamp(0, maxLengthMm));
  }

  // Smallest image height to print. 0 = default length.
  static Future<int> _minImageDots() async {
    if (!await loadLengthOn()) return 0;
    final dots = await loadLengthMm() * _dotsPerMm - _feedDots;
    return math.max(0, dots);
  }

  static const String _nameKey = 'bt_printer_name';
  static const String _addressKey = 'bt_printer_address';

  // Tuning values for cheap 58 mm printers.
  static const int _bandRows = 96; // image rows sent per raster command
  static const int _chunkBytes = 512; // bytes per Bluetooth write
  static const int _chunkDelayMs = 25; // pause between writes
  static const int _blackThreshold = 120; // lower = thinner text
  static const MethodChannel _bt = MethodChannel('token_taker/btprinter');
  static String _lastError = '';
  static bool get isSupported => Platform.isAndroid;

  /// Audio devices are never printers.
  static bool _isAudioDevice(String name) {
    final n = name.toLowerCase();
    return n.contains('airpods') ||
        n.contains('headphone') ||
        n.contains('headset') ||
        n.contains('earbuds') ||
        n.contains('earphone') ||
        n.contains('buds') ||
        n.contains('speaker') ||
        n.contains('soundbar');
  }

  // ---------- PERMISSIONS + BLUETOOTH ----------

  static Future<bool> _ensurePermissions() async {
    final result =
        await [Permission.bluetoothConnect, Permission.bluetoothScan].request();
    return result.values.every((s) => s.isGranted || s.isLimited);
  }

  static Future<bool> ensureBluetoothOn(
    BuildContext context, {
    void Function(String message)? notify,
  }) async {
    if (!await _ensurePermissions()) {
      notify?.call('Allow Bluetooth permission to print.');
      return false;
    }

    if (await PrintBluetoothThermal.bluetoothEnabled) return true;

    try {
      await FlutterBluePlus.turnOn(); // system dialog
    } catch (_) {
      notify?.call('Bluetooth is off. Turn it on to print.');
      return false;
    }

    for (var i = 0; i < 20; i++) {
      if (await PrintBluetoothThermal.bluetoothEnabled) return true;
      await Future.delayed(const Duration(milliseconds: 300));
    }

    notify?.call('Bluetooth is off. Turn it on to print.');
    return false;
  }

  // ---------- SAVED PRINTER ----------

  static Future<PrinterConfig?> loadConfig() async {
    final prefs = await SharedPreferences.getInstance();
    final name = prefs.getString(_nameKey);
    final address = prefs.getString(_addressKey);
    if (name == null || address == null || address.isEmpty) return null;
    if (_isAudioDevice(name)) return null;
    return PrinterConfig(name: name, address: address);
  }

  static Future<void> saveConfig(PrinterConfig c) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_nameKey, c.name);
    await prefs.setString(_addressKey, c.address);
  }

  static Future<void> clearConfig() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_nameKey);
    await prefs.remove(_addressKey);
  }

  // ---------- PRINTER PICKER ----------

  static Future<List<BluetoothInfo>> _pairedPrinters() async {
    final all = await PrintBluetoothThermal.pairedBluetooths;
    return all.where((d) => !_isAudioDevice(d.name)).toList();
  }

  static Future<PrinterConfig?> pickPrinter(BuildContext context) async {
    final saved = await loadConfig();
    final printers = await _pairedPrinters();
    if (!context.mounted) return null;

    return showDialog<PrinterConfig>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.print_outlined),
              SizedBox(width: 8),
              Expanded(child: Text('Choose printer')),
            ],
          ),
          content: SizedBox(
            width: 420,
            child:
                printers.isEmpty
                    ? const Text(
                      'No paired printer found. Pair your printer in '
                      'Android Settings > Bluetooth, then try again.',
                    )
                    : ListView(
                      shrinkWrap: true,
                      children: [
                        for (final d in printers)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.print),
                            title: Text(d.name),
                            subtitle: Text(d.macAdress),
                            selected: d.macAdress == saved?.address,
                            onTap: () async {
                              final config = PrinterConfig(
                                name: d.name,
                                address: d.macAdress,
                              );
                              await saveConfig(config);
                              if (dialogContext.mounted) {
                                Navigator.pop(dialogContext, config);
                              }
                            },
                          ),
                      ],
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

  // ---------- PRINT ----------

  static Future<Uint8List> _prepareImage(
    File file,
    int shift,
    int minDots,
  ) async {
    final bytes = await file.readAsBytes();
    final isDevice = file.path.contains('device_images');
    final dx = isDevice ? 0 : shift;

    return Isolate.run(() {
      final decoded = img.decodeImage(bytes);
      if (decoded == null) throw Exception('Could not read the image.');

      // Cut blank margin from the sides, then scale to full paper width.
      // This zooms everything in, so the text prints bigger.
      final cropL = isDevice ? 0 : (decoded.width * 0.07).round();
      final cropR = isDevice ? 0 : (decoded.width * 0.08).round();
      final cropped = img.copyCrop(
        decoded,
        x: cropL,
        y: 0,
        width: decoded.width - cropL - cropR,
        height: decoded.height,
      );

      final resized = img.grayscale(
        img.copyResize(
          cropped,
          width: 384,
          interpolation: img.Interpolation.average,
        ),
      );

      // White strip, same width as the paper. The picture is slid
      // left or right on it. Only blank margin is cut off.
      final canvas = img.Image(
        width: 384,
        height: math.max(resized.height, minDots),
      );
      img.fill(canvas, color: img.ColorRgb8(255, 255, 255));
      img.compositeImage(canvas, resized, dstX: dx);

      for (final p in canvas) {
        final v = p.r >= _blackThreshold ? 255 : 0;
        p.setRgb(v, v, v);
      }
      return img.encodePng(canvas);
    });
  }

  static Future<void> _writeSlowly(List<int> data) async {
    for (var i = 0; i < data.length; i += _chunkBytes) {
      final end = math.min(i + _chunkBytes, data.length);
      await _bt.invokeMethod('write', {
        'data': Uint8List.fromList(data.sublist(i, end)),
      });
      await Future.delayed(const Duration(milliseconds: _chunkDelayMs));
    }
  }

  static Future<bool> _connectWithRetry(String mac) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final err = await _bt.invokeMethod<String>('connect', {'mac': mac});
        if (err == null) return true;
        _lastError = err;
      } catch (e) {
        _lastError = '$e';
      }
      await Future.delayed(const Duration(seconds: 1));
    }
    return false;
  }

  static Future<void> printFile(File file, PrinterConfig config) =>
      printFiles([file], config);

  static Future<void> printFiles(List<File> files, PrinterConfig config) async {
    // Prepare all images first, before connecting.
    final shift = await loadShift();
    final minDots = await _minImageDots();
    final images = <img.Image>[];
    for (final f in files) {
      final image = img.decodePng(await _prepareImage(f, shift, minDots));
      if (image == null) throw Exception('Could not read the image.');
      images.add(image);
    }

    final profile = await CapabilityProfile.load();
    final generator = Generator(PaperSize.mm58, profile);

    try {
      final connected = await _connectWithRetry(config.address);
      if (!connected) {
        throw Exception(
          'Could not connect to ${config.name} ($_lastError). Close Vyapar and '
          'RawBT, and restart the printer.',
        );
      }

      await _writeSlowly(generator.reset());

      for (final image in images) {
        for (var y = 0; y < image.height; y += _bandRows) {
          final h = math.min(_bandRows, image.height - y);
          final band = img.copyCrop(
            image,
            x: 0,
            y: y,
            width: image.width,
            height: h,
          );
          await _writeSlowly(generator.imageRaster(band));
        }
        await _writeSlowly(generator.feed(3));
        await Future.delayed(const Duration(milliseconds: 300));
      }

      // Let the last paper finish before closing the link.
      await Future.delayed(
        Duration(milliseconds: 800 + images.last.height * 2),
      );
    } finally {
      try {
        await _bt.invokeMethod('close');
      } catch (_) {}
    }
  }
}

//this will make the text width and height only? this will not make the num rows long i mean image more long?
