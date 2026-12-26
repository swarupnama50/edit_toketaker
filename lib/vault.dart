import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:token_taker/device_images.dart';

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

  // Gallery copies made by the Download button: "file name|gallery id".
  static const _exportKey = 'exported_gallery_ids';

  static Future<Map<String, String>> exports() async {
    final prefs = await SharedPreferences.getInstance();
    return {
      for (final e in prefs.getStringList(_exportKey) ?? <String>[])
        e.substring(0, e.indexOf('|')): e.substring(e.indexOf('|') + 1),
    };
  }

  static Future<void> _writeExports(Map<String, String> m) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_exportKey, [
      for (final e in m.entries) '${e.key}|${e.value}',
    ]);
  }

  /// Puts the images in the phone gallery. Auto encrypt will skip them.
  static Future<({int done, int failed})> download(List<File> files) async {
    final ps = await PhotoManager.requestPermissionExtend();
    if (!ps.hasAccess) return (done: 0, failed: files.length);

    final encrypted = await names();
    final twins = await _galleryTwins(files);
    final exported = await exports();
    var done = 0;
    var failed = 0;

    for (final f in files) {
      final name = _nameOf(f);
      try {
        final oldId = exported[name];
        final inGallery =
            (oldId != null && await AssetEntity.fromId(oldId) != null) ||
            twins.containsKey(name) ||
            // A device image never encrypted still has its original.
            (DeviceImages.isDevice(f) && !encrypted.contains(name));

        if (!inGallery) {
          final asset = await PhotoManager.editor.saveImageWithPath(
            f.path,
            title: name,
          );
          exported[name] = asset.id;
          await _writeExports(exported);
        }

        // Mark as downloaded before removing the encrypted mark.
        await _writePlain((await plainNames())..add(name));
        await _write((await names())..remove(name));
        done++;
      } catch (e) {
        debugPrint('Download failed for $name: $e');
        failed++;
      }
    }
    return (done: done, failed: failed);
  }

  /// App images that still have a copy in the phone gallery.
  static Future<Set<String>> twinNames(List<File> files) async =>
      (await _galleryTwins(files)).keys.toSet();

  /// Call when an image is deleted forever.
  static Future<void> forget(Iterable<String> fileNames) async {
    final s = await names();
    s.removeAll(fileNames);
    await _write(s);
    await unmarkPlain(fileNames);
    final m = await exports();
    m.removeWhere((name, _) => fileNames.contains(name));
    await _writeExports(m);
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
    final twins = await _galleryTwins(files);
    final exported = await exports();
    final pending =
        files
            .where(
              (f) =>
                  !names.contains(_nameOf(f)) || twins.containsKey(_nameOf(f)),
            )
            .toList();

    final toDelete = <String, String>{}; // file name -> gallery id
    final done = <String>{};

    for (final f in pending) {
      final name = _nameOf(f);
      final exportId = exported[name];
      if (exportId != null) {
        // Downloaded copy. It may already be deleted from the phone.
        if (await AssetEntity.fromId(exportId) != null) {
          toDelete[name] = exportId;
        } else {
          done.add(name);
        }
      } else if (DeviceImages.isDevice(f)) {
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
    // Only images really encrypted stop being "downloaded".
    await unmarkPlain(done);
    final left = await exports();
    left.removeWhere((name, _) => done.contains(name));
    await _writeExports(left);
    return (done: done.length, failed: failed);
  }
}
