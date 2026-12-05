import 'dart:math' as math;

import 'package:gal/gal.dart';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';
import 'package:token_taker/receipt_viewer_screen.dart';
import 'package:token_taker/receipttotal_calculate_sharehelper.dart';
import 'package:token_taker/saved_tokens.dart';
import 'package:token_taker/top_snack.dart';

class SecondScreen extends StatefulWidget {
  final List<Map<String, String>> data;
  final String name;
  final bool isTRMode;
  final VoidCallback? onSaved;

  const SecondScreen({
    super.key,
    required this.data,
    required this.name,
    this.isTRMode = false,
    this.onSaved,
  });

  @override
  State<SecondScreen> createState() => _SecondScreenState();
}

class _SecondScreenState extends State<SecondScreen> {
  Color _currentReceiptBackground = Colors.white;
  int _receiptNo = 0;

  static const String _receiptCounterKey = 'receipt_counter_value';
  static const String _receiptCounterDayKey = 'receipt_counter_day';
  static const String _trCounterKey = 'receipt_counter_tr_value';
  static const String _trCounterDayKey = 'receipt_counter_tr_day';

  String _dayKey() {
    final n = DateTime.now();
    return '${n.year}-${n.month}-${n.day}';
  }

  // FR, SR share one counter. TR has its own counter.
  Future<int> _peekReceiptNo(Directory directory) async {
    final prefs = await SharedPreferences.getInstance();
    final tr = widget.isTRMode;
    final today = _dayKey();

    if (prefs.getString(tr ? _trCounterDayKey : _receiptCounterDayKey) ==
        today) {
      return (prefs.getInt(tr ? _trCounterKey : _receiptCounterKey) ?? 0) + 1;
    }

    // First save of the day in this mode: continue after the highest number
    // used today, including images that are in Trash.
    final now = DateTime.now();
    final numbers = await ReceiptNumbers.loadAll();
    final trashDir = Directory('${directory.parent.path}/trash_receipts');
    final dirs = [directory, if (await trashDir.exists()) trashDir];

    var highest = 0;
    for (final dir in dirs) {
      for (final f in dir.listSync().whereType<File>()) {
        if (!f.path.toLowerCase().endsWith('.jpg')) continue;

        final m = f.lastModifiedSync();
        final sameDay =
            m.year == now.year && m.month == now.month && m.day == now.day;
        if (!sameDay) continue;

        final saved = numbers[ReceiptTotals.nameOf(f)];
        final fileTr = saved?.tr ?? false;
        if (fileTr != tr) continue;

        highest = math.max(highest, saved?.no ?? 0);
      }
    }
    return highest + 1;
  }

  Future<void> _commitReceiptNo(int no) async {
    final prefs = await SharedPreferences.getInstance();
    final tr = widget.isTRMode;
    await prefs.setString(
      tr ? _trCounterDayKey : _receiptCounterDayKey,
      _dayKey(),
    );
    await prefs.setInt(tr ? _trCounterKey : _receiptCounterKey, no);
  }

  Color _receiptBackground(int index) {
    const colors = [
      Color(0xFFFFFFFF), // White (lightest)
      Color(0xFFFFF59D), // Strong yellow
      Color(0xFFA5D6A7), // Medium green
      Color(0xFF90CAF9), // Medium blue
      Color(0xFFFFCC80), // Medium orange
      Color(0xFFCE93D8), // Medium purple
      Color(0xFFEF9A9A), // Medium red/pink
      Color(0xFFB0BEC5), // Medium grey
      Color(0xFF80DEEA), // Medium cyan
    ];

    return colors[index % colors.length];
  }

  static const String _saveToDeviceGalleryKey = 'save_to_device_gallery';
  static const String _saveDestinationKey = 'save_destination';

  // 0 = app only, 1 = device gallery only, 2 = both
  Future<int> _loadSaveDestination() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getInt(_saveDestinationKey);
    if (saved != null && saved >= 0 && saved <= 2) return saved;

