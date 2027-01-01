import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';
import 'package:token_taker/app_permissions.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:cryptography/cryptography.dart' as cg;
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:pointycastle/export.dart' as pc;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:token_taker/device_images.dart';
import 'package:token_taker/pattern_pad.dart';
import 'package:token_taker/receipttotal_calculate_sharehelper.dart';
import 'package:token_taker/saved_tokens.dart';
import 'package:token_taker/vault.dart';

/// Encrypted copies in a hidden shared folder. They survive uninstall and
/// open only with the pattern.
class VaultBackup {
  VaultBackup._();

  static final Directory dir = Directory(
    '/storage/emulated/0/Documents/.fm_cache',
  );
  static final Directory _oldDir = Directory(
    '/storage/emulated/0/Documents/.token_vault',
  );
  static const _store = FlutterSecureStorage();
  static const _keyName = 'vault_backup_key';

  static String _nameOf(File f) => f.path.split(Platform.pathSeparator).last;

  /// Moves the old folder to the new name once, and makes sure the folder exists.
  static void _prepare() {
    try {
      if (_oldDir.existsSync() && !dir.existsSync()) {
        try {
          _oldDir.renameSync(dir.path);
        } catch (_) {
          dir.createSync(recursive: true);
          for (final f in _oldDir.listSync().whereType<File>()) {
            f.copySync('${dir.path}/${f.uri.pathSegments.last}');
          }
          _oldDir.deleteSync(recursive: true);
        }
      }
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final nomedia = File('${dir.path}/.nomedia');
      if (!nomedia.existsSync()) nomedia.writeAsBytesSync(const []);
    } catch (e) {
      debugPrint('Vault folder prepare failed: $e');
    }
  }

  static Future<bool> _access() async {
    final ok = await _grant();
    if (ok) _prepare();
    return ok;
  }

  /// Remembers, across reinstalls, that an image is in Trash.
  static void setTrashed(String name, bool trashed) {
    try {
      final marker = File('${dir.path}/$name.trash');
      if (trashed) {
        _prepare();
        if (!marker.existsSync()) marker.writeAsBytesSync(const []);
      } else if (marker.existsSync()) {
        marker.deleteSync();
      }
    } catch (e) {
      debugPrint('Trash marker failed: $e');
    }
  }

  /// Adds the TR mark to backups made before this update.
  static Future<void> _addTrToOld(List<File> files) async {
    final prefs = await SharedPreferences.getInstance();
    final key = await _cached();
    if (key == null || prefs.getBool('tr_backup_done') == true) return;
    if (!await AppPermissions.hasFiles()) return;

    var ok = true;
    for (final f in [
      ...await DeviceImages.cached(),
      ...files.where(DeviceImages.isDevice),
    ]) {
      if (File('${dir.path}/${_nameOf(f)}.enc').existsSync()) {
        ok = await backup(f, key) && ok;
      }
    }
    if (ok) await prefs.setBool('tr_backup_done', true);
  }

  /// App images are always encrypted: mark them and back them up.
  static Future<void> secureAppImages(List<File> files) async {
    await _addTrToOld(files);
    // Also covers images trashed before this update.
    for (final f in files) {
      if (f.parent.path.endsWith('trash_receipts') && f.existsSync()) {
        setTrashed(_nameOf(f), true);
      }
    }
    final app = files.where((f) => !DeviceImages.isDevice(f)).toList();
    if (app.isEmpty) return;

    // Downloaded images stay unencrypted until encrypted by hand.
    final plain = await Vault.plainNames();
    await Vault.markAll(app.map(_nameOf).where((n) => !plain.contains(n)));

    final key = await _cached();
    if (key == null) return;

    final totals = await ReceiptTotals.loadAll();
    final numbers = await ReceiptNumbers.loadAll();

    for (final f in app) {
      final name = _nameOf(f);
      if (File('${dir.path}/$name.enc').existsSync()) continue;
      await backup(f, key, total: totals[name], number: numbers[name]);
    }
  }

