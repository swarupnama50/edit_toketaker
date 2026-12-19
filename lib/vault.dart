import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:token_taker/device_images.dart';
import 'package:token_taker/top_snack.dart';

/// Encrypted storage for receipts and device photos, opened with a pattern.
class Vault {
  Vault._();

  static const _store = FlutterSecureStorage();
  static const _keyName = 'vault_key';
  static const _patKey = 'vault_pattern';
  static const _saltKey = 'vault_salt';
  static const _indexKey = 'vault_index';

  // ---------- key + pattern ----------

  static Future<Uint8List> _key() async {
    var k = await _store.read(key: _keyName);
    if (k == null) {
      k = base64Encode(enc.Key.fromSecureRandom(32).bytes);
      await _store.write(key: _keyName, value: k);
    }
    return base64Decode(k);
  }

  static String _hash(List<int> p, String salt) =>
      sha256.convert(utf8.encode('$salt:${p.join('-')}')).toString();

  static Future<bool> hasPattern() async =>
      (await _store.read(key: _patKey)) != null;

  static Future<List<int>?> _ask(BuildContext context, String title) {
    var msg = 'Connect at least 4 dots';
    return showDialog<List<int>>(
      context: context,
      barrierDismissible: false,
      builder:
          (dialogContext) => StatefulBuilder(
            builder:
                (_, setInner) => AlertDialog(
                  title: Text(title),
                  content: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(msg),
                      const SizedBox(height: 12),
                      PatternPad(
                        onDone: (p) {
                          if (p.length < 4) {
                            setInner(
                              () => msg = 'Too short. Use at least 4 dots',
                            );
                          } else {
                            Navigator.pop(dialogContext, p);
                          }
                        },
                      ),
                    ],
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(dialogContext),
                      child: const Text('Cancel'),
                    ),
                  ],
                ),
          ),
    );
  }

  /// Creates the pattern (asks twice). False if cancelled.
  static Future<bool> setup(BuildContext context) async {
    var title = 'Create a pattern';
    while (true) {
      if (!context.mounted) return false;
      final a = await _ask(context, title);
      if (a == null || !context.mounted) return false;
      final b = await _ask(context, 'Draw it again to confirm');
      if (b == null || !context.mounted) return false;

      if (a.join('-') == b.join('-')) {
        final salt = enc.Key.fromSecureRandom(16).base64;
        await _store.write(key: _saltKey, value: salt);
        await _store.write(key: _patKey, value: _hash(a, salt));
        return true;
      }
      title = 'Did not match. Create a pattern again';
    }
  }

  /// Asks for the pattern. True when correct. False if cancelled.
  static Future<bool> unlock(BuildContext context) async {
    final has = await hasPattern();
    if (!context.mounted) return false;
    if (!has) return setup(context);

    final salt = await _store.read(key: _saltKey) ?? '';
    final saved = await _store.read(key: _patKey);
    if (!context.mounted) return false;
    var title = 'Draw your pattern';

    while (true) {
      if (!context.mounted) return false;
      final p = await _ask(context, title);
      if (p == null) return false;
      if (_hash(p, salt) == saved) return true;
      title = 'Wrong pattern. Try again';
    }
  }

  // ---------- index (what is in the vault) ----------

  static Future<Directory> _dir() async {
    final app = await getApplicationDocumentsDirectory();
    final d = Directory('${app.path}/vault');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  static Future<Directory> _receiptsDir() async {
    final app = await getApplicationDocumentsDirectory();
    final d = Directory('${app.path}/saved_receipts');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  static Future<Map<String, Map<String, dynamic>>> index() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_indexKey);
    if (raw == null) return {};
    try {
      final m = jsonDecode(raw) as Map<String, dynamic>;
      return m.map((k, v) => MapEntry(k, Map<String, dynamic>.from(v as Map)));
    } catch (_) {
      return {};
    }
  }

  static Future<void> _writeIndex(Map<String, Map<String, dynamic>> idx) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_indexKey, jsonEncode(idx));
  }

  /// True if a phone-gallery photo is the copy of something in the vault,
  /// so the app Gallery must not show it.
  static bool matches(AssetEntity a, Map<String, Map<String, dynamic>> idx) {
    final title = (a.title ?? '').toLowerCase();
    final created = a.createDateTime.millisecondsSinceEpoch;

    for (final e in idx.entries) {
      final v = e.value;
      final isDev = v['dev'] == true;

      if (!isDev && title.isNotEmpty && e.key.toLowerCase() == title) {
        return true;
      }

      final tol = (isDev ? 2 : 90) * 1000;
      if ((created - (v['ms'] as int)).abs() > tol) continue;

      final w = v['w'] as int;
      final h = v['h'] as int;
      if (w <= 0 || h <= 0) continue;
      if ((w == a.width && h == a.height) || (w == a.height && h == a.width)) {
        return true;
      }
    }
    return false;
  }

  // ---------- crypto (AES-256-GCM, runs off the main thread) ----------

  static Uint8List _sealChecked(Uint8List data, Uint8List key) {
    final iv = enc.IV.fromSecureRandom(12);
    final aes = enc.Encrypter(enc.AES(enc.Key(key), mode: enc.AESMode.gcm));
    final out = aes.encryptBytes(data, iv: iv).bytes;

    // Make sure it can be opened again before the original is removed.
    final back = aes.decryptBytes(enc.Encrypted(out), iv: iv);
    if (back.length != data.length) throw Exception('Encryption check failed');

    return (BytesBuilder()
          ..add(iv.bytes)
          ..add(out))
        .toBytes();
  }

  static Uint8List _open(Uint8List blob, Uint8List key) {
    final iv = enc.IV(Uint8List.sublistView(blob, 0, 12));
    final aes = enc.Encrypter(enc.AES(enc.Key(key), mode: enc.AESMode.gcm));
    final out = aes.decryptBytes(
      enc.Encrypted(Uint8List.sublistView(blob, 12)),
      iv: iv,
    );
    return Uint8List.fromList(out);
  }

  static Future<(int, int)?> _dims(Uint8List bytes) async {
    try {
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      final d = await ui.ImageDescriptor.encoded(buffer);
      final r = (d.width, d.height);
      d.dispose();
      buffer.dispose();
      return r;
    } catch (_) {
      return null;
    }
  }

  // ---------- phone-gallery copies of app images ----------

  static Future<Map<String, AssetEntity>> _galleryTwins(
    List<File> files,
  ) async {
    final out = <String, AssetEntity>{};
    try {
      final ps = await PhotoManager.requestPermissionExtend();
      if (!ps.hasAccess) return out;

      final now = DateTime.now();
      final start = DateTime(now.year, now.month, now.day);
      final option = FilterOptionGroup(
        imageOption: const FilterOption(needTitle: true),
        createTimeCond: DateTimeCond(
          min: start,
          max: start.add(const Duration(days: 1)),
        ),
      );
      final paths = await PhotoManager.getAssetPathList(
        onlyAll: true,
        type: RequestType.image,
        filterOption: option,
      );
      if (paths.isEmpty) return out;
      final assets = await paths.first.getAssetListRange(start: 0, end: 300);

      for (final f in files) {
        if (DeviceImages.isDevice(f)) continue;
        final name = f.path.split(Platform.pathSeparator).last.toLowerCase();
        for (final a in assets) {
          if ((a.title ?? '').toLowerCase() == name) {
            out[f.path] = a;
            break;
          }
        }
      }
    } catch (e) {
      debugPrint('Could not look for gallery copies: $e');
    }
    return out;
  }

  // ---------- encrypt ----------

  static Future<({int done, int failed})> encryptFiles(List<File> files) async {
    final key = await _key();
    final dir = await _dir();
    final idx = await index();
    final twins = await _galleryTwins(files);
    final galleryIds = <String>{};
    var done = 0;
    var failed = 0;

    for (final f in files) {
      try {
        final name = f.path.split(Platform.pathSeparator).last;
        final modified = f.lastModifiedSync();
        final bytes = await f.readAsBytes();
        final d = await _dims(bytes);
        final sealed = await Isolate.run(() => _sealChecked(bytes, key));

        final out = File('${dir.path}/$name.enc');
        await out.writeAsBytes(sealed, flush: true);
        await out.setLastModified(modified);

        final isDev = DeviceImages.isDevice(f);
        final twin = twins[f.path];

        idx[name] = {
          'ms': modified.millisecondsSinceEpoch,
          'w': d?.$1 ?? 0,
          'h': d?.$2 ?? 0,
          'dev': isDev,
          'twin': twin != null,
        };
        await _writeIndex(idx); // saved before anything is deleted

        if (twin != null) galleryIds.add(twin.id);
        if (isDev) {
          galleryIds.add(
            name.substring(DeviceImages.prefix.length, name.length - 4),
          );
        }

        await f.delete();
        final marker = File('${f.parent.path}/$name.restored');
        if (await marker.exists()) await marker.delete();
        done++;
      } catch (e) {
        debugPrint('Encrypt failed: $e');
        failed++;
      }
    }

    // Remove the phone-gallery copies (Android asks the user to confirm).
    if (galleryIds.isNotEmpty) {
      try {
        await PhotoManager.editor.deleteWithIds(galleryIds.toList());
      } catch (e) {
        debugPrint('Could not delete gallery copies: $e');
      }
    }

    return (done: done, failed: failed);
  }

  // ---------- read / decrypt ----------

  static Future<Uint8List?> read(String name) async {
    try {
      final key = await _key();
      final dir = await _dir();
      final blob = await File('${dir.path}/$name.enc').readAsBytes();
      return await Isolate.run(() => _open(blob, key));
    } catch (e) {
      debugPrint('Could not open $name: $e');
      return null;
    }
  }

  static Future<({int done, int failed})> decryptNames(
    List<String> names,
  ) async {
    final key = await _key();
    final dir = await _dir();
    final receipts = await _receiptsDir();
    final idx = await index();
    var done = 0;
    var failed = 0;

    for (final name in names) {
      final v = idx[name];
      if (v == null) {
        failed++;
        continue;
      }

      try {
        final blob = await File('${dir.path}/$name.enc').readAsBytes();
        final bytes = await Isolate.run(() => _open(blob, key));
        final when = DateTime.fromMillisecondsSinceEpoch(v['ms'] as int);

        if (v['dev'] == true) {
          // Device photo: back to the phone gallery.
          final restored = name.replaceFirst(DeviceImages.prefix, 'restored_');
          await PhotoManager.editor.saveImage(
            bytes,
            filename: restored,
            title: restored,
          );
        } else {
          final out = File('${receipts.path}/$name');
          await out.writeAsBytes(bytes, flush: true);
          await out.setLastModified(when);

          // An older receipt would go straight to Trash, so mark it restored.
          final n = DateTime.now();
          if (DateTime(
            when.year,
            when.month,
            when.day,
          ).isBefore(DateTime(n.year, n.month, n.day))) {
            await File(
              '${receipts.path}/$name.restored',
            ).writeAsString('restored', flush: true);
          }

          // Put back the phone-gallery copy that was removed.
          if (v['twin'] == true) {
            await PhotoManager.editor.saveImage(
              bytes,
              filename: name,
              title: name,
            );
          }
        }

        await File('${dir.path}/$name.enc').delete();
        idx.remove(name);
        await _writeIndex(idx);
        done++;
      } catch (e) {
        debugPrint('Decrypt failed: $e');
        failed++;
      }
    }

    return (done: done, failed: failed);
  }
}