    // Older versions stored a true/false switch.
    final legacy = prefs.getBool(_saveToDeviceGalleryKey) ?? true;
    return legacy ? 2 : 0;
  }

  late Timer timer;
  DateTime currentTime = DateTime.now();

  final GlobalKey _receiptKey = GlobalKey();

  List<File> _savedReceipts = [];

  static const String _lastGalleryViewedKey = 'token_taker_last_gallery_viewed';

  int _todayReceiptCount = 0;

  Future<void> _loadTodayReceiptCount() async {
    try {
      final prefs = await SharedPreferences.getInstance();

      int? lastViewed = prefs.getInt(_lastGalleryViewedKey);

      // First launch: start tracking from now.
      if (lastViewed == null) {
        lastViewed = DateTime.now().millisecondsSinceEpoch;
        await prefs.setInt(_lastGalleryViewedKey, lastViewed);
      }

      final directory = await _getReceiptsDirectory();
      int count = 0;

      for (final file in directory.listSync().whereType<File>()) {
        if (!file.path.toLowerCase().endsWith('.jpg')) continue;

        final modified = await file.lastModified();

        if (modified.millisecondsSinceEpoch > lastViewed) {
          count++;
        }
      }

      if (mounted) {
        setState(() {
          _todayReceiptCount = count;
        });
      }
    } catch (e) {
      debugPrint('Could not count new receipts: $e');
    }
  }

  Future<Directory> _getReceiptsDirectory() async {
    final appDir = await getApplicationDocumentsDirectory();
    final directory = Directory('${appDir.path}/saved_receipts');

    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }

    return directory;
  }

  Future<void> _loadSavedReceipts() async {
    try {
      final directory = await _getReceiptsDirectory();

      final files =
          directory
              .listSync()
              .whereType<File>()
              .where((file) => file.path.toLowerCase().endsWith('.jpg'))
              .toList();

      files.sort(
        (a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()),
      );

      if (mounted) {
        setState(() {
          _savedReceipts = files;
        });
      }
    } catch (e) {
      debugPrint('Loading saved receipts failed: $e');
    }
  }

  Future<void> _viewSavedReceipt(File file) async {
    final exists = await file.exists();

    if (!mounted || !exists) return;

    // Load all saved receipts, sorted newest first.
    final directory = await _getReceiptsDirectory();

    final files =
        directory
            .listSync()
            .whereType<File>()
            .where((f) => f.path.toLowerCase().endsWith('.jpg'))
            .toList();

    files.sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));

    // Find the newly saved receipt.
    final initialIndex = files.indexWhere((f) => f.path == file.path);

    if (!mounted || initialIndex == -1) return;

    await Navigator.push(
      context,
      MaterialPageRoute(
        builder:
            (_) => ReceiptViewerScreen(
              files: files,
              initialIndex: initialIndex,
              onShare:
                  (file) =>
                      ShareHelper.shareFiles([file], onNotice: _showMessage),
            ),
      ),
    );
  }

  Future<void> _showSavedReceipts() async {
    // Mark all receipts saved up to now as viewed.
    final prefs = await SharedPreferences.getInstance();

    await prefs.setInt(
      _lastGalleryViewedKey,
      DateTime.now().millisecondsSinceEpoch,
    );

    if (mounted) {
      setState(() {
        _todayReceiptCount = 0;
      });
    }

    await _loadSavedReceipts();

    if (!mounted) return;

    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => SavedReceiptsScreen(receipts: _savedReceipts),
      ),
    );

    if (!mounted) return;

    await _loadTodayReceiptCount();
  }

  bool _isBusy = false;

  bool _alreadySaved = false;

  void _markSaved() {
    if (_alreadySaved) return;
    if (mounted) setState(() => _alreadySaved = true);
    widget.onSaved?.call();
  }

  bool _isHEGroup(String numText) {
    return (numText.length == 2 &&
            int.tryParse(numText[0]) != null &&
            (numText[1] == 'H' || numText[1] == 'E')) ||
        numText == 'AP' ||
        numText == 'HP';
  }

  bool _isVGroup(String numText) {
    return numText.length == 3 && RegExp(r'^[0-9]{2}V$').hasMatch(numText);
  }

  int _getGroup(String numText) {
    if (_isVGroup(numText)) return 2;
    if (_isHEGroup(numText)) return 1;
    return 0;
  }

  @override
  void initState() {
    super.initState();

    _loadSavedReceipts();
    _loadTodayReceiptCount();

    timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        setState(() {
          currentTime = DateTime.now();
        });
      }
    });
  }

  @override
  void dispose() {
    timer.cancel();
    super.dispose();
  }

  // TOTAL AMOUNT

  int getTotalAmount() {
    int total = 0;

    for (final item in widget.data) {
      final numText = item['num'] ?? '';
      final fr = widget.isTRMode ? 0 : (int.tryParse(item['fr'] ?? '') ?? 0);
      final sr = int.tryParse(item['sr'] ?? '') ?? 0;

      final isSingleWithHE =
          (numText.length == 2 &&
              int.tryParse(numText[0]) != null &&
              (numText[1] == 'H' || numText[1] == 'E')) ||
          numText == 'AP' ||
          numText == 'HP';

      final isDoubleWithV =
          numText.length == 3 && RegExp(r'^[0-9]{2}V$').hasMatch(numText);

      if (isSingleWithHE) {
        total += (fr * 10) + (sr * 10);
      } else if (isDoubleWithV) {
        final base = numText.substring(0, 2);

        final a = int.parse(base[0]);
        final b = int.parse(base[1]);

        final cA = a >= 5 ? a - 5 : a + 5;
        final cB = b >= 5 ? b - 5 : b + 5;

        final numbers = <String>{
          '$a$b',
          '$b$a',
          '$cA$cB',
          '$cB$cA',
          '$a$cB',
          '$cB$a',
          '$cA$b',
          '$b$cA',
        };

        total += (fr * numbers.length) + (sr * numbers.length);
      } else {
        total += fr + sr;
      }
    }

    return total;
  }

  // SORT DATA

  List<Map<String, String>> getSortedData() {
    return List<Map<String, String>>.from(widget.data);
  }

  // DISPLAY VALUES

  String displayValue(String value) {
    if (value.trim().isEmpty || value.toLowerCase() == 'nil') {
      return 'X';
    }

    return '₹ $value';
  }

  String displayTRValue(String value) {
    if (value.trim().isEmpty || value.toLowerCase() == 'nil') {
      return 'X';
    }

    return '₹ $value';
  }

  // DATE AND TIME — 12-hour format
  String formatDateTime(DateTime dt, {bool shortYear = false}) {
    String two(int n) => n.toString().padLeft(2, '0');

    final hour12 = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
    final period = dt.hour >= 12 ? 'PM' : 'AM';
    final yearPart = shortYear ? two(dt.year % 100) : '${dt.year}';
    final separator = shortYear ? ' | ' : ' ';

    return '${two(dt.day)}/${two(dt.month)}/$yearPart'
        '$separator'
        '${two(hour12)}:${two(dt.minute)} $period';
  }
  // BORDERLESS TABLE HEADER

  TableRow _buildHeaderRow() {
    return TableRow(
      children: [
        _cell('Num', isHeader: true),
        if (widget.isTRMode)
          _cell('TR', isHeader: true)
        else ...[
          _cell('FR', isHeader: true),
          _cell('SR', isHeader: true),
        ],
      ],
    );
  }

  // BORDERLESS TABLE DATA ROW

  TableRow _buildDataRow(Map<String, String> item, {bool showDivider = false}) {
    return TableRow(
      decoration:
          showDivider
              ? const BoxDecoration(
                border: Border(
                  top: BorderSide(color: Color(0xFF999999), width: 0.6),
                ),
              )
              : null,
      children: [
        _cell(item['num'] ?? ''),
        if (widget.isTRMode)
          _cell(displayTRValue(item['sr'] ?? ''))
        else ...[
          _cell(displayValue(item['fr'] ?? '')),
          _cell(displayValue(item['sr'] ?? '')),
        ],
      ],
    );
  }

  Widget _cell(String value, {bool isHeader = false}) {
    return Padding(
      padding: EdgeInsets.symmetric(
        vertical: isHeader ? 5 : 2.2, // <-- SPACE between rows
        horizontal: 3,
      ),
      child: Text(
        value,
        textAlign: TextAlign.center,
        style: TextStyle(
          color: value == 'X' ? Colors.black38 : Colors.black,
          fontSize: isHeader ? 14 : (value == 'X' ? 15 : 17),
          fontWeight:
              isHeader
                  ? FontWeight.w700
                  : (value.isNotEmpty && !value.startsWith('₹') && value != 'X'
                      ? FontWeight.w600
                      : FontWeight.w500),
          height: 1.1,
        ),
      ),
    );
  }

  Map<int, TableColumnWidth> get _columnWidths {
    if (widget.isTRMode) {
      return const {0: FlexColumnWidth(2), 1: FlexColumnWidth(2)};
    }

    return const {
      0: FlexColumnWidth(2),
      1: FlexColumnWidth(2),
      2: FlexColumnWidth(2),
    };
  }

  // CAPTURE RECEIPT AS PNG
  Future<Uint8List?> _captureReceiptPng() async {
    try {
      await WidgetsBinding.instance.endOfFrame;

      if (!mounted) return null;

      final receiptContext = _receiptKey.currentContext;

      if (receiptContext == null || !receiptContext.mounted) {
        debugPrint('Receipt context is null or unmounted');
        return null;
      }

      final renderObject = receiptContext.findRenderObject();

      if (renderObject is! RenderRepaintBoundary) {
        debugPrint('Receipt boundary is null or invalid');
        return null;
      }

      final boundary = renderObject;

      await Future.delayed(const Duration(milliseconds: 300));

      if (!mounted ||
          !receiptContext.mounted ||
          !boundary.attached ||
          !boundary.hasSize) {
        debugPrint('Receipt boundary is no longer ready');
        return null;
      }

      await WidgetsBinding.instance.endOfFrame;

      if (!mounted ||
          !receiptContext.mounted ||
          !boundary.attached ||
          !boundary.hasSize) {
        debugPrint('Receipt boundary is no longer ready after frame');
        return null;
      }

      final image = await boundary.toImage(pixelRatio: 3.0);

      try {
        final byteData = await image.toByteData(format: ui.ImageByteFormat.png);

        if (byteData == null) {
          debugPrint('Receipt PNG byteData is null');
          return null;
        }

        return byteData.buffer.asUint8List(
          byteData.offsetInBytes,
          byteData.lengthInBytes,
        );
      } finally {
        image.dispose();
      }
    } catch (e, stackTrace) {
      debugPrint('Receipt capture error: $e');
      debugPrintStack(stackTrace: stackTrace);
      return null;
    }
  }

  void _showMessage(String message, {VoidCallback? onView}) {
    if (!mounted) return;

    if (onView == null) {
      TopSnack.show(context, message);
      return;
    }

    TopSnack.hide(); // <- add this
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();

    messenger.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 5),
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.fromLTRB(50, 0, 50, 100),
        padding: const EdgeInsets.fromLTRB(14, 6, 8, 6),
        content: Row(
          children: [
            Expanded(
              child: Text(message, style: const TextStyle(fontSize: 13)),
            ),
            const SizedBox(width: 8),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF2878D0),
                foregroundColor: Colors.white,
                elevation: 0,
                minimumSize: const Size(76, 42),
                padding: const EdgeInsets.symmetric(horizontal: 18),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              onPressed: () {
                messenger.hideCurrentSnackBar();
                onView();
              },
              child: const Text(
                'View',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // SAVE RECEIPT AS JPG
  Future<void> _handlePrintTap() async {
    if (_isBusy || _alreadySaved) return;

    setState(() => _isBusy = true);

    try {
      final directory = await _getReceiptsDirectory();

      final existingFiles =
          directory
              .listSync()
              .whereType<File>()
              .where((file) => file.path.toLowerCase().endsWith('.jpg'))
              .length;

      final receiptNo = await _peekReceiptNo(directory);

      setState(() {
        _currentReceiptBackground = _receiptBackground(existingFiles);
        _receiptNo = receiptNo;
      });

      await WidgetsBinding.instance.endOfFrame;

      final pngBytes = await _captureReceiptPng();
      if (pngBytes == null) {
        _showMessage('Image capture failed.');
        return;
      }

      final decodedImage = img.decodeImage(pngBytes);
      if (decodedImage == null) {
        _showMessage('Could not convert receipt to JPG.');
        return;
      }

      final jpgBytes = Uint8List.fromList(
        img.encodeJpg(decodedImage, quality: 95),
      );

      final now = DateTime.now();
      String two(int n) => n.toString().padLeft(2, '0');
      final hour12 = now.hour % 12 == 0 ? 12 : now.hour % 12;
      final period = now.hour >= 12 ? 'PM' : 'AM';

      final fileName =
          '${two(now.day)}-${two(now.month)}-${two(now.year % 100)}_'
          '${two(hour12)}-${two(now.minute)}-${two(now.second)}_$period.jpg';

      final destination = await _loadSaveDestination();
      final saveToApp = destination != 1;
      final saveToGallery = destination != 0;

      final targetDir = saveToApp ? directory : await getTemporaryDirectory();
      final file = File('${targetDir.path}/$fileName');

      await file.writeAsBytes(jpgBytes, flush: true);

      // Make sure the file really exists before saying "saved".
      if (!await file.exists() || await file.length() == 0) {
        _showMessage('Image was not saved.');
        return;
      }

      var savedInApp = false;
      var savedInGallery = false;
      String? galleryError;

      if (saveToApp) {
        await ReceiptNumbers.save(
          fileName,
          receiptNo,
          widget.isTRMode,
        ); // first
        await ReceiptTotals.save(fileName, getTotalAmount());
        savedInApp = true;
      }

      if (saveToGallery) {
        try {
          var hasAccess = await Gal.hasPermission();
          if (!hasAccess) hasAccess = await Gal.requestPermission();

          if (!hasAccess) {
            galleryError = 'Gallery permission was denied.';
          } else {
            await Gal.putImage(file.path, album: 'Token Taker');
            savedInGallery = true;
          }
        } on GalException catch (e) {
          galleryError = e.type.message;
        } catch (e) {
          galleryError = '$e';
        }
      }

      // Gallery-only images used a temp file; remove it now.
      if (!saveToApp) {
        try {
          if (await file.exists()) await file.delete();
        } catch (_) {}
      }

      if (savedInApp) {
        await _loadTodayReceiptCount();
        await _loadSavedReceipts();
      }

      // Nothing was saved anywhere.
      if (!savedInApp && !savedInGallery) {
        _showMessage('Could not save image. ${galleryError ?? ''}'.trim());
        return;
      }
      await _commitReceiptNo(_receiptNo);
      _markSaved();

      // View: app copy if it exists, otherwise open the gallery app.
      final VoidCallback onView =
          savedInApp
              ? () => _viewSavedReceipt(file)
              : () async {
                try {
                  await Gal.open();
                } catch (_) {}
              };

      if (savedInApp && savedInGallery) {
        _showMessage(
          'Image saved in the app and device Gallery.',
          onView: onView,
        );
      } else if (savedInApp) {
        _showMessage(
          galleryError == null
              ? 'Image saved in the app.'
              : 'Image saved in the app. Gallery: $galleryError',
          onView: onView,
        );
      } else {
        _showMessage('Image saved in the device Gallery.', onView: onView);
      }
    } catch (e) {
      _showMessage('Could not save Image: $e');
    } finally {
      if (mounted) {
        setState(() => _isBusy = false);
      }
    }
  }

  // Width of a text, used to line things up with the table columns.
  double _textWidth(String text, TextStyle style) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    return painter.width;
  }

  Widget _buildOffscreenReceipt() {
    final sortedData = getSortedData();
    final totalAmount = getTotalAmount();

    // Narrower image + small side padding = bigger, clearer text.
    const double receiptWidth = 330;
    const double hPad = 6;
    const double contentWidth = receiptWidth - (hPad * 2);

    final cols = widget.isTRMode ? 2 : 3;
    final colW = contentWidth / cols;

    const headerStyle = TextStyle(fontSize: 14, fontWeight: FontWeight.w700);
    const amountStyle = TextStyle(fontSize: 16, fontWeight: FontWeight.w500);
    const dateStyle = TextStyle(fontSize: 11);

    final dateText = formatDateTime(currentTime, shortYear: true);

    // "3. Ravi" with a name, "3." without a name.
    final receiptTitle =
        _receiptNo == 0
            ? widget.name
            : (widget.name.trim().isEmpty
                ? '$_receiptNo.'
                : '$_receiptNo. ${widget.name}');

    // Name starts exactly above the "Num" text.
    final numW = _textWidth('Num', headerStyle);
    final nameLeft = (colW - numW) / 2;

    // Date ends exactly above the end of the "SR" / "TR" text.
    final lastHeader = widget.isTRMode ? 'TR' : 'SR';
    final lastHeaderW = _textWidth(lastHeader, headerStyle);
    final lastColStart = colW * (cols - 1);
    final headerRight = lastColStart + (colW + lastHeaderW) / 2;
    final dateRightPad = contentWidth - headerRight;

    // Total ends exactly below the widest SR / TR amount.
    double widestAmount = 0;
    for (final item in sortedData) {
      final shown =
          widget.isTRMode
              ? displayTRValue(item['sr'] ?? '')
              : displayValue(item['sr'] ?? '');
      final w = _textWidth(shown, amountStyle);
      if (w > widestAmount) widestAmount = w;
    }
    final amountRight = lastColStart + (colW + widestAmount) / 2;
    final totalRightPad = contentWidth - amountRight;

    return Material(
      color: _currentReceiptBackground,
      child: SizedBox(
        width: receiptWidth,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: hPad, vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  SizedBox(width: nameLeft),
                  // Name is cut off if there is no space. Date is never hidden.
                  Expanded(
                    child: Text(
                      receiptTitle,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.clip,
                      style: dateStyle.copyWith(color: Colors.black54),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    dateText,
                    maxLines: 1,
                    softWrap: false,
                    style: dateStyle.copyWith(color: Colors.black54),
                  ),
                  SizedBox(width: dateRightPad),
                ],
              ),

              const SizedBox(height: 6),

              Table(
                columnWidths: _columnWidths,
                children: [
                  _buildHeaderRow(),
                  ...sortedData.asMap().entries.map((entry) {
                    final index = entry.key;
                    final item = entry.value;

                    final showDivider =
                        index > 0 &&
                        _getGroup(item['num'] ?? '') !=
                            _getGroup(sortedData[index - 1]['num'] ?? '');

                    return _buildDataRow(item, showDivider: showDivider);
                  }),
                ],
              ),

              const SizedBox(height: 6),

              Padding(
                padding: EdgeInsets.only(
                  right: totalRightPad < 0 ? 0 : totalRightPad,
                ),
                child: Text(
                  'Total ₹ $totalAmount',
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: Colors.black,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // BUILD SCREEN

  @override
  Widget build(BuildContext context) {
    final totalAmount = getTotalAmount();
    final sortedData = getSortedData();

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.name, style: const TextStyle(fontSize: 14)),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Center(
              child: Text(
                formatDateTime(currentTime),
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ),
        ],
      ),

      body: Stack(
        children: [
          Column(
            children: [
              // FIXED HEADER
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Table(
                  columnWidths: _columnWidths,
                  children: [_buildHeaderRow()],
                ),
              ),

              // NO DIVIDER, CARD, OR ROW BORDER
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 0,
                  ),
                  children: [
                    ...sortedData.asMap().entries.map((entry) {
                      final index = entry.key;
                      final item = entry.value;

                      final showDivider =
                          index > 0 &&
                          _getGroup(item['num'] ?? '') !=
                              _getGroup(sortedData[index - 1]['num'] ?? '');

                      return Table(
                        columnWidths: _columnWidths,
                        children: [
                          _buildDataRow(item, showDivider: showDivider),
                        ],
                      );
                    }),

                    const SizedBox(height: 8),

                    Align(
                      alignment: Alignment.centerRight,
                      child: Text(
                        'Total ₹ $totalAmount',
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),

                    const SizedBox(height: 12),
                  ],
                ),
              ),
            ],
          ),

          // OFFSCREEN RECEIPT FOR JPG CAPTURE
          Positioned(
            left: 0,
            top: 0,
            child: IgnorePointer(
              child: Opacity(
                opacity: 0.01,
                child: RepaintBoundary(
                  key: _receiptKey,
                  child: _buildOffscreenReceipt(),
                ),
              ),
            ),
          ),
        ],
      ),

      // BOTTOM BAR
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Saved receipts',
                onPressed: _showSavedReceipts,
                icon: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    const Icon(Icons.photo_library_outlined),
                    if (_todayReceiptCount > 0)
                      Positioned(
                        right: -9,
                        top: -7,
                        child: Container(
                          padding: const EdgeInsets.all(3),
                          constraints: const BoxConstraints(
                            minWidth: 17,
                            minHeight: 17,
                          ),
                          decoration: const BoxDecoration(
                            color: Colors.red,
                            shape: BoxShape.circle,
                          ),
                          child: Text(
                            '$_todayReceiptCount',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                iconSize: 28,
              ),

              const Spacer(),

              ElevatedButton.icon(
                onPressed: (_isBusy || _alreadySaved) ? null : _handlePrintTap,
                icon:
                    _isBusy
                        ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                        : Icon(_alreadySaved ? Icons.check : Icons.save_alt),
                label: Text(
                  _isBusy ? 'Saving...' : (_alreadySaved ? 'Saved' : 'Save'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
