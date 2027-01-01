import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:token_taker/top_snack.dart';
import 'package:flutter/services.dart';
import 'package:token_taker/receipt_viewer_screen.dart';
import 'package:token_taker/receipttotal_calculate_sharehelper.dart';
import 'package:token_taker/device_images.dart';
import 'package:token_taker/vault.dart';
import 'package:token_taker/vault_backup.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:token_taker/auto_encrypt.dart';
import 'package:token_taker/edge_swipe.dart';
import 'package:token_taker/settings_screen.dart';
import 'package:token_taker/app_permissions.dart';

/// Smooth fade when opening the viewer.
Route<T> _fadeRoute<T>(Widget page) {
  return PageRouteBuilder<T>(
    pageBuilder: (context, animation, secondary) => page,
    transitionDuration: const Duration(milliseconds: 220),
    reverseTransitionDuration: const Duration(milliseconds: 180),
    transitionsBuilder: (context, animation, secondary, child) {
      return FadeTransition(
        opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
        child: child,
      );
    },
  );
}

/// Tells whether TR mode was on at a given time.
class TrHistory {
  static const String _key = 'tr_mode_history';
  static const String _keptKey = 'tr_restored';
  static Map<int, bool> _kept = {};

  static int _sec(DateTime t) => t.millisecondsSinceEpoch ~/ 1000;

  static Future<void> keep(DateTime time, bool tr) async {
    final prefs = await SharedPreferences.getInstance();
    final list = prefs.getStringList(_keptKey) ?? <String>[];
    await prefs.setStringList(_keptKey, [
      ...list,
      '${_sec(time)}:${tr ? 1 : 0}',
    ]);
    _kept[_sec(time)] = tr;
  }

  static List<({DateTime at, bool on, bool ends})> _log = [];
  static bool _autoOn = SettingsKeys.autoTrDefaultEnabled;
  static int _startMinutes =
      SettingsKeys.autoTrDefaultHour * 60 + SettingsKeys.autoTrDefaultMinute;

  /// Call this every time TR mode is switched on or off.
  /// Saved as time:on:ends. "ends" means the app will switch it off at 7 PM.
  static Future<void> record(bool on, {bool onlyIfEmpty = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final list = prefs.getStringList(_key) ?? [];
    if (onlyIfEmpty && list.isNotEmpty) return;

    final ends = on && (prefs.getBool(SettingsKeys.autoTrPendingOff) ?? false);
    list.add(
      '${DateTime.now().millisecondsSinceEpoch}:${on ? 1 : 0}:${ends ? 1 : 0}',
    );
    if (list.length > 500) list.removeRange(0, list.length - 500);
    await prefs.setStringList(_key, list);
    await load();
  }

  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();

    _autoOn =
        prefs.getBool(SettingsKeys.autoTrEnabled) ??
        SettingsKeys.autoTrDefaultEnabled;
    _startMinutes =
        (prefs.getInt(SettingsKeys.autoTrHour) ??
                SettingsKeys.autoTrDefaultHour) *
            60 +
        (prefs.getInt(SettingsKeys.autoTrMinute) ??
            SettingsKeys.autoTrDefaultMinute);

    _log = [
      for (final entry in prefs.getStringList(_key) ?? <String>[])
        (
          at: DateTime.fromMillisecondsSinceEpoch(
            int.parse(entry.split(':').first),
          ),
          on: entry.split(':')[1] == '1',
          ends: entry.split(':').length > 2 && entry.split(':')[2] == '1',
        ),
    ];

    _kept = {
      for (final e in prefs.getStringList(_keptKey) ?? <String>[])
        int.parse(e.split(':')[0]): e.split(':')[1] == '1',
    };
  }

  static DateTime _at(DateTime day, int minutes) =>
      DateTime(day.year, day.month, day.day, minutes ~/ 60, minutes % 60);

  static bool wasOn(DateTime time) {
    final kept = _kept[_sec(time)];
    if (kept != null) return kept;
    // The last switch made at or before this time.
    ({DateTime at, bool on, bool ends})? last;
    for (final e in _log) {
      if (!e.at.isAfter(time)) last = e;
    }

    // Inside the auto window TR is on, even if the app was closed,
    // unless it was switched by hand after the start time.
    final start = _at(time, _startMinutes);
    final end = _at(time, SettingsKeys.autoTrEndMinutes);
    if (_autoOn && !time.isBefore(start) && time.isBefore(end)) {
      if (last == null || last.at.isBefore(start)) return true;
      return last.on;
    }

    if (last == null || !last.on) return false;

    // Switched on by hand: stays on until switched off.
    if (!last.ends) return true;

    // Auto TR session: ends at the next 7:00 PM, even if the app was closed.
    var off = _at(last.at, SettingsKeys.autoTrEndMinutes);
    if (!off.isAfter(last.at)) {
      off = DateTime(off.year, off.month, off.day + 1, off.hour, off.minute);
    }
    return time.isBefore(off);
  }
}

/// Folders for saved and trashed receipts.
class ReceiptStorage {
  static Future<Directory> _folder(String name) async {
    final appDir = await getApplicationDocumentsDirectory();
    final dir = Directory('${appDir.path}/$name');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  static Future<Directory> receiptsDir() => _folder('saved_receipts');
  static Future<Directory> trashDir() => _folder('trash_receipts');

  static Future<List<File>> listJpgs(Directory dir) async {
    if (!await dir.exists()) return [];
    return dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.toLowerCase().endsWith('.jpg'))
        .toList();
  }

  /// Moves a file and keeps its original date and time.
  static Future<void> move(File file, Directory target) async {
    final newPath = '${target.path}/${ReceiptTotals.nameOf(file)}';
    try {
      await file.rename(newPath);
    } on FileSystemException {
      final modified = await file.lastModified();
      final copy = await file.copy(newPath);
      await copy.setLastModified(modified);
      await file.delete();
    }
  }

  /// True if the user restored this receipt from Trash TODAY.
  /// After the day ends, it is treated as old again and goes back to Trash.
  static bool isRestored(File file) {
    final marker = File(
      '${file.parent.path}/${ReceiptTotals.nameOf(file)}.restored',
    );
    if (!marker.existsSync()) return false;

    final m = marker.lastModifiedSync();
    final now = DateTime.now();
    return m.year == now.year && m.month == now.month && m.day == now.day;
  }

  /// True if the receipt belongs to a date before today.
  static bool isOld(File file) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    final modified = file.lastModifiedSync();
    final fileDate = DateTime(modified.year, modified.month, modified.day);