// ================= PATTERN PAD =================

class PatternPad extends StatefulWidget {
  const PatternPad({super.key, required this.onDone});

  final ValueChanged<List<int>> onDone;

  @override
  State<PatternPad> createState() => _PatternPadState();
}

class _PatternPadState extends State<PatternPad> {
  static const double _size = 240;
  final List<int> _sel = [];
  Offset? _cur;

  void _hit(Offset p) {
    const cell = _size / 3;
    for (var i = 0; i < 9; i++) {
      final c = Offset((i % 3 + 0.5) * cell, (i ~/ 3 + 0.5) * cell);
      if (!_sel.contains(i) && (p - c).distance < 30) {
        _sel.add(i);
        HapticFeedback.selectionClick();
        break;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onPanStart: (d) {
        setState(() {
          _sel.clear();
          _cur = d.localPosition;
          _hit(d.localPosition);
        });
      },
      onPanUpdate: (d) {
        setState(() {
          _cur = d.localPosition;
          _hit(d.localPosition);
        });
      },
      onPanEnd: (_) {
        final p = List<int>.from(_sel);
        setState(() => _cur = null);
        widget.onDone(p);
        Future.delayed(const Duration(milliseconds: 400), () {
          if (mounted) setState(_sel.clear);
        });
      },
      child: SizedBox(
        width: _size,
        height: _size,
        child: CustomPaint(
          painter: _PatternPainter(
            _sel,
            _cur,
            Theme.of(context).colorScheme.primary,
          ),
        ),
      ),
    );
  }
}

class _PatternPainter extends CustomPainter {
  _PatternPainter(this.sel, this.cur, this.color);

