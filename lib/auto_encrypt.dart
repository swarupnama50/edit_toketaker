import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:token_taker/device_images.dart';
import 'package:token_taker/saved_tokens.dart';
import 'package:token_taker/vault.dart';
import 'package:token_taker/vault_backup.dart';

/// Imports today's device images and encrypts them.
/// Used on app open, on resume and by the Tokens screen.
class AutoEncrypt {
  AutoEncrypt._();

  /// Failed or declined this session, so don't ask again in a loop.
  static final Set<String> _skipped = {};
  static Future<int>? _running;

  /// Returns how many images were encrypted.
  /// Calls made while a run is active share that run.
  static Future<int> run() =>
      _running ??= _run().whenComplete(() => _running = null);

  static Future<int> _run() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!(prefs.getBool('auto_encrypt_enabled') ?? false)) return 0;

      // No pattern yet: nothing can be backed up, so do nothing.
      final key = await VaultBackup.cachedKey();
      if (key == null) return 0;

      final saved = await ReceiptStorage.listJpgs(
        await ReceiptStorage.receiptsDir(),
      );
      final trash = await ReceiptStorage.listJpgs(
        await ReceiptStorage.trashDir(),
      );
      final device = await DeviceImages.sync(appFiles: [...saved, ...trash]);

      final encrypted = await Vault.names();
      final plain = await Vault.plainNames(); // decrypted on purpose
      final now = DateTime.now();

      final targets =
          device.where((f) {
            final name = f.path.split(Platform.pathSeparator).last;
            final m = f.lastModifiedSync();
            return m.year == now.year &&
                m.month == now.month &&
                m.day == now.day &&
                !encrypted.contains(name) &&
                !plain.contains(name) &&
                !_skipped.contains(f.path);
          }).toList();
      if (targets.isEmpty) return 0;

      // Only images with a safe backup are removed from the gallery.
      final safe = <File>[];
      for (final f in targets) {
        if (await VaultBackup.backup(f, key)) safe.add(f);
      }

      final result = await Vault.encryptFiles(safe);

      final after = await Vault.names();
      for (final f in targets) {
        final name = f.path.split(Platform.pathSeparator).last;
        if (!after.contains(name)) _skipped.add(f.path);
      }

      return result.done;
    } catch (e) {
      debugPrint('Auto encrypt failed: $e');
      return 0;
    }
  }
}