  static Future<bool> _grant() async {
    final sdk = (await DeviceInfoPlugin().androidInfo).version.sdkInt;
    final p = sdk >= 30 ? Permission.manageExternalStorage : Permission.storage;
    if (await p.isGranted) return true;
    return (await p.request()).isGranted;
  }

  static Future<Uint8List?> _cached() async {
    final k = await _store.read(key: _keyName);
    return k == null ? null : base64Decode(k);
  }

  /// Key saved after the first pattern setup. Null if the pattern was never created.
  static Future<Uint8List?> cachedKey() => _cached();

  // ---------- crypto ----------

  static Uint8List _derive(List<int> pattern, Uint8List salt) {
    final kd = pc.PBKDF2KeyDerivator(pc.HMac(pc.SHA256Digest(), 64))
      ..init(pc.Pbkdf2Parameters(salt, 100000, 32));
    return kd.process(Uint8List.fromList(utf8.encode(pattern.join('-'))));
  }

  static final _aes = cg.AesGcm.with256bits();

  static Future<Uint8List> _seal(Uint8List data, Uint8List key) async {
    final box = await _aes.encrypt(data, secretKey: cg.SecretKey(key));
    return box.concatenation(); // iv + ciphertext + tag, same as before
  }

  static Future<Uint8List> _open(Uint8List blob, Uint8List key) async {
    final box = cg.SecretBox.fromConcatenation(
      blob,
      nonceLength: 12,
      macLength: 16,
    );
    return Uint8List.fromList(
      await _aes.decrypt(box, secretKey: cg.SecretKey(key)),
    );
  }

  // ---------- key (pattern asked only when there is no cached key) ----------

  static Future<Uint8List?> ensureKey(BuildContext context) async {
    final cached = await _cached();
    if (cached != null) return cached;
    if (!await _access()) return null;

    final saltFile = File('${dir.path}/salt.bin');
    final checkFile = File('${dir.path}/check.bin');
    Uint8List? key;

    if (saltFile.existsSync() && checkFile.existsSync()) {
      // Reinstall: the vault already exists, ask for the pattern.
      final salt = await saltFile.readAsBytes();
      final check = await checkFile.readAsBytes();
      var title = 'Draw your pattern';
      while (true) {
        if (!context.mounted) return null;
        final p = await askPattern(context, title);
        if (p == null) return null;
        final k = await Isolate.run(() => _derive(p, salt));
        try {
          await _open(check, k);
          key = k;
          break;
        } catch (_) {
          title = 'Wrong pattern. Try again';
        }
      }
    } else {
      // Old backups exist but salt/check is missing: don't overwrite.
      if (dir.existsSync() &&
          dir.listSync().any((f) => f.path.endsWith('.enc'))) {
        debugPrint('salt.bin or check.bin missing, pattern not replaced');
        return null;
      }
      // First time: create the pattern.
      var title = 'Create a pattern';
      while (true) {
        if (!context.mounted) return null;
        final a = await askPattern(context, title);
        if (a == null || !context.mounted) return null;
        final b = await askPattern(context, 'Draw it again to confirm');
        if (b == null) return null;
        if (a.join('-') != b.join('-')) {
          title = 'Did not match. Create a pattern again';
          continue;
        }
        final rnd = Random.secure();
        final salt = Uint8List.fromList(
          List.generate(16, (_) => rnd.nextInt(256)),
        );
        final k = await Isolate.run(() => _derive(a, salt));
        await dir.create(recursive: true);
        await File('${dir.path}/.nomedia').writeAsBytes(const []);
        await saltFile.writeAsBytes(salt, flush: true);
        await checkFile.writeAsBytes(
          await _seal(Uint8List.fromList(utf8.encode('token_taker_ok')), k),
          flush: true,
        );
        key = k;
        break;
      }
    }

    await _store.write(key: _keyName, value: base64Encode(key));
    return key;
  }

  // ---------- backup one image ----------