  final List<int> sel;
  final Offset? cur;
  final Color color;

  Offset _c(int i, Size s) =>
      Offset((i % 3 + 0.5) * s.width / 3, (i ~/ 3 + 0.5) * s.height / 3);

  @override
  void paint(Canvas canvas, Size size) {
    final line =
        Paint()
          ..color = color
          ..strokeWidth = 5
          ..strokeCap = StrokeCap.round;

    for (var i = 0; i < sel.length - 1; i++) {
      canvas.drawLine(_c(sel[i], size), _c(sel[i + 1], size), line);
    }
    if (sel.isNotEmpty && cur != null) {
      canvas.drawLine(_c(sel.last, size), cur!, line);
    }
    for (var i = 0; i < 9; i++) {
      final on = sel.contains(i);
      canvas.drawCircle(
        _c(i, size),
        on ? 12 : 8,
        Paint()..color = on ? color : Colors.grey,
      );
    }
  }

  @override
  bool shouldRepaint(_PatternPainter old) => true;
}

// ================= VAULT SCREEN =================

class VaultScreen extends StatefulWidget {
  const VaultScreen({super.key});

  @override
  State<VaultScreen> createState() => _VaultScreenState();
}

class _VaultScreenState extends State<VaultScreen> with WidgetsBindingObserver {
  List<MapEntry<String, Map<String, dynamic>>> _items = [];
  final Set<String> _sel = {};
  final Map<String, Future<Uint8List?>> _bytes = {};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Lock again when the app goes to the background.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && mounted) {
      Navigator.of(context).popUntil((r) {
        final n = r.settings.name;
        return n != 'vault' && n != 'vault_dialog';
      });
    }
  }

  Future<void> _load() async {
    final idx = await Vault.index();
    final items =
        idx.entries.toList()..sort(
          (a, b) => (b.value['ms'] as int).compareTo(a.value['ms'] as int),
        );
    if (mounted) setState(() => _items = items);
  }

  Future<Uint8List?> _bytesFor(String name) =>
      _bytes.putIfAbsent(name, () => Vault.read(name));

  String _time(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(d.day)}/${two(d.month)}  ${two(h)}:${two(d.minute)} '
        '${d.hour >= 12 ? 'PM' : 'AM'}';
  }

  Future<void> _view(String name) async {
    final b = await _bytesFor(name);
    if (b == null || !mounted) return;

    await showDialog<void>(
      context: context,
      routeSettings: const RouteSettings(name: 'vault_dialog'),
      builder:
          (dialogContext) => Dialog.fullscreen(
            child: Stack(
              children: [
                InteractiveViewer(child: Center(child: Image.memory(b))),
                Positioned(
                  top: 8,
                  right: 8,
                  child: SafeArea(
                    child: IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(dialogContext),
                    ),
                  ),
                ),
              ],
            ),
          ),
    );
  }

  Future<void> _decrypt() async {
    if (_sel.isEmpty || _busy) return;
    setState(() => _busy = true);

    final r = await Vault.decryptNames(_sel.toList());
    if (!mounted) return;

    for (final n in _sel) {
      _bytes.remove(n);
    }
    _sel.clear();
    await _load();
    if (!mounted) return;

    setState(() => _busy = false);
    TopSnack.show(
      context,
      r.failed == 0
          ? 'Decrypted ${r.done}.'
          : '${r.done} decrypted. ${r.failed} failed.',
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _sel.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(_sel.clear);
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            _sel.isEmpty
                ? 'Encrypted (${_items.length})'
                : '${_sel.length} selected',
          ),
          leading:
              _sel.isEmpty
                  ? null
                  : IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => setState(_sel.clear),
                  ),
        ),
        body:
            _items.isEmpty
                ? const Center(
                  child: Text(
                    'No encrypted images',
                    style: TextStyle(fontSize: 16, color: Colors.grey),
                  ),
                )
                : GridView.builder(
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                  ),
                  itemCount: _items.length,
                  itemBuilder: (context, i) {
                    final name = _items[i].key;
                    final selected = _sel.contains(name);

                    return GestureDetector(
                      onTap: () {
                        if (_sel.isNotEmpty) {
                          setState(() {
                            if (!_sel.remove(name)) _sel.add(name);
                          });
                        } else {
                          _view(name);
                        }
                      },
                      onLongPress: () => setState(() => _sel.add(name)),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          FutureBuilder<Uint8List?>(
                            future: _bytesFor(name),
                            builder: (_, snap) {
                              final b = snap.data;
                              if (b == null) {
                                return Container(
                                  color: Colors.black12,
                                  child: Center(
                                    child:
                                        snap.connectionState ==
                                                ConnectionState.done
                                            ? const Icon(Icons.broken_image)
                                            : const SizedBox(
                                              width: 20,
                                              height: 20,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                              ),
                                            ),
                                  ),
                                );
                              }
                              return Image.memory(
                                b,
                                fit: BoxFit.cover,
                                alignment: Alignment.topCenter,
                                cacheWidth: 400,
                                gaplessPlayback: true,
                              );
                            },
                          ),
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: Container(
                              color: const Color(0x80000000),
                              padding: const EdgeInsets.symmetric(vertical: 2),
                              child: Text(
                                _time(_items[i].value['ms'] as int),
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                          if (selected)
                            const Positioned.fill(
                              child: ColoredBox(color: Color(0x4D2196F3)),
                            ),
                          if (_sel.isNotEmpty)
                            Positioned(
                              top: 4,
                              right: 4,
                              child: Icon(
                                selected
                                    ? Icons.check_circle
                                    : Icons.radio_button_unchecked,
                                color: selected ? Colors.blue : Colors.white,
                                size: 22,
                              ),
                            ),
                        ],
                      ),
                    );
                  },
                ),
        bottomNavigationBar:
            _sel.isEmpty
                ? null
                : SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                    child: SizedBox(
                      height: 48,
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        onPressed: _busy ? null : _decrypt,
                        icon: const Icon(Icons.lock_open),
                        label: Text(
                          _busy ? 'Working...' : 'Decrypt (${_sel.length})',
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.blue,
                          foregroundColor: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
      ),
    );
  }
}