    return fileDate.isBefore(today);
  }

  static Future<void> trashOld() async {
    final files = await listJpgs(await receiptsDir());

    for (final file in files) {
      try {
        if (isOld(file) && !isRestored(file)) {
          await moveToTrash(file);
        }
      } catch (e) {
        // Leave the file in place if moving fails.
      }
    }
  }

  static Future<void> moveToTrash(File file) async {
    final marker = File(
      '${file.parent.path}/${ReceiptTotals.nameOf(file)}.restored',
    );

    if (await marker.exists()) {
      await marker.delete();
    }

    await move(file, await trashDir());
    VaultBackup.setTrashed(ReceiptTotals.nameOf(file), true);
  }

  static Future<void> restore(File file) async {
    final target = await receiptsDir();
    await move(file, target);
    VaultBackup.setTrashed(ReceiptTotals.nameOf(file), false);

    // Mark this receipt as manually restored.
    final marker = File(
      '${target.path}/${ReceiptTotals.nameOf(file)}.restored',
    );
    await marker.writeAsString('restored', flush: true);
  }

  static Future<void> deleteForever(File file) async {
    // A device image deleted forever must not be imported again.
    if (DeviceImages.isDevice(file)) {
      await DeviceImages.hide(file);
    } else {
      await DeviceImages.ignoreName(ReceiptTotals.nameOf(file));
    }
    final marker = File(
      '${file.parent.path}/${ReceiptTotals.nameOf(file)}.restored',
    );

    if (await file.exists()) {
      await file.delete();
    }

    if (await marker.exists()) {
      await marker.delete();
    }

    await ReceiptTotals.removeAll([ReceiptTotals.nameOf(file)]);
    await ReceiptNumbers.removeAll([ReceiptTotals.nameOf(file)]);
    await Vault.forget([ReceiptTotals.nameOf(file)]);
    await VaultBackup.remove(ReceiptTotals.nameOf(file));
  }
}

class SavedReceiptsScreen extends StatefulWidget {
  final List<File> receipts;

  const SavedReceiptsScreen({super.key, required this.receipts});

  @override
  State<SavedReceiptsScreen> createState() => _SavedReceiptsScreenState();
}

