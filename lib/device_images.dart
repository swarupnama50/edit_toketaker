import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:token_taker/vault.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:token_taker/vault_backup.dart';
import 'package:token_taker/app_permissions.dart';

/// Today's photos from the phone gallery (screenshots, camera, etc.),
/// copied into the app so they behave like normal receipt files.
class DeviceImages {
  DeviceImages._();

  static const String prefix = 'dev_';
  static const String _folderName = 'device_images';
  static const String _hiddenKey = 'device_hidden_ids';
  static const String _deletedKey = 'deleted_app_names';

  /// Never import the gallery copy of an app image that was deleted forever.
  static Future<void> ignoreName(String name) async {
    final prefs = await SharedPreferences.getInstance();
    final list = prefs.getStringList(_deletedKey) ?? <String>[];
    await prefs.setStringList(_deletedKey, [...list, name.toLowerCase()]);
  }

  static const int _dupSeconds = 90;
  static const int _maxSide = 2400;

  static String _nameOf(File f) => f.path.split(Platform.pathSeparator).last;
  static bool isDevice(File f) => _nameOf(f).startsWith(prefix);

  static String _idOf(File f) {
    final n = _nameOf(f);
    return n.substring(prefix.length, n.length - 4);
  }

  static String _safe(String id) => id.replaceAll(RegExp(r'[^A-Za-z0-9]'), '_');

  static String nameForId(String id) => '$prefix${_safe(id)}.jpg';

  /// An edited image may show again, even if it was removed before.
  static Future<void> unhide(String id) async {
    final prefs = await SharedPreferences.getInstance();
    final list = List<String>.from(prefs.getStringList(_hiddenKey) ?? []);
    if (list.remove(_safe(id))) await prefs.setStringList(_hiddenKey, list);
  }

  static bool _isToday(DateTime d) {
    final n = DateTime.now();
    return d.year == n.year && d.month == n.month && d.day == n.day;
  }

