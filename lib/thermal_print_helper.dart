import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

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

  static const String _nameKey = 'bt_printer_name';
  static const String _addressKey = 'bt_printer_address';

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

  /// Call before printing. If Bluetooth is off, Android shows its own
  /// "turn on Bluetooth" prompt. No need to open Settings.
  /// Returns false if printing should stop.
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

    // Wait until it is really on.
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

  /// Shown only the first time (or on long-press). The choice is saved.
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

  /// Converts the JPG to a 384-dot wide image (58 mm printers print 384 dots).
  static Future<Uint8List> _prepareImage(File file) async {
    final bytes = await file.readAsBytes();

    // Heavy image work runs in the background so the screen does not freeze.
    return Isolate.run(() {
      final decoded = img.decodeImage(bytes);
      if (decoded == null) throw Exception('Could not read the image.');

      final resized = img.copyResize(
        decoded,
        width: 384,
        interpolation: img.Interpolation.average,
      );
      return img.encodePng(img.grayscale(resized));
    });
  }

  static Future<void> printFile(File file, PrinterConfig config) async {
    final png = await _prepareImage(file);
    final image = img.decodePng(png);
    if (image == null) throw Exception('Could not read the image.');

    final profile = await CapabilityProfile.load();
    final generator = Generator(PaperSize.mm58, profile);

    final data = <int>[...generator.imageRaster(image), ...generator.feed(3)];

    try {
      final connected = await PrintBluetoothThermal.connect(
        macPrinterAddress: config.address,
      ).timeout(const Duration(seconds: 15), onTimeout: () => false);

      if (!connected) {
        throw Exception(
          'Could not connect to ${config.name}. Check that it is on and '
          'nearby. Long-press the print icon to choose another printer.',
        );
      }

      final ok = await PrintBluetoothThermal.writeBytes(data);
      if (!ok) throw Exception('The printer did not accept the data.');

      // Let the printer finish receiving before the link is closed.
      await Future.delayed(const Duration(seconds: 1));
    } finally {
      await PrintBluetoothThermal.disconnect;
    }
  }
}