class _SavedReceiptsScreenState extends State<SavedReceiptsScreen>
    with WidgetsBindingObserver {
  late List<File> _receipts;
  List<File> _trash = [];
  final Set<String> _selectedPaths = {};
  Map<String, int> _totals = {};
  Map<String, String> _downloads = {}; // copies in the phone gallery
  Set<String> _encrypted = {};
  Set<String> _edited = {};
  Map<String, ReceiptNumber> _numbers = {};
  bool _inTrash = false;
  bool _autoBusy = false;
  bool _keyHintShown = false;
  bool _swipeEnabled = false;

  final ScrollController _scroll = ScrollController();
  final GlobalKey _listKey = GlobalKey();
  final Map<String, GlobalKey> _cellKeys = {};

  // Hold-and-slide selection state.
  int? _anchorIndex;
  Set<String> _baseSelection = {};
  Offset? _dragPos;
  Timer? _autoScrollTimer;
  // Highlight flash for the image you just closed or restored.
  final Set<String> _flashPaths = {};
  Timer? _flashTimer;

  // Light sky blue flash, drawn under the number badges.
  static const Color _flashColor = Color(0x5981D4FA);
  // Background of the count, amount and time badges (a little dark).
  static const Color _badgeColor = Color(0x2E000000);
  // Count badge (top-left) is darker so the number is easy to read.
  static const Color _countBadgeColor = Color(0x80000000);
  // Background of the whole Trash screen.
  static const Color _trashColor = Color.fromARGB(255, 160, 167, 122);

  // ---------- EARLIER (yesterday and old images) ----------
  static const Duration _earlierTimeout = Duration(seconds: 30);
  bool _earlierOpen = false;
  Timer? _earlierTimer;
  int _touchCount = 0;
  bool _viewerOpen = false;
  DateTime? _leftAt; // when the user switched to another app

  bool _isToday(File f) =>
      _dateOnly(f.lastModifiedSync()) == _dateOnly(DateTime.now());

  /// The images on screen. Hidden earlier images are never selected.
  List<File> get _current {
    if (_inTrash) return _trash;
    return _earlierOpen ? _receipts : _receipts.where(_isToday).toList();
  }

  bool get _isSelecting => _selectedPaths.isNotEmpty;
  int get _todayCount {
    final today = _dateOnly(DateTime.now());
    return _receipts
        .where((f) => _dateOnly(f.lastModifiedSync()) == today)
        .length;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _receipts = List<File>.from(widget.receipts);

    _sort(_receipts);

    _loadTotals();

    SharedPreferences.getInstance().then((prefs) {
      if (!mounted) return;
      setState(() {
        _swipeEnabled = prefs.getBool(SettingsKeys.edgeSwipeGallery) ?? true;
      });
    });

    _reloadSaved().then((_) {
      if (mounted) _loadTrash();
    });

    // After a reinstall: ask the pattern once and bring the images back.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!await AppPermissions.ensure(context) || !mounted) return;
      await _refreshAll();
      if (!mounted) return;
      final n = await VaultBackup.startupRestore(
        context,
        onProgress: _showRestored,
      );
      if (n > 0 && mounted) {
        await _refreshAll();
        _showSnack('${_countText(n)} restored.');
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _autoScrollTimer?.cancel();
    _flashTimer?.cancel();
    _earlierTimer?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _leftAt ??= DateTime.now();
      _stopEarlierTimer();
    }
    if (state == AppLifecycleState.resumed) {
      final left = _leftAt;
      _leftAt = null;
      if (left != null &&
          DateTime.now().difference(left) >= _earlierTimeout &&
          !_isSelecting &&
          !_viewerOpen) {
        _closeEarlier();
      } else {
        _restartEarlierTimer();
      }
      _refreshAll();
    }
  }

  void _stopEarlierTimer() {
    _earlierTimer?.cancel();
    _earlierTimer = null;
  }

  /// Timer runs whenever Earlier is open.
  void _syncEarlierTimer() {
    if (!_earlierOpen) {
      _stopEarlierTimer();
      return;
    }
    _earlierTimer ??= Timer(_earlierTimeout, _autoCloseEarlier);
  }

  void _restartEarlierTimer() {
    _stopEarlierTimer();
    _syncEarlierTimer();
  }

  /// Glides back to the top first, so the list does not jump.
  Future<void> _autoCloseEarlier() async {
    _earlierTimer = null;
    if (!mounted) return;

    // Busy: wait another 30 seconds.
    if (_inTrash || _isSelecting || _viewerOpen || _leftAt != null) {
      _syncEarlierTimer();
      return;
    }

    final touches = _touchCount;
    if (_scroll.hasClients && _scroll.offset > 0) {
      await _scroll.animateTo(
        0,
        duration: const Duration(milliseconds: 450),
        curve: Curves.easeInOut,
      );
    }
    // Stay open if the user touched during the glide.
    if (!mounted || touches != _touchCount) return;
    _closeEarlier();
  }

  void _closeEarlier() {
    _stopEarlierTimer();
    if (!mounted || !_earlierOpen) return;
    setState(() {
      _earlierOpen = false;
      if (!_inTrash) {
        final visible = _current.map((f) => f.path).toSet();
        _selectedPaths.removeWhere((p) => !visible.contains(p));
      }
    });
  }

  void _toggleEarlier() {
    if (_earlierOpen) {
      _closeEarlier();
    } else {
      final oldEnd =
          _scroll.hasClients ? _scroll.position.maxScrollExtent : 0.0;
      setState(() => _earlierOpen = true);

      // If today's images fill the screen, scroll down to the earlier ones.
      if (oldEnd > 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scroll.hasClients) return;
          final position = _scroll.position;
          _scroll.animateTo(
            math.min(
              oldEnd + position.viewportDimension * 0.6,
              position.maxScrollExtent,
            ),
            duration: const Duration(milliseconds: 350),
            curve: Curves.easeOut,
          );
        });
      }
    }
  }

  Future<void> _refreshAll() async {
    if (!mounted) return;
    await _reloadSaved();
    if (!mounted) return;
    await _loadTrash();
  }

  /// App images keep their own TR mark. Screenshots and downloads have none,
  /// so they are TR if TR mode was on when they were saved.
  bool _isTR(File f) =>
      DeviceImages.isDevice(f)
          ? TrHistory.wasOn(f.lastModifiedSync())
          : _numbers[ReceiptTotals.nameOf(f)]?.tr ?? false;

  void _sort(List<File> files) {
    files.sort((a, b) {
      final ma = a.lastModifiedSync();
      final mb = b.lastModifiedSync();

      // Newest day first.
      final da = _dateOnly(ma);
      final db = _dateOnly(mb);
      if (da != db) return db.compareTo(da);

      // Inside a day: TR first, then FR/SR.
      final ta = _isTR(a);
      final tb = _isTR(b);
      if (ta != tb) return ta ? -1 : 1;

      // Same type: newest first (3, 2, 1).
      return mb.compareTo(ma);
    });
  }

  Future<void> _loadTotals() async {
    final totals = await ReceiptTotals.loadAll();
    final numbers = await ReceiptNumbers.loadAll();
    final downloads = await Vault.exports();
    final encrypted = await Vault.names();
    final edited =
        (await Vault.editedIds()).map(DeviceImages.nameForId).toSet();
    await TrHistory.load();
    if (mounted) {
      setState(() {
        _encrypted = encrypted;
        _edited = edited;
        _downloads = downloads;
        _totals = totals;
        _numbers = numbers;
        _sort(_receipts);
        _sort(_trash);
      });
    }
  }

  Future<void> _deleteSelectedForever() async {
    final files = _selectedFiles;
    if (files.isEmpty) return;

    final ok = await _confirm(
      title: 'Delete permanently?',
      message:
          'Delete ${_countText(files.length)} forever? '
          'This action cannot be undone.',
      action: 'Delete forever',
    );

    if (!ok || !mounted) return;

    var deleted = 0;
    var failed = 0;

    for (final file in files) {
      try {
        await ReceiptStorage.deleteForever(file);

        deleted++;
      } catch (_) {
        failed++;
      }
    }

    if (!mounted) return;

    await _loadTrash();

    if (!mounted) return;

    setState(() {
      _selectedPaths.clear();
    });

    _showSnack(
      failed == 0
          ? '${_countText(deleted)} deleted permanently.'
          : '$deleted deleted permanently. $failed could not be deleted.',
    );
  }

  Future<void> _deleteAllForever() async {
    final files = List<File>.from(_trash);
    if (files.isEmpty) return;

    final ok = await _confirm(
      title: 'Delete all permanently?',
      message:
          'Delete all ${_countText(files.length)} in Trash forever? '
          'This action cannot be undone.',
      action: 'Delete all',
    );

    if (!ok || !mounted) return;

    var deleted = 0;
    var failed = 0;

    for (final file in files) {
      try {
        await ReceiptStorage.deleteForever(file);
        deleted++;
      } catch (_) {
        failed++;
      }
    }

    if (!mounted) return;

    setState(() => _selectedPaths.clear());
    await _loadTrash(); // also leaves Trash automatically when it becomes empty

    _showSnack(
      failed == 0
          ? '${_countText(deleted)} deleted permanently.'
          : '$deleted deleted permanently. $failed could not be deleted.',
    );
  }

  Future<void> _loadTrash() async {
    final files = await ReceiptStorage.listJpgs(
      await ReceiptStorage.trashDir(),
    );
    await TrHistory.load();
    _sort(files);
    if (!mounted) return;
    setState(() {
      _trash = files;
      if (_trash.isEmpty) _inTrash = false;
      _selectedPaths.removeWhere((p) => !_current.any((f) => f.path == p));
    });
  }

  Future<void> _showRestored() async {
    final files = await ReceiptStorage.listJpgs(
      await ReceiptStorage.receiptsDir(),
    );
    final all = [...files, ...await DeviceImages.cached()];
    final numbers = await ReceiptNumbers.loadAll();
    final totals = await ReceiptTotals.loadAll();
    await TrHistory.load();
    if (!mounted) return;
    setState(() {
      _numbers = numbers;
      _totals = totals;
      _sort(all);
      _receipts = all;
    });
  }

  Future<void> _reloadSaved() async {
    final files = await ReceiptStorage.listJpgs(
      await ReceiptStorage.receiptsDir(),
    );
    final trash = await ReceiptStorage.listJpgs(
      await ReceiptStorage.trashDir(),
    );
    final shown = _receipts.map((f) => f.path).toSet();
    final ready =
        (await DeviceImages.cached())
            .where((f) => _isToday(f) || shown.contains(f.path))
            .toList();
    _numbers = await ReceiptNumbers.loadAll();
    _encrypted = await Vault.names();
    _edited = (await Vault.editedIds()).map(DeviceImages.nameForId).toSet();
    _downloads = await Vault.exports();
    await TrHistory.load();
    if (mounted) {
      setState(() {
        _receipts = [...files, ...ready.where((f) => f.existsSync())];
        _sort(_receipts);
      });
    }
    final device = await DeviceImages.sync(appFiles: [...files, ...trash]);
    final appImages = [...files, ...trash];
    final plain = await Vault.plainNames();
    await Vault.markAll(
      appImages
          .where((f) => !DeviceImages.isDevice(f))
          .map(ReceiptTotals.nameOf)
          .where((n) => !plain.contains(n)),
    );
    unawaited(VaultBackup.secureAppImages(appImages));
    final numbers = await ReceiptNumbers.loadAll();
    final totals = await ReceiptTotals.loadAll();
    final downloads = await Vault.exports();
    final encrypted = await Vault.names();
    final edited =
        (await Vault.editedIds()).map(DeviceImages.nameForId).toSet();
    await TrHistory.load();
    if (mounted) {
      setState(() {
        _encrypted = encrypted;
        _edited = edited;
        _downloads = downloads;
        _numbers = numbers;
        _totals = totals;
        final all = [...files, ...device];
        _sort(all);
        _receipts = all;
        _selectedPaths.removeWhere((p) => !_current.any((f) => f.path == p));
      });
      unawaited(_autoEncryptNew());
    }
  }

  String _formatReceiptTime(File file) {
    final date = file.lastModifiedSync();
    final hour12 = date.hour % 12 == 0 ? 12 : date.hour % 12;
    final period = date.hour >= 12 ? 'PM' : 'AM';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(hour12)}:${two(date.minute)} $period';
  }

  /// Per day: one count for TR and one for FR/SR, each shared by app images
  /// and device images.
  Map<String, int> _positions = {};

  Map<String, int> _mergedPositions() {
    final counters = <(DateTime, bool), int>{};
    final result = <String, int>{};

    // _receipts is newest first, so reversed gives oldest = 1.
    for (final f in _receipts.reversed) {
      final key = (_dateOnly(f.lastModifiedSync()), _isTR(f));
      final next = (counters[key] ?? 0) + 1;
      counters[key] = next;
      result[f.path] = next;
    }
    return result;
  }

  /// Device images show a single "D" in front of the number.
  String _countLabel(File file) {
    final String raw;
    if (_inTrash) {
      raw = _numbers[ReceiptTotals.nameOf(file)]?.label ?? '';
    } else {
      raw = '${_positions[file.path] ?? ''}';
    }

    final number = raw
        .replaceFirst(RegExp(r'^\s*TR\s*[-:.#]?\s*', caseSensitive: false), '')
        // Removes any "D" already there, so it never becomes "DD".
        .replaceFirst(
          RegExp(r'^\s*(D\s*[-:.#]?\s*)+', caseSensitive: false),
          '',
        );

    if (DeviceImages.isDevice(file)) return '${number}D';
    return number.isEmpty ? '–' : number;
  }

  DateTime _dateOnly(DateTime date) =>
      DateTime(date.year, date.month, date.day);

  String _sectionTitle(File file) {
    final today = _dateOnly(DateTime.now());
    final fileDate = _dateOnly(file.lastModifiedSync());
    final difference = today.difference(fileDate).inDays;

    if (difference == 0) return 'Today';
    if (difference == 1) return 'Yesterday';

    return '${fileDate.day.toString().padLeft(2, '0')}/'
        '${fileDate.month.toString().padLeft(2, '0')}/'
        '${fileDate.year}';
  }

  Map<String, List<File>> _groupReceipts() {
    final groups = <String, List<File>>{};
    for (final file in _current) {
      groups.putIfAbsent(_sectionTitle(file), () => []).add(file);
    }
    return groups;
  }

  void _showSnack(String message) {
    if (!mounted) return;
    TopSnack.show(context, message);
  }

  // ---------- SELECTION ----------

  void _toggleSelection(File file) {
    setState(() {
      if (!_selectedPaths.remove(file.path)) {
        _selectedPaths.add(file.path);
      }
    });
  }

  bool _isSectionAllSelected(List<File> files) =>
      files.isNotEmpty && files.every((f) => _selectedPaths.contains(f.path));

  void _toggleSectionSelection(List<File> files) {
    setState(() {
      if (_isSectionAllSelected(files)) {
        _selectedPaths.removeAll(files.map((f) => f.path));
      } else {
        _selectedPaths.addAll(files.map((f) => f.path));
      }
    });
  }

  bool get _isEverythingSelected =>
      _current.isNotEmpty && _selectedPaths.length == _current.length;

  void _toggleSelectEverything() {
    setState(() {
      if (_isEverythingSelected) {
        _selectedPaths.clear();
      } else {
        _selectedPaths
          ..clear()
          ..addAll(_current.map((f) => f.path));
      }
    });
  }

  List<File> get _selectedFiles =>
      _current.where((f) => _selectedPaths.contains(f.path)).toList();

  // ---------- HOLD AND SLIDE TO SELECT ----------
  // Selects every image from where you held down to where your finger is now,
  // in reading order. Slide back up and the extra images are unselected.

  void _startDrag(File file, Offset global) {
    final i = _current.indexWhere((f) => f.path == file.path);
    if (i < 0) return;

    HapticFeedback.mediumImpact();

    _anchorIndex = i;
    _baseSelection = Set<String>.from(_selectedPaths);
    _dragPos = global;

    setState(() => _selectedPaths.add(file.path));
    _startAutoScroll();
  }

  void _dragMove(Offset global) {
    _dragPos = global;
    final index = _indexAt(global);
    if (index != null) _applyRange(index);
  }

  void _endDrag() {
    _autoScrollTimer?.cancel();
    _autoScrollTimer = null;
    _dragPos = null;
    _anchorIndex = null;
  }

  void _applyRange(int currentIndex) {
    final anchor = _anchorIndex;
    if (anchor == null) return;

    final lo = math.min(anchor, currentIndex);
    final hi = math.max(anchor, currentIndex);

    final list = _current;
    final next = Set<String>.from(_baseSelection);
    for (int i = lo; i <= hi && i < list.length; i++) {
      next.add(list[i].path);
    }

    if (next.length == _selectedPaths.length &&
        next.containsAll(_selectedPaths)) {
      return;
    }

    setState(() {
      _selectedPaths
        ..clear()
        ..addAll(next);
    });
  }

  int? _indexAt(Offset global) {
    final list = _current;
    for (int i = 0; i < list.length; i++) {
      final box = _cellKeys[list[i].path]?.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached) continue;

      final local = box.globalToLocal(global);
      if ((Offset.zero & box.size).inflate(3).contains(local)) return i;
    }
    return null;
  }

  void _startAutoScroll() {
    _autoScrollTimer?.cancel();
    _autoScrollTimer = Timer.periodic(const Duration(milliseconds: 16), (_) {
      final pos = _dragPos;
      if (pos == null || !_scroll.hasClients) return;

      final box = _listKey.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached) return;

      final top = box.localToGlobal(Offset.zero).dy;
      final bottom = top + box.size.height;
      const zone = 110.0;

      double delta = 0;
      if (pos.dy < top + zone) {
        delta = -((top + zone - pos.dy) / zone) * 18;
      } else if (pos.dy > bottom - zone) {
        delta = ((pos.dy - (bottom - zone)) / zone) * 18;
      }

      if (delta == 0) return;

      final target = (_scroll.offset + delta).clamp(
        0.0,
        _scroll.position.maxScrollExtent,
      );
      _scroll.jumpTo(target);

      final index = _indexAt(pos);
      if (index != null) _applyRange(index);
    });
  }

  // ---------- CALCULATE ----------

  void _showCalculationDialog() {
    final selected = _selectedFiles;

    int total = 0;
    int missing = 0;

    final rows = <Widget>[];

    for (final file in selected) {
      final amount = _totals[ReceiptTotals.nameOf(file)];
      if (amount == null) {
        missing++;
      } else {
        total += amount;
      }

      rows.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '${_sectionTitle(file)}, ${_formatReceiptTime(file)}',
                ),
              ),
              Text(
                amount == null ? 'N/A' : '₹ $amount',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ),
      );
    }

    showDialog<void>(
      context: context,
      builder:
          (dialogContext) => AlertDialog(
            title: Text(
              'Selected total (${selected.length} '
              '${selected.length == 1 ? 'receipt' : 'receipts'})',
            ),
            content: SizedBox(
              width: double.maxFinite,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Flexible(child: ListView(shrinkWrap: true, children: rows)),
                  const Divider(height: 20),
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Total',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      Text(
                        '₹ $total',
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                  if (missing > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        '$missing ${missing == 1 ? 'receipt has' : 'receipts have'} '
                        'no saved amount and ${missing == 1 ? 'was' : 'were'} not counted.',
                        style: const TextStyle(fontSize: 12, color: Colors.red),
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Close'),
              ),
            ],
          ),
    );
  }
  // ---------- FLASH ----------

  void _flash(Iterable<String> paths, {bool scroll = true}) {
    final list = paths.toList();
    if (list.isEmpty) return;

    _flashTimer?.cancel();
    setState(() {
      // Open Earlier if the image to flash is hidden inside it.
      if (!_inTrash &&
          _receipts.any((f) => list.contains(f.path) && !_isToday(f))) {
        _earlierOpen = true;
      }
      _flashPaths
        ..clear()
        ..addAll(list);
    });

    if (scroll) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final ctx = _cellKeys[list.first]?.currentContext;
        if (ctx == null) return;
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.3,
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOut,
        );
      });
    }

    _flashTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(_flashPaths.clear);
    });
  }
  // ---------- OPEN / SHARE ----------

  Future<void> _openReceipt(File file, List<File> dayFiles) async {
    final initialIndex = dayFiles.indexWhere((item) => item.path == file.path);
    final trashBefore = _trash.map((f) => ReceiptTotals.nameOf(f)).toSet();

    _viewerOpen = true;
    _stopEarlierTimer();

    final result = await Navigator.push<Object?>(
      context,
      _fadeRoute<Object?>(
        ReceiptViewerScreen(
          files: dayFiles,
          initialIndex: initialIndex < 0 ? 0 : initialIndex,
          isTrash: _inTrash,
          onShare: _inTrash ? null : (file) => _shareFiles([file]),
        ),
      ),
    );

    _viewerOpen = false;

    // The viewer may have deleted or restored images.
    if (!mounted) return;
    _restartEarlierTimer();
    await _reloadSaved();
    await _loadTrash();
    if (!mounted) return;

    // Restored inside the viewer: show them in the saved list.
    final restored =
        _receipts
            .where((f) => trashBefore.contains(ReceiptTotals.nameOf(f)))
            .map((f) => f.path)
            .toList();
    if (restored.isNotEmpty) {
      setState(() => _inTrash = false);
      _flash(restored);
      return;
    }

    // Flash the image you just closed. If the viewer returns the index it
    // was on, use that. Otherwise use the one you tapped.
    var lastPath = file.path;
    if (result is String) lastPath = result;
    if (_current.any((f) => f.path == lastPath)) {
      _flash([lastPath], scroll: lastPath != file.path);
    }
  }

  /// Downloaded copies, plus camera photos and screenshots not yet encrypted.
  Map<String, String> get _encryptTargets {
    final all = <String, String>{};
    for (final f in _receipts) {
      if (!DeviceImages.isDevice(f)) continue;
      final name = ReceiptTotals.nameOf(f);
      if (_encrypted.contains(name) || _edited.contains(name)) continue;
      // The file name holds the phone gallery id.
      all[name] = name.substring(DeviceImages.prefix.length, name.length - 4);
    }
    all.addAll(_downloads);

    if (!_isSelecting) return all;
    final selected = _selectedFiles.map(ReceiptTotals.nameOf).toSet();
    return {
      for (final e in all.entries)
        if (selected.contains(e.key)) e.key: e.value,
    };
  }

  /// Encrypts today's device images and removes today's app image copies.
  Future<void> _autoEncryptNew() async {
    if (_autoBusy || !mounted) return;
    _autoBusy = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!(prefs.getBool('auto_encrypt_enabled') ?? false)) return;

      if (await VaultBackup.cachedKey() == null) {
        if (!_keyHintShown) {
          _keyHintShown = true;
          _showSnack('Tap the lock icon once to create your pattern.');
        }
        return;
      }

      final done = await AutoEncrypt.run();
      if (!mounted) return;
      if (done > 0) {
        await _loadTotals();
        _showSnack('${_countText(done)} encrypted automatically.');
      }
    } catch (e) {
      debugPrint('Auto encrypt failed: $e');
    } finally {
      _autoBusy = false;
    }
  }

  Future<void> _encrypt() async {
    if (!await AppPermissions.ensure(context) || !mounted) return;
    final targets = Map<String, String>.from(_encryptTargets);
    if (targets.isEmpty) {
      final key = await VaultBackup.ensureKey(context);
      if (key == null || !mounted) return;
      await VaultBackup.restoreAll(key);
      await _reloadSaved();
      await _loadTrash();
      _showSnack('No images to remove from the gallery.');
      return;
    }
    final ok = await _confirm(
      title: 'Encrypt?',
      message:
          'Remove ${_countText(targets.length)} from your phone gallery? '
          'They stay inside this app. Android may ask you to confirm.',
      action: 'Encrypt',
      danger: false,
    );
    if (!ok || !mounted) return;

    // App images still saved or in Trash are backed up first. An image deleted
    // forever is only removed from the gallery, so it needs no pattern.
    final files = [
      for (final f in [..._receipts, ..._trash])
        if (targets.containsKey(ReceiptTotals.nameOf(f))) f,
    ];
    final key = files.isEmpty ? null : await VaultBackup.ensureKey(context);
    if (!mounted || (files.isNotEmpty && key == null)) {
      _showSnack('Storage permission and pattern are needed to encrypt.');
      return;
    }

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder:
          (_) => const PopScope(
            canPop: false,
            child: Center(child: CircularProgressIndicator()),
          ),
    );

    ({int done, int failed}) r;
    try {
      // An image whose backup fails stays in the gallery.
      final unsafe = <String>{};
      if (key != null) {
        await VaultBackup.restoreAll(key);
        for (final f in files) {
          final n = ReceiptTotals.nameOf(f);
          if (!await VaultBackup.backup(
            f,
            key,
            total: _totals[n],
            number: _numbers[n],
          )) {
            unsafe.add(n);
          }
        }
      }

      final res = await Vault.encryptDownloads({
        for (final t in targets.entries)
          if (!unsafe.contains(t.key)) t.key: t.value,
      });
      r = (done: res.done, failed: res.failed + unsafe.length);
    } catch (e) {
      _showSnack('Could not encrypt: $e');
      return;
    } finally {
      if (mounted) Navigator.pop(context);
    }
    if (!mounted) return;

    setState(() => _selectedPaths.clear());
    await _reloadSaved();
    await _loadTrash();

    _showSnack(
      r.failed == 0
          ? '${_countText(r.done)} encrypted.'
          : '${r.done} encrypted. ${r.failed} not encrypted.',
    );
  }

  Widget _encryptButton() {
    final n = _encryptTargets.length;
    return IconButton(
      tooltip: n == 0 ? 'All encrypted' : 'Encrypt $n',
      icon: Badge(
        isLabelVisible: n > 0,
        label: Text('$n'),
        child: Icon(n == 0 ? Icons.lock : Icons.lock_open),
      ),
      onPressed: _encrypt,
    );
  }

  Future<void> _shareFiles(List<File> files) async {
    final existingFiles = <File>[];

    for (final file in files) {
      if (await file.exists()) existingFiles.add(file);
    }

    if (!mounted) return;

    if (existingFiles.isEmpty) {
      _showSnack('No receipt images found.');
      return;
    }

    try {
      await ShareHelper.shareFiles(existingFiles, onNotice: _showSnack);

      if (mounted && _isSelecting) {
        setState(() => _selectedPaths.clear());
      }
    } catch (e) {
      _showSnack('Unable to share receipts: $e');
    }
  }

  // ---------- TRASH ACTIONS ----------

  Future<bool> _confirm({
    required String title,
    required String message,
    required String action,
    bool danger = true,
  }) async {
    final result = await showDialog<bool>(
      context: context,
      builder:
          (dialogContext) => AlertDialog(
            title: Text(title),
            content: Text(message),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                style: TextButton.styleFrom(
                  foregroundColor: danger ? Colors.red : null,
                ),
                child: Text(action),
              ),
            ],
          ),
    );
    return result == true;
  }

  String _countText(int n) => '$n ${n == 1 ? 'receipt' : 'receipts'}';

  Future<void> _moveSelectedToTrash() async {
    final files = _selectedFiles;
    if (files.isEmpty) return;

    final ok = await _confirm(
      title: 'Move to Trash?',
      message:
          'Move ${_countText(files.length)} to Trash? '
          'You can restore them from Trash.',
      action: 'Move',
    );
    if (!ok || !mounted) return;

    var failed = 0;
    for (final file in files) {
      try {
        await ReceiptStorage.moveToTrash(file);
      } catch (_) {
        failed++;
      }
    }

    _selectedPaths.clear();
    await _reloadSaved();
    await _loadTrash();

    _showSnack(
      failed == 0
          ? '${_countText(files.length)} moved to Trash.'
          : '${files.length - failed} moved. $failed could not be moved.',
    );
  }

  Future<void> _restoreSelected() async {
    final files = _selectedFiles;
    if (files.isEmpty) return;

    final names = files.map((f) => ReceiptTotals.nameOf(f)).toSet();

    var failed = 0;
    for (final file in files) {
      try {
        await ReceiptStorage.restore(file);
      } catch (_) {
        failed++;
      }
    }

    _selectedPaths.clear();
    await _reloadSaved();
    await _loadTrash();
    if (!mounted) return;

    // Go to the saved list and flash the restored images.
    final restored =
        _receipts
            .where((f) => names.contains(ReceiptTotals.nameOf(f)))
            .map((f) => f.path)
            .toList();
    if (restored.isNotEmpty) {
      setState(() => _inTrash = false);
      _flash(restored);
    }

    _showSnack(
      failed == 0
          ? '${_countText(files.length)} restored.'
          : '${files.length - failed} restored. $failed could not be restored.',
    );
  }

  // ---------- UI ----------

  Widget _buildReceiptGrid(List<File> files, {int crossAxisCount = 3}) {
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.only(bottom: 8),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: crossAxisCount,
        crossAxisSpacing: 1,
        mainAxisSpacing: 1,
        childAspectRatio: 1,
      ),
      itemCount: files.length,
      itemBuilder: (context, index) {
        final file = files[index];
        final selected = _selectedPaths.contains(file.path);
        final cellKey = _cellKeys.putIfAbsent(file.path, () => GlobalKey());
        // First TR image of the day (TR images are sorted first).
        final lastTrIndex = files.lastIndexWhere((f) => _isTR(f));
        final isFirstTr = !_inTrash && lastTrIndex >= 0 && index == lastTrIndex;

        return GestureDetector(
          onTap: () {
            if (_isSelecting) {
              _toggleSelection(file);
            } else {
              _openReceipt(file, files);
            }
          },
          // Hold to start selecting, then slide down or up.
          onLongPressStart: (d) => _startDrag(file, d.globalPosition),
          onLongPressMoveUpdate: (d) => _dragMove(d.globalPosition),
          onLongPressEnd: (_) => _endDrag(),
          onLongPressCancel: _endDrag,
          child: Container(
            key: cellKey,
            decoration: BoxDecoration(
              border:
                  isFirstTr ? Border.all(color: Colors.orange, width: 3) : null,
            ),
            child: AnimatedScale(
              scale: selected ? 0.92 : 1.0,
              duration: const Duration(milliseconds: 150),
              curve: Curves.easeOut,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: Container(
                  color: Colors.white,
                  foregroundDecoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: Colors.black26, width: 0.8),
                  ),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      // 1. Image (unchanged)
                      Image.file(
                        file,
                        fit: BoxFit.fitWidth,
                        alignment: Alignment.topCenter,
                        cacheWidth:
                            (MediaQuery.sizeOf(context).width /
                                    3 *
                                    MediaQuery.devicePixelRatioOf(context))
                                .round(),
                        errorBuilder:
                            (_, _, _) => const Icon(Icons.broken_image),
                      ),

                      // Flash for the image just closed or restored.
                      // It sits under the badges so the numbers stay clear.
                      Positioned.fill(
                        child: IgnorePointer(
                          child: AnimatedOpacity(
                            opacity: _flashPaths.contains(file.path) ? 1 : 0,
                            duration: const Duration(milliseconds: 500),
                            curve: Curves.easeOut,
                            child: const ColoredBox(color: _flashColor),
                          ),
                        ),
                      ),

                      // Count (top-left)
                      Positioned(
                        top: 2,
                        left: 2,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: _countBadgeColor,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            _countLabel(file),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),

                      // Time (bottom)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: Container(
                          color: _badgeColor,
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Text(
                            _formatReceiptTime(file),
                            textAlign: TextAlign.center,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),

                      // 3. Blue selection overlay (unchanged)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: AnimatedOpacity(
                            opacity: selected ? 1 : 0,
                            duration: const Duration(milliseconds: 150),
                            child: Container(
                              color: Colors.blue.withValues(alpha: 0.3),
                            ),
                          ),
                        ),
                      ),

                      // 4. Selection check circle (unchanged)
                      // 4. Selection check circle
                      Positioned(
                        bottom: 22,
                        right: 4,
                        child: AnimatedOpacity(
                          opacity: _isSelecting ? 1 : 0,
                          duration: const Duration(milliseconds: 150),
                          child: Icon(
                            selected
                                ? Icons.check_circle
                                : Icons.radio_button_unchecked,
                            color: selected ? Colors.blue : Colors.white,
                            size: 22,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildDateSection(String title, List<File> files) {
    final allSelected = _isSectionAllSelected(files);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: 48,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 4, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                if (_isSelecting)
                  TextButton.icon(
                    onPressed: () => _toggleSectionSelection(files),
                    icon: Icon(
                      allSelected
                          ? Icons.check_circle
                          : Icons.radio_button_unchecked,
                      size: 20,
                    ),
                    label: Text(allSelected ? 'Deselect all' : 'Select all'),
                  ),
              ],
            ),
          ),
        ),
        _buildReceiptGrid(files),
      ],
    );
  }

  Widget _actionButton({
    required VoidCallback onPressed,
    required IconData icon,
    required String label,
    required Color color,
  }) {
    return Expanded(
      child: ElevatedButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 18),
        label: Text(label),
        style: ElevatedButton.styleFrom(
          backgroundColor: color,
          foregroundColor: Colors.white,
          minimumSize: const Size(0, 48),
          padding: const EdgeInsets.symmetric(horizontal: 6),
        ),
      ),
    );
  }

  Widget _buildSelectionBar() {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children:
              _inTrash
                  ? [
                    _actionButton(
                      onPressed: _restoreSelected,
                      icon: Icons.restore,
                      label: 'Restore',
                      color: Colors.blue,
                    ),
                    const SizedBox(width: 8),
                    _actionButton(
                      onPressed: _deleteSelectedForever,
                      icon: Icons.delete_forever,
                      label: 'Delete forever',
                      color: Colors.red,
                    ),
                  ]
                  : [
                    _actionButton(
                      onPressed: _moveSelectedToTrash,
                      icon: Icons.delete,
                      label: 'Delete',
                      color: Colors.red,
                    ),
                    const SizedBox(width: 8),
                    _actionButton(
                      onPressed: _showCalculationDialog,
                      icon: Icons.calculate,
                      label: 'Calculate',
                      color: Colors.blue,
                    ),
                    const SizedBox(width: 8),
                    _actionButton(
                      onPressed: () => _shareFiles(_selectedFiles),
                      icon: Icons.share,
                      label: 'Share',
                      color: const Color(0xFF25D366),
                    ),
                  ],
        ),
      ),
    );
  }

  Widget _earlierButton(int count) {
    return InkWell(
      onTap: _toggleEarlier,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Earlier ($count)',
              style: TextStyle(
                color: Colors.grey.shade800,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 2),
            Icon(
              _earlierOpen ? Icons.expand_more : Icons.chevron_right,
              size: 20,
              color: Colors.grey.shade800,
            ),
          ],
        ),
      ),
    );
  }

  Widget _earlierCorner(int count, {double bottom = 8}) {
    return Padding(
      padding: EdgeInsets.fromLTRB(12, 8, 12, bottom),
      child: _earlierButton(count),
    );
  }

  /// Every tap or scroll restarts the 30 seconds.
  Widget _watchActivity({required Widget child}) {
    return Listener(
      onPointerDown: (_) {
        _touchCount++;
        _restartEarlierTimer();
      },
      onPointerUp: (_) => _restartEarlierTimer(),
      child: NotificationListener<ScrollUpdateNotification>(
        onNotification: (_) {
          _restartEarlierTimer();
          return false;
        },
        child: child,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    _syncEarlierTimer();
    final groups = _groupReceipts();
    final earlierCount =
        _inTrash ? 0 : _receipts.where((f) => !_isToday(f)).length;
    _positions = _mergedPositions();
    final orderedTitles = <String>[];
    if (groups.containsKey('Today')) orderedTitles.add('Today');
    if (groups.containsKey('Yesterday')) orderedTitles.add('Yesterday');

    final olderTitles =
        groups.keys
            .where((title) => title != 'Today' && title != 'Yesterday')
            .toList()
          ..sort((a, b) {
            final dateA = groups[a]!.first.lastModifiedSync();
            final dateB = groups[b]!.first.lastModifiedSync();
            return dateB.compareTo(dateA);
          });

    orderedTitles.addAll(olderTitles);

    // On the main screen Today comes first, then the Earlier row.
    final todayTitles =
        _inTrash
            ? orderedTitles
            : orderedTitles.where((t) => t == 'Today').toList();
    final earlierTitles =
        _inTrash
            ? <String>[]
            : orderedTitles.where((t) => t != 'Today').toList();

    Widget title;
    if (_isSelecting) {
      title = Text('${_selectedPaths.length} selected');
    } else if (_inTrash) {
      title = Text('Trash (${_trash.length})');
    } else {
      title = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Tokens ($_todayCount)'),
          if (_trash.isNotEmpty)
            IconButton(
              tooltip: 'Trash',
              icon: Badge(
                backgroundColor: Colors.grey.shade700,
                textColor: Colors.white,
                label: Text('${_trash.length}'),
                child: Icon(Icons.delete_outline, color: Colors.grey.shade700),
              ),
              onPressed:
                  () => setState(() {
                    _inTrash = true;
                    _selectedPaths.clear();
                  }),
            ),
        ],
      );
    }

    Widget? leading;
    if (_isSelecting) {
      leading = IconButton(
        onPressed: () => setState(() => _selectedPaths.clear()),
        icon: const Icon(Icons.close),
      );
    } else if (_inTrash) {
      leading = IconButton(
        tooltip: 'Back to tokens',
        onPressed: () => setState(() => _inTrash = false),
        icon: const Icon(Icons.arrow_back),
      );
    }

    return PopScope(
      canPop: !_isSelecting && !_inTrash && !(_earlierOpen && earlierCount > 0),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;

        if (_isSelecting) {
          // Back cancels selection without leaving this screen.
          _endDrag();
          setState(() {
            _selectedPaths.clear();
            _baseSelection.clear();
            _anchorIndex = null;
            _dragPos = null;
          });
        } else if (_inTrash) {
          // Back from Trash returns to saved receipts.
          setState(() {
            _inTrash = false;
            _selectedPaths.clear();
          });
        } else {
          // Back closes Earlier.
          _closeEarlier();
        }
      },
      child: EdgeSwipe(
        enabled: _swipeEnabled && !_isSelecting,
        icon: Icons.arrow_back,
        onSwipe: () => Navigator.maybePop(context),
        child: Theme(
          data: Theme.of(context),
          child: Scaffold(
            backgroundColor: _inTrash ? _trashColor : const Color(0xFFE5E5EA),
            appBar: AppBar(
              backgroundColor: _inTrash ? _trashColor : const Color(0xFFE5E5EA),

              surfaceTintColor: Colors.transparent,
              scrolledUnderElevation: 0,
              leading: leading,
              title: title,
              actions: [
                if (_isSelecting) ...[
                  if (!_inTrash) _encryptButton(),
                  IconButton(
                    tooltip:
                        _isEverythingSelected
                            ? 'Deselect all'
                            : 'Select everything',
                    icon: Icon(
                      _isEverythingSelected ? Icons.deselect : Icons.select_all,
                    ),
                    onPressed: _toggleSelectEverything,
                  ),
                ] else if (_inTrash) ...[
                  if (_trash.isNotEmpty)
                    TextButton.icon(
                      onPressed: _deleteAllForever,
                      icon: const Icon(Icons.delete_forever, size: 20),
                      label: const Text('Delete all'),
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.red.shade700,
                      ),
                    ),
                ] else ...[
                  _encryptButton(),
                  // Keeps it where it sits in selection mode
                  // (the space of the "Select everything" button).
                  const SizedBox(width: 48),
                ],
              ],
            ),
            body: _watchActivity(
              child:
                  (_inTrash ? _trash : _receipts).isEmpty
                      ? Center(
                        child: Text(
                          _inTrash ? 'Trash is empty' : 'No images saved yet',
                          style: const TextStyle(
                            fontSize: 16,
                            color: Colors.grey,
                          ),
                        ),
                      )
                      : CustomScrollView(
                        key: _listKey,
                        controller: _scroll,
                        slivers: [
                          SliverList.list(
                            children: [
                              for (final t in todayTitles)
                                _buildDateSection(t, groups[t]!),
                              if (!_inTrash && todayTitles.isEmpty)
                                const Padding(
                                  padding: EdgeInsets.symmetric(vertical: 32),
                                  child: Text(
                                    'No tokens today',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 16,
                                      color: Colors.grey,
                                    ),
                                  ),
                                ),
                              if (_earlierOpen && earlierCount > 0) ...[
                                Align(
                                  alignment: Alignment.centerLeft,
                                  child: _earlierCorner(earlierCount),
                                ),
                                for (final t in earlierTitles)
                                  _buildDateSection(t, groups[t]!),
                              ],
                            ],
                          ),
                          // Closed: bottom-left, or below today's images.
                          if (!_earlierOpen && earlierCount > 0)
                            SliverFillRemaining(
                              hasScrollBody: false,
                              child: Align(
                                alignment: Alignment.bottomLeft,
                                child: _earlierCorner(
                                  earlierCount,
                                  bottom:
                                      12 +
                                      MediaQuery.viewPaddingOf(context).bottom,
                                ),
                              ),
                            )
                          else
                            SliverToBoxAdapter(
                              child: SizedBox(
                                height:
                                    8 +
                                    MediaQuery.viewPaddingOf(context).bottom,
                              ),
                            ),
                        ],
                      ),
            ),

            // The bar slides in and out smoothly.
            bottomNavigationBar: AnimatedSize(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOut,
              alignment: Alignment.topCenter,
              child:
                  _isSelecting ? _buildSelectionBar() : const SizedBox.shrink(),
            ),
          ),
        ),
      ),
    );
  }
}