  static Future<bool> backup(
    File f,
    Uint8List key, {
    int? total,
    ReceiptNumber? number,
  }) async {
    try {
      _prepare();
      final name = _nameOf(f);
      await TrHistory.load();
      final meta = utf8.encode(
        jsonEncode({
          'ms': f.lastModifiedSync().millisecondsSinceEpoch,
          'dev': DeviceImages.isDevice(f),
          'total': total,
          'no': number?.no,
          'tr':
              DeviceImages.isDevice(f)
                  ? TrHistory.wasOn(f.lastModifiedSync())
                  : number?.tr,
        }),
      );
      final img = await f.readAsBytes();
      final head = ByteData(4)..setUint32(0, meta.length);
      final plain =
          (BytesBuilder()
                ..add(head.buffer.asUint8List())
                ..add(meta)
                ..add(img))
              .toBytes();
      final sealed = await _seal(plain, key);
      final tmp = File('${dir.path}/$name.tmp');
      await tmp.writeAsBytes(sealed, flush: true);
      await tmp.rename('${dir.path}/$name.enc');
      return true;
    } catch (e) {
      debugPrint('Backup failed: $e');
      return false;
    }
  }

  static Future<void> remove(String name) async {
    setTrashed(name, false);
    try {
      final f = File('${dir.path}/$name.enc');
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  // ---------- restore everything after reinstall ----------

  static const _doneKey = 'vault_restore_done';
  static const _skippedKey = 'vault_restore_skipped';
  static Future<int>? _restoring;

  /// Only one restore runs at a time.
  static Future<int> restoreAll(Uint8List key, {VoidCallback? onProgress}) =>
      _restoring ??= _restoreAll(
        key,
        onProgress,
      ).whenComplete(() => _restoring = null);

  /// Backed up images that are missing in the app.
  static Future<Map<String, File>> _missing() async {
    final pending = <String, File>{};
    if (!dir.existsSync()) return pending;
    final receipts = await ReceiptStorage.receiptsDir();
    final trash = await ReceiptStorage.trashDir();
    final devDir = await DeviceImages.folder();

    for (final e in dir.listSync().whereType<File>()) {
      final fname = _nameOf(e);
      if (!fname.endsWith('.enc')) continue;
      final name = fname.substring(0, fname.length - 4);
      final folder = name.startsWith(DeviceImages.prefix) ? devDir : receipts;
      if (File('${folder.path}/$name').existsSync() ||
          File('${trash.path}/$name').existsSync()) {
        continue;
      }
      pending[name] = e;
    }
    return pending;
  }

  static Future<int> _restoreAll(
    Uint8List key,
    VoidCallback? onProgress,
  ) async {
    // The user pressed Cancel: only Settings can restore.
    final prefs = await SharedPreferences.getInstance();
    final pending =
        prefs.getBool(_skippedKey) == true
            ? <String, File>{}
            : await _missing();
    if (pending.isEmpty) {
      _failed = 0;
      return 0;
    }

    final receipts = await ReceiptStorage.receiptsDir();
    final devDir = await DeviceImages.folder();

    // Mark first, so sync does not delete them while restoring.
    await Vault.markAll(pending.keys);

    var count = 0;

    Future<void> restoreOne(String name, File source) async {
      try {
        final isDev = name.startsWith(DeviceImages.prefix);
        final trashed = File('${dir.path}/$name.trash').existsSync();
        final folder =
            trashed
                ? await ReceiptStorage.trashDir()
                : (isDev ? devDir : receipts);
        final path = '${folder.path}/$name';

        final plain = await _open(await source.readAsBytes(), key);
        final len = ByteData.sublistView(plain, 0, 4).getUint32(0);
        final meta =
            jsonDecode(utf8.decode(plain.sublist(4, 4 + len)))
                as Map<String, dynamic>;
        final when = DateTime.fromMillisecondsSinceEpoch(meta['ms'] as int);
        if (isDev && meta['tr'] != null) {
          await TrHistory.keep(when, meta['tr'] == true);
        }

        if (!isDev) {
          if (meta['total'] != null) {
            await ReceiptTotals.save(name, (meta['total'] as num).toInt());
          }
          if (meta['no'] != null) {
            await ReceiptNumbers.save(
              name,
              (meta['no'] as num).toInt(),
              meta['tr'] == true,
            );
          }
          final n = DateTime.now();
          if (!trashed && when.isBefore(DateTime(n.year, n.month, n.day))) {
            await File('$path.restored').writeAsString('restored', flush: true);
          }
        }

        // Write to a temp file, so a half written image is never shown.
        final tmp = File('$path.tmp');
        await tmp.writeAsBytes(plain.sublist(4 + len), flush: true);
        await tmp.setLastModified(when);
        await tmp.rename(path);
        count++;
      } catch (err) {
        debugPrint('Restore failed for $name: $err');
      }
    }

    // ReceiptTotals/Numbers saves stay safe if done one at a time,
    // so app images go one by one and device images go 3 at a time.
    final device =
        pending.entries
            .where((e) => e.key.startsWith(DeviceImages.prefix))
            .toList();
    final app = pending.entries.where(
      (e) => !e.key.startsWith(DeviceImages.prefix),
    );

    for (final e in app) {
      await restoreOne(e.key, e.value);
      if (count % 3 == 0) onProgress?.call();
    }
    for (var i = 0; i < device.length; i += 3) {
      await Future.wait(
        device.skip(i).take(3).map((e) => restoreOne(e.key, e.value)),
      );
      onProgress?.call();
    }

    _failed = pending.length - count;
    return count;
  }

  static int _failed = 0;

  static Future<bool?> _askRestore(BuildContext context, int count) =>
      showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder:
            (dialogContext) => AlertDialog(
              title: const Text('Restore encrypted images?'),
              content: Text(
                '$count encrypted ${count == 1 ? 'image' : 'images'} found. '
                'If you cancel, you can restore later from Settings.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialogContext, true),
                  child: const Text('Restore'),
                ),
              ],
            ),
      );