  static Future<Directory> _folder() async {
    final app = await getApplicationDocumentsDirectory();
    final dir = Directory('${app.path}/$_folderName');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  static Future<Directory> folder() => _folder();

  /// Device copies already stored in the app.
  static Future<List<File>> cached() async {
    final dir = await _folder();
    return dir
        .listSync()
        .whereType<File>()
        .where((f) => isDevice(f) && f.path.toLowerCase().endsWith('.jpg'))
        .toList();
  }

  static Future<List<File>>? _running;

  /// [appFiles] = every receipt the app saved (saved + trash), used to skip
  /// images the app itself put in the phone gallery.
  static Future<List<File>>? _queued;
  static List<File> _latest = [];

  static Future<List<File>> sync({required List<File> appFiles}) {
    _latest = appFiles;
    final current = _running;
    if (current == null) return _start();
    return _queued ??= current.then((_) {}, onError: (_) {}).then((_) {
      _queued = null;
      return _start();
    });
  }

  static Future<List<File>> _start() =>
      _running = _sync(_latest).whenComplete(() => _running = null);

  static Future<List<File>> _sync(List<File> appFiles) async {
    try {
      await Vault.findEdits();
    } catch (e) {
      debugPrint('Could not look for edits: $e');
    }
    final encrypted = await Vault.names();
    final exported = await Vault.exports(); // downloaded by the user
    final edited = await Vault.editedIds();
    final editedNames = edited.map(nameForId).toSet();

    final keep = <File>[];
    for (final f in await cached()) {
      if (_isToday(f.lastModifiedSync()) ||
          encrypted.contains(_nameOf(f)) ||
          exported.containsKey(_nameOf(f)) ||
          editedNames.contains(_nameOf(f))) {
        keep.add(f);
      } else {
        try {
          await f.delete();
        } catch (_) {}
      }
    }
    try {
      if (!await AppPermissions.hasPhotos()) return keep;

      final now = DateTime.now();
      final start = DateTime(now.year, now.month, now.day);
      final option = FilterOptionGroup(
        imageOption: const FilterOption(needTitle: true),
        createTimeCond: DateTimeCond(
          min: start,
          max: start.add(const Duration(days: 1)),
        ),
        orders: [
          const OrderOption(type: OrderOptionType.createDate, asc: false),
        ],
      );

      final paths = await PhotoManager.getAssetPathList(
        onlyAll: true,
        type: RequestType.image,
        filterOption: option,
      );
      final assets =
          paths.isEmpty
              ? <AssetEntity>[]
              : await paths.first.getAssetListRange(start: 0, end: 5000);

      final prefs = await SharedPreferences.getInstance();
      final hidden = (prefs.getStringList(_hiddenKey) ?? <String>[]).toSet();
      final deleted = (prefs.getStringList(_deletedKey) ?? <String>[]).toSet();
      final byId = {for (final f in keep) _idOf(f): f};
      final liveIds = <String>{};
      final result = <File>[];
      final folder = await _folder();

      for (final a in assets) {
        final id = _safe(a.id);
        if (hidden.contains(id)) continue;
        if (edited.contains(a.id)) continue; // handled below
        // Never import a copy made by the Download button.
        if (exported.containsValue(a.id) ||
            (a.title ?? '').startsWith(prefix)) {
          continue;
        }
        if (deleted.contains((a.title ?? '').toLowerCase())) continue;
        liveIds.add(id);

        final existing = byId[id];
        if (existing != null) {
          result.add(existing);
          continue;
        }

        // Already in Trash or saved: don't import a second copy.
        final docs = folder.parent.path;
        if (await File('$docs/trash_receipts/$prefix$id.jpg').exists() ||
            await File('$docs/saved_receipts/$prefix$id.jpg').exists()) {
          continue;
        }

        if (await _isDuplicate(a, appFiles)) continue;

        final file = await _import(a, File('${folder.path}/$prefix$id.jpg'));
        if (file != null) result.add(file);
      }

      // Edited downloads, whatever their date.
      final app = await getApplicationDocumentsDirectory();
      for (final galleryId in edited) {
        final a = await AssetEntity.fromId(galleryId);
        final id = _safe(galleryId);
        if (a == null || hidden.contains(id)) continue;
        liveIds.add(id);

        // Already moved to Trash or restored: don't import it again.
        final name = nameForId(galleryId);
        if (await File('${app.path}/trash_receipts/$name').exists() ||
            await File('${app.path}/saved_receipts/$name').exists()) {
          continue;
        }

        final target = File('${folder.path}/$name');
        final when = a.modifiedDateTime;
        if (!await target.exists() ||
            (await target.lastModified()).isBefore(when)) {
          await PhotoManager.clearFileCache();
          if (await _import(a, target) == null) continue;
          await target.setLastModified(when);
          PaintingBinding.instance.imageCache.clear(); // show the new picture
        }
        result.add(target);
      }

      // Not in the gallery any more. Keep it if it is encrypted or has an
      // encrypted backup (encryption may still be finishing).
      // Otherwise the user deleted it from the phone.
      final encryptedNow = await Vault.names();
      final inResult = result.map((f) => f.path).toSet();

      for (final e in byId.entries) {
        final f = e.value;
        final name = _nameOf(f);
        final marked = encryptedNow.contains(name);

        // Downloaded: keep it, and don't mark it encrypted again.
        if (exported.containsKey(name)) {
          if (!inResult.contains(f.path)) result.add(f);
          continue;
        }

        if (marked || File('${VaultBackup.dir.path}/$name.enc').existsSync()) {
          if (!marked && !liveIds.contains(e.key)) {
            await Vault.markAll([name]);
          }
          if (!inResult.contains(f.path)) result.add(f);
        } else if (!liveIds.contains(e.key)) {
          try {
            await f.delete();
          } catch (_) {}
        }
      }

      return result;
    } catch (e) {
      debugPrint('Device images failed: $e');
      return keep;
    }
  }

  // ---------- duplicate check ----------

  static final Map<String, (int, int)> _dimCache = {};

  static Future<(int, int)?> _dims(File f) async {
    final c = _dimCache[f.path];
    if (c != null) return c;
    try {
      final buffer = await ui.ImmutableBuffer.fromUint8List(
        await f.readAsBytes(),
      );
      final d = await ui.ImageDescriptor.encoded(buffer);
      final r = (d.width, d.height);
      d.dispose();
      buffer.dispose();
      _dimCache[f.path] = r;
      return r;
    } catch (_) {
      return null;
    }
  }

  static Future<bool> _isDuplicate(AssetEntity a, List<File> appFiles) async {
    final title = (a.title ?? '').toLowerCase();
    final created = a.createDateTime;

    for (final f in appFiles) {
      if (title.isNotEmpty && _nameOf(f).toLowerCase() == title) return true;

      final diff = created.difference(f.lastModifiedSync()).inSeconds.abs();
      if (diff > _dupSeconds) continue;

      final d = await _dims(f);
      if (d == null) continue;
      final same = d.$1 == a.width && d.$2 == a.height;
      final swapped = d.$1 == a.height && d.$2 == a.width;
      if (same || swapped) return true;
    }
    return false;
  }

  // ---------- copy into the app (always JPG) ----------

  static Future<File?> _import(AssetEntity a, File target) async {
    try {
      final title = (a.title ?? '').toLowerCase();
      final isJpg = title.endsWith('.jpg') || title.endsWith('.jpeg');
      final longest = math.max(a.width, a.height);
      final big = longest > _maxSide;

      Uint8List? bytes;
      if (isJpg && longest > 0) {
        bytes = await a.originBytes;
      } else {
        final s = (longest > 0 && big) ? _maxSide / longest : 1.0;
        final size =
            longest > 0
                ? ThumbnailSize((a.width * s).round(), (a.height * s).round())
                : const ThumbnailSize(1600, 1600);
        bytes = await a.thumbnailDataWithSize(
          size,
          format: ThumbnailFormat.jpeg,
          quality: 95,
        );
      }
      if (bytes == null) return null;

      await target.writeAsBytes(bytes, flush: true);
      await target.setLastModified(a.createDateTime);
      return target;
    } catch (e) {
      debugPrint('Could not import ${a.id}: $e');
      return null;
    }
  }

  /// Removes a device image from the app Gallery only (not from the phone).
  static Future<void> hide(File f) async {
    final prefs = await SharedPreferences.getInstance();
    final list = List<String>.from(prefs.getStringList(_hiddenKey) ?? []);
    final id = _idOf(f);
    if (!list.contains(id)) list.add(id);
    await prefs.setStringList(_hiddenKey, list);
    await Vault.forget([_nameOf(f)]);
    await VaultBackup.remove(_nameOf(f));
    if (await f.exists()) await f.delete();
  }
}
