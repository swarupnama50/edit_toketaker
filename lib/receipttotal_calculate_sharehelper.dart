import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:token_taker/saved_tokens.dart';
import 'package:token_taker/device_images.dart';

class ReceiptTotals {
  static const String _key = 'receipt_totals';

  static String nameOf(File file) =>
      file.path.split(Platform.pathSeparator).last;

  static Future<Map<String, int>> loadAll() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return {};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return decoded.map((k, v) => MapEntry(k, (v as num).toInt()));
    } catch (_) {
      return {};
    }
  }

  static Future<void> save(String fileName, int total) async {
    final prefs = await SharedPreferences.getInstance();
    final all = await loadAll();
    all[fileName] = total;
    await prefs.setString(_key, jsonEncode(all));
  }

  static Future<void> removeAll(Iterable<String> fileNames) async {
    final prefs = await SharedPreferences.getInstance();
    final all = await loadAll();
    for (final n in fileNames) {
      all.remove(n);
    }
    await prefs.setString(_key, jsonEncode(all));
  }
}

class ReceiptNumber {
  final int no;
  final bool tr;
  const ReceiptNumber(this.no, this.tr);

  // How the number is shown everywhere. Change here to change everywhere.
  String get label => tr ? 'TR $no' : '$no';
}

class ReceiptNumbers {
  static const String _key = 'receipt_numbers';

  static Future<Map<String, ReceiptNumber>> loadAll() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return {};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return decoded.map((k, v) {
        final list = v as List<dynamic>;
        return MapEntry(
          k,
          ReceiptNumber((list[0] as num).toInt(), list[1] == 1),
        );
      });
    } catch (_) {
      return {};
    }
  }

  static Future<void> _write(Map<String, ReceiptNumber> all) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _key,
      jsonEncode(all.map((k, v) => MapEntry(k, [v.no, v.tr ? 1 : 0]))),
    );
  }

  static Future<void> save(String fileName, int no, bool tr) async {
    final all = await loadAll();
    all[fileName] = ReceiptNumber(no, tr);
    await _write(all);
  }

  static Future<void> removeAll(Iterable<String> fileNames) async {
    final all = await loadAll();
    for (final n in fileNames) {
      all.remove(n);
    }
    await _write(all);
  }
}

class ReceiptPosition {
  static String labelFor(
    File file,
    List<File> saved,
    Map<String, ReceiptNumber> numbers, {
    bool numberOnly = false,
  }) {
    final isDev = DeviceImages.isDevice(file);
    // Screenshots and downloads are TR if TR mode was on when they were saved.
    bool isTr(File f) =>
        DeviceImages.isDevice(f)
            ? TrHistory.wasOn(f.lastModifiedSync())
            : (numbers[ReceiptTotals.nameOf(f)]?.tr ?? false);
    final tr = isTr(file);
    final d = file.lastModifiedSync();

    // App receipts and device photos are counted together (TR separately).
    final group =
        saved.where((f) {
            final m = f.lastModifiedSync();
            return m.year == d.year &&
                m.month == d.month &&
                m.day == d.day &&
                isTr(f) == tr;
          }).toList()
          ..sort(
            (a, b) => a.lastModifiedSync().compareTo(b.lastModifiedSync()),
          );

    final i = group.indexWhere((f) => f.path == file.path);
    final n = i < 0 ? 1 : i + 1;

    if (numberOnly) return '$n'; // share caption: number only, no D
    if (isDev) return '${n}D';
    return tr ? 'TR $n' : '$n';
  }
}

/// Caption for each image: its number within its day (1 = first saved that day).
class ReceiptCaption {
  static Future<List<String>> forFiles(List<File> files) async {
    final numbers = await ReceiptNumbers.loadAll();
    await TrHistory.load();
    final saved = [
      ...await ReceiptStorage.listJpgs(await ReceiptStorage.receiptsDir()),
      ...await DeviceImages.cached(),
    ];
    return [
      for (final file in files)
        ReceiptPosition.labelFor(file, saved, numbers, numberOnly: true),
    ];
  }
}

class ShareHelper {
  static const MethodChannel _channel = MethodChannel('token_taker/whatsapp');
  static const String modeKey = 'share_mode';
  static const String numberKey = 'share_whatsapp_number';
  static const String captionKey = 'share_with_caption';

  // Defaults: 1 = Normal share, caption on.
  static const int defaultMode = 1;
  static const bool defaultCaption = true;

  /// Digits only. A 10-digit number gets the India code (91).
  static String cleanNumber(String raw) {
    var digits = raw.replaceAll(RegExp(r'\D'), '');
    if (digits.startsWith('00')) digits = digits.substring(2);
    if (digits.length == 10) digits = '91$digits';
    return digits;
  }

  static Future<void> _normalShare(
    List<File> files,
    List<String> captions,
  ) async {
    await SharePlus.instance.share(
      ShareParams(
        files: files.map((f) => XFile(f.path, mimeType: 'image/jpeg')).toList(),
        text: captions.isEmpty ? null : captions.join('\n'),
        sharePositionOrigin: const Rect.fromLTWH(0, 0, 1, 1),
      ),
    );
  }

  static Future<void> shareFiles(
    List<File> input, {
    void Function(String message)? onNotice,
  }) async {
    // Oldest first: token no. 1 is shared first, then 2, 3, and so on.
    final files = List<File>.from(input)
      ..sort((a, b) => a.lastModifiedSync().compareTo(b.lastModifiedSync()));

    final prefs = await SharedPreferences.getInstance();
    final mode = prefs.getInt(modeKey) ?? defaultMode;
    final number = cleanNumber(prefs.getString(numberKey) ?? '');
    final captionEnabled = prefs.getBool(captionKey) ?? defaultCaption;

    final captions =
        captionEnabled ? await ReceiptCaption.forFiles(files) : <String>[];

    if (mode == 0 || mode == 1) {
      if (mode == 0 && number.isEmpty) {
        onNotice?.call('No WhatsApp number saved. Add one in Settings.');
        await _normalShare(files, captions);
        return;
      }

      try {
        final ok = await _channel.invokeMethod<bool>('share', {
          'paths': files.map((f) => f.path).toList(),
          'texts': captions,
          'phone': mode == 0 ? number : '',
        });

        if (ok == true) return;

        onNotice?.call('WhatsApp is not installed. Using normal share.');
      } catch (e) {
        debugPrint('WhatsApp share failed: $e');
        onNotice?.call('Could not open WhatsApp ($e). Using normal share.');
      }
    }

    await _normalShare(files, captions);
  }
}