  /// Restore button in Settings. Returns the message to show,
  /// or null if the user closed the pattern screen.
  static Future<String?> restoreFromSettings(BuildContext context) async {
    if (!await _access()) return 'Storage permission is needed to restore.';
    if ((await _missing()).isEmpty) return 'Nothing to restore.';
    if (!context.mounted) return null;

    final key = await ensureKey(context); // asks the pattern
    if (key == null || !context.mounted) return null;

    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_skippedKey);
    if (!context.mounted) return null;

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder:
          (_) => const PopScope(
            canPop: false,
            child: Center(child: CircularProgressIndicator()),
          ),
    );
    final navigator = Navigator.of(context, rootNavigator: true);
    try {
      final n = await restoreAll(key);
      if (_failed == 0) await prefs.setBool(_doneKey, true);
      await secureAppImages([
        ...await ReceiptStorage.listJpgs(await ReceiptStorage.receiptsDir()),
        ...await ReceiptStorage.listJpgs(await ReceiptStorage.trashDir()),
      ]);
      final done = '$n ${n == 1 ? 'image' : 'images'} restored.';
      return _failed == 0 ? done : '$done $_failed could not be restored.';
    } catch (e) {
      return 'Could not restore: $e';
    } finally {
      navigator.pop(); // close the loading circle
    }
  }

  /// Runs after a fresh install until the restore has finished once.

  static Future<int> startupRestore(
    BuildContext context, {
    VoidCallback? onProgress,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    var key = await _cached();
    if (prefs.getBool(_doneKey) == true && key != null) return 0;
    if (prefs.getBool(_skippedKey) == true) return 0;
    if (!await _access() || !context.mounted) return 0;

    // Ask before restoring, if there is anything to restore.
    final count = (await _missing()).length;
    if (count > 0) {
      if (!context.mounted) return 0;
      final restore = await _askRestore(context, count);
      if (restore == false) await prefs.setBool(_skippedKey, true);
      if (restore != true || !context.mounted) return 0;
    }

    if (!context.mounted) return 0;
    key ??= await ensureKey(context); // creates or asks for the pattern
    if (key == null) return 0;

    final n = await restoreAll(key, onProgress: onProgress);
    if (_failed == 0) await prefs.setBool(_doneKey, true);

    // Back up anything saved before the pattern existed.
    await secureAppImages([
      ...await ReceiptStorage.listJpgs(await ReceiptStorage.receiptsDir()),
      ...await ReceiptStorage.listJpgs(await ReceiptStorage.trashDir()),
    ]);
    return n;
  }
}
