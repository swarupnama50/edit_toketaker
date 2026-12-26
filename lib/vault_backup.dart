import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:encrypt/encrypt.dart' as enc;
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

  /// App images are always encrypted: mark them and back them up.
  static Future<void> secureAppImages(List<File> files) async {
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

  static Uint8List _seal(Uint8List data, Uint8List key) {
    final iv = enc.IV.fromSecureRandom(12);
    final aes = enc.Encrypter(enc.AES(enc.Key(key), mode: enc.AESMode.gcm));
    final out = aes.encryptBytes(data, iv: iv).bytes;
    return (BytesBuilder()
          ..add(iv.bytes)
          ..add(out))
        .toBytes();
  }

  static Uint8List _open(Uint8List blob, Uint8List key) {
    final iv = enc.IV(Uint8List.sublistView(blob, 0, 12));
    final aes = enc.Encrypter(enc.AES(enc.Key(key), mode: enc.AESMode.gcm));
    return Uint8List.fromList(
      aes.decryptBytes(enc.Encrypted(Uint8List.sublistView(blob, 12)), iv: iv),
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
          _open(check, k);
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
          _seal(Uint8List.fromList(utf8.encode('token_taker_ok')), k),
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
      final meta = utf8.encode(
        jsonEncode({
          'ms': f.lastModifiedSync().millisecondsSinceEpoch,
          'dev': DeviceImages.isDevice(f),
          'total': total,
          'no': number?.no,
          'tr': number?.tr,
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
      final sealed = await Isolate.run(() => _seal(plain, key));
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
    try {
      final f = File('${dir.path}/$name.enc');
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  // ---------- restore everything after reinstall ----------

  static const _doneKey = 'vault_restore_done';
  static Future<int>? _restoring;

  /// Only one restore runs at a time.
  static Future<int> restoreAll(Uint8List key, {VoidCallback? onProgress}) =>
      _restoring ??= _restoreAll(
        key,
        onProgress,
      ).whenComplete(() => _restoring = null);

  // Separate method, so the isolate receives only these two values.
  static Future<Uint8List> _openInBackground(Uint8List blob, Uint8List key) =>
      Isolate.run(() => _open(blob, key));

  static Future<int> _restoreAll(
    Uint8List key,
    VoidCallback? onProgress,
  ) async {
    if (!dir.existsSync()) return 0;
    final receipts = await ReceiptStorage.receiptsDir();
    final trash = await ReceiptStorage.trashDir();
    final devDir = await DeviceImages.folder();

    // Find only the images that are missing.
    final pending = <String, File>{};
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
    if (pending.isEmpty) {
      _failed = 0;
      return 0;
    }

    // Mark first, so sync does not delete them while restoring.
    await Vault.markAll(pending.keys);

    var count = 0;

    Future<void> restoreOne(String name, File source) async {
      try {
        final isDev = name.startsWith(DeviceImages.prefix);
        final path = '${(isDev ? devDir : receipts).path}/$name';

        final plain = await _openInBackground(await source.readAsBytes(), key);
        final len = ByteData.sublistView(plain, 0, 4).getUint32(0);
        final meta =
            jsonDecode(utf8.decode(plain.sublist(4, 4 + len)))
                as Map<String, dynamic>;
        final when = DateTime.fromMillisecondsSinceEpoch(meta['ms'] as int);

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
          if (when.isBefore(DateTime(n.year, n.month, n.day))) {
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

  /// Runs after a fresh install until the restore has finished once.

  static Future<int> startupRestore(
    BuildContext context, {
    VoidCallback? onProgress,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    var key = await _cached();
    if (prefs.getBool(_doneKey) == true && key != null) return 0;
    if (!await _access() || !context.mounted) return 0;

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
