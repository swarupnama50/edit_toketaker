import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:token_taker/device_images.dart';
import 'package:token_taker/vault_backup.dart';

/// "Encrypted" = hidden from the phone gallery, visible only inside the app.
/// The image stays in the app's private folder and still shows in Tokens.
class Vault {
  Vault._();

  static const _key = 'encrypted_names';

  static String _nameOf(File f) => f.path.split(Platform.pathSeparator).last;

  static Future<Set<String>> names() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getStringList(_key) ?? <String>[]).toSet();
  }

  static final Set<String> _twinSkipped = {};

  /// Removes today's gallery copies of app images (no second encrypted copy).
  static Future<void> removeTodayTwins(List<File> files) async {
    final now = DateTime.now();
    final today =
        files.where((f) {
          final m = f.lastModifiedSync();
          return m.year == now.year &&
              m.month == now.month &&
              m.day == now.day &&
              !_twinSkipped.contains(_nameOf(f));
        }).toList();

    final twins = await _galleryTwins(today);
    if (twins.isEmpty) return;

    final deleted =
        (await PhotoManager.editor.deleteWithIds(
          twins.values.map((a) => a.id).toList(),
        )).toSet();

    // If you decline, don't ask again until the app restarts.
    for (final e in twins.entries) {
      if (!deleted.contains(e.value.id)) _twinSkipped.add(e.key);
    }
  }

  static Future<void> _write(Set<String> s) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_key, s.toList());
  }

  static Future<void> markAll(Iterable<String> fileNames) async {
    final s = await names();
    s.addAll(fileNames);
    await _write(s);
  }

  static const _plainKey = 'decrypted_names';

  /// Images the user decrypted on purpose. Auto-encrypt skips these.
  static Future<Set<String>> plainNames() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getStringList(_plainKey) ?? <String>[]).toSet();
  }

  static Future<void> _writePlain(Set<String> s) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_plainKey, s.toList());
  }

  /// Call when the user encrypts an image manually again.
  static Future<void> unmarkPlain(Iterable<String> fileNames) async {
    final s = await plainNames();
    s.removeAll(fileNames);
    await _writePlain(s);
  }

  /// Puts each image back in the phone gallery and removes the encrypted mark.
  static Future<({int done, int failed})> decryptFiles(List<File> files) async {
    final ps = await PhotoManager.requestPermissionExtend();
    if (!ps.hasAccess) return (done: 0, failed: files.length);

    final names = await Vault.names();
    final plain = await plainNames();
    var done = 0;
    var failed = 0;

    for (final f in files) {
      final name = _nameOf(f);
      if (!names.contains(name)) continue;

      try {
        final bytes = await f.readAsBytes();
        final modified = f.lastModifiedSync();
        final isDev = DeviceImages.isDevice(f);

        // App receipts keep their own name (so the duplicate check still
        // recognises the gallery copy). Device images get a normal photo name.
        final galleryName =
            isDev ? 'IMG_${modified.millisecondsSinceEpoch}.jpg' : name;
        final asset = await PhotoManager.editor.saveImage(
          bytes,
          filename: galleryName,
          title: galleryName,
        );

        names.remove(name);
        await VaultBackup.remove(name);

        if (isDev) {
          // Device copies are named after the gallery id, so follow the new id.
          final newName =
              '${DeviceImages.prefix}${asset.id.replaceAll(RegExp(r'[^A-Za-z0-9]'), '_')}.jpg';
          final target = File('${f.parent.path}/$newName');
          await f.rename(target.path);
          await target.setLastModified(modified);
          plain.add(newName);
        } else {
          plain.add(name);
        }
        done++;
      } catch (e) {
        debugPrint('Could not decrypt $name: $e');
        failed++;
      }
    }

    await _write(names);
    await _writePlain(plain);
    return (done: done, failed: failed);
  }

  /// Call when an image is deleted forever.
  static Future<void> forget(Iterable<String> fileNames) async {
    final s = await names();
    s.removeAll(fileNames);
    await _write(s);
  }

  /// Finds the phone-gallery copy of each app receipt (same file name).
  static Future<Map<String, AssetEntity>> _galleryTwins(
    List<File> files,
  ) async {
    final out = <String, AssetEntity>{};
    try {
      final app = files.where((f) => !DeviceImages.isDevice(f)).toList();
      if (app.isEmpty) return out;

      final ps = await PhotoManager.requestPermissionExtend();
      if (!ps.hasAccess) return out;

      var oldest = DateTime.now();
      for (final f in app) {
        final m = f.lastModifiedSync();
        if (m.isBefore(oldest)) oldest = m;
      }
      final start = DateTime(oldest.year, oldest.month, oldest.day);

      final option = FilterOptionGroup(
        imageOption: const FilterOption(needTitle: true),
        createTimeCond: DateTimeCond(
          min: start,
          max: DateTime.now().add(const Duration(days: 1)),
        ),
      );
      final paths = await PhotoManager.getAssetPathList(
        onlyAll: true,
        type: RequestType.image,
        filterOption: option,
      );
      if (paths.isEmpty) return out;
      final assets = await paths.first.getAssetListRange(start: 0, end: 2000);

      for (final f in app) {
        final name = _nameOf(f).toLowerCase();
        for (final a in assets) {
          if ((a.title ?? '').toLowerCase() == name) {
            out[_nameOf(f)] = a;
            break;
          }
        }
      }
    } catch (e) {
      debugPrint('Could not look for gallery copies: $e');
    }
    return out;
  }

  /// Removes the gallery copies and marks the images as encrypted.
  /// An image is marked only after its gallery copy is really gone.
  static Future<({int done, int failed})> encryptFiles(List<File> files) async {
    final names = await Vault.names();
    final pending = files.where((f) => !names.contains(_nameOf(f))).toList();
    final twins = await _galleryTwins(pending);

    final toDelete = <String, String>{}; // file name -> gallery id
    final done = <String>{};

    for (final f in pending) {
      final name = _nameOf(f);
      if (DeviceImages.isDevice(f)) {
        toDelete[name] = name.substring(
          DeviceImages.prefix.length,
          name.length - 4,
        );
      } else {
        final twin = twins[name];
        if (twin != null) {
          toDelete[name] = twin.id;
        } else {
          done.add(name); // no copy in the gallery, already hidden
        }
      }
    }

    var failed = 0;
    if (toDelete.isNotEmpty) {
      try {
        // Android asks the user to confirm.
        final deleted =
            (await PhotoManager.editor.deleteWithIds(
              toDelete.values.toList(),
            )).toSet();
        for (final e in toDelete.entries) {
          if (deleted.contains(e.value)) {
            done.add(e.key);
          } else {
            failed++;
          }
        }
      } catch (e) {
        debugPrint('Could not delete gallery copies: $e');
        failed += toDelete.length;
      }
    }

    await markAll(done); // reads the latest list before saving
    return (done: done.length, failed: failed);
  }
}
