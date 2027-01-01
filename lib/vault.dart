import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:token_taker/device_images.dart';
import 'package:token_taker/app_permissions.dart';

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
        var asset = oldId == null ? null : await AssetEntity.fromId(oldId);
        asset ??= twins[name];
        // A screenshot or other phone image still has its original. It is not
        // a download, so it is never recorded and never removed by the lock.
        final original = DeviceImages.isDevice(f) && !encrypted.contains(name);
        if (asset == null && !original) {
          asset = await PhotoManager.editor.saveImageWithPath(
            f.path,
            title: name,
          );
        }
        if (asset != null) {
          exported[name] = asset.id;
          await _writeExports(exported);
          await _remember(asset);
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

  /// Call when an image is deleted forever. The downloaded gallery copy stays
  /// recorded, so the lock button can still remove it.
  static Future<void> forget(Iterable<String> fileNames) async {
    final s = await names();
    s.removeAll(fileNames);
    await _write(s);
    final m = await exports();
    await unmarkPlain(fileNames.where((n) => !m.containsKey(n)));
  }

  // ---------- edits of downloaded images ----------

  static const _editedKey = 'edited_gallery_ids';
  static const _lookKey = 'download_looks'; // "id|saved at|changed at|look"

  static Future<Set<String>> editedIds() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getStringList(_editedKey) ?? <String>[]).toSet();
  }

  /// An edited image shows in the app. It is not a download, so the lock
  /// button leaves it alone, and auto encrypt skips it too.
  static Future<void> _addEdited(String id) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_editedKey, [
      ...await editedIds()
        ..add(id),
    ]);
    final name = DeviceImages.nameForId(id);
    await _writePlain((await plainNames())..add(name));
    await DeviceImages.unhide(id);
  }

  static Future<Map<String, List<String>>> _looks() async {
    final prefs = await SharedPreferences.getInstance();
    return {
      for (final e in prefs.getStringList(_lookKey) ?? <String>[])
        e.split('|').first: e.split('|'),
    };
  }

  /// Notes how a gallery copy looks, to notice a later change.
  static Future<void> _remember(AssetEntity a, {String? savedAt}) async {
    try {
      await PhotoManager.clearFileCache(); // never read an old cached file
      final bytes = await a.originBytes;
      if (bytes == null) return;
      final all = await _looks();
      all[a.id] = [
        a.id,
        savedAt ?? '${DateTime.now().millisecondsSinceEpoch ~/ 1000 - 5}',
        '${a.modifiedDateSecond ?? 0}',
        '${a.width}x${a.height}x${bytes.length}',
      ];
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_lookKey, [
        for (final v in all.values) v.join('|'),
      ]);
    } catch (e) {
      debugPrint('Could not note ${a.id}: $e');
    }
  }

  /// "name(1).jpg", "name~2.jpg", "name_1.jpg" are copies of "name.jpg".
  static bool _isCopyOf(String title, String name) {
    final base = name.substring(0, name.lastIndexOf('.')).toLowerCase();
    final t = title.toLowerCase();
    if (!t.startsWith(base)) return false;
    return !RegExp(r'^[a-z0-9]').hasMatch(t.substring(base.length));
  }

  /// The download is no longer in the gallery, so there is nothing to lock.
  static Future<void> _dropDownload(String name) async {
    final m = await exports();
    m.remove(name);
    await _writeExports(m);
    if (!name.startsWith(DeviceImages.prefix)) await unmarkPlain([name]);
  }

  /// Looks for edited, replaced or deleted downloads.
  static Future<void> findEdits() async {
    // With limited access a missing image does not mean it was deleted.
    if (!await AppPermissions.hasFullPhotos()) return;
    final downloads = await exports();
    if (downloads.isEmpty) return;

    final looks = await _looks();
    final known = {...downloads.values, ...await editedIds()};

    // 1. The editor saved a new copy.
    final paths = await PhotoManager.getAssetPathList(
      onlyAll: true,
      type: RequestType.image,
      filterOption: FilterOptionGroup(
        imageOption: const FilterOption(needTitle: true),
        orders: [
          const OrderOption(type: OrderOptionType.updateDate, asc: false),
        ],
      ),
    );
    if (paths.isNotEmpty) {
      final recent = await paths.first.getAssetListRange(start: 0, end: 300);
      for (final a in recent) {
        if (known.contains(a.id)) continue;
        for (final e in downloads.entries) {
          final savedAt = int.tryParse(looks[e.value]?[1] ?? '');
          if (savedAt != null &&
              (a.modifiedDateSecond ?? 0) >= savedAt &&
              _isCopyOf(a.title ?? '', e.key)) {
            await _addEdited(a.id);
            break;
          }
        }
      }
    }

    // 2. The download itself was changed or deleted.
    for (final e in downloads.entries) {
      final a = await AssetEntity.fromId(e.value);
      if (a == null) {
        await _dropDownload(e.key);
        continue;
      }
      final old = looks[e.value];
      if (old != null && old[2] == '${a.modifiedDateSecond ?? 0}') continue;
      await _remember(a, savedAt: old?[1]);
      final now = (await _looks())[e.value];
      if (old != null && now != null && old[3] != now[3]) {
        await _dropDownload(e.key);
        await _addEdited(e.value);
      }
    }
  }

  /// Removes downloaded copies from the phone gallery, and nothing else.
  static Future<({int done, int failed})> encryptDownloads(
    Map<String, String> downloads,
  ) async {
    if (downloads.isEmpty) return (done: 0, failed: 0);
    var deleted = <String>{};
    try {
      // Android asks the user to confirm.
      deleted =
          (await PhotoManager.editor.deleteWithIds(
            downloads.values.toList(),
          )).toSet();
    } catch (e) {
      debugPrint('Could not delete gallery copies: $e');
    }
    final done = {
      for (final e in downloads.entries)
        if (deleted.contains(e.value)) e.key,
    };
    await markAll(done);
    await unmarkPlain(done);
    final left = await exports();
    left.removeWhere((name, _) => done.contains(name));
    await _writeExports(left);
    return (done: done.length, failed: downloads.length - done.length);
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
      final edited = await editedIds(); // an edited image is not a twin
      final assets =
          (await paths.first.getAssetListRange(
            start: 0,
            end: 2000,
          )).where((a) => !edited.contains(a.id)).toList();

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
