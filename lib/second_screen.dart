import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:token_taker/receipt_viewer_screen.dart';
import 'package:flutter/rendering.dart';
import 'package:gal/gal.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:token_taker/receipttotal_calculate_sharehelper.dart';
import 'package:token_taker/saved_tokens.dart';
import 'package:token_taker/vault_backup.dart';
import 'package:token_taker/settings_screen.dart';

/// Everything needed to save a token as an image. Used by FirstScreen.
class TokenSaver {
  TokenSaver._();

  static const String _receiptCounterKey = 'receipt_counter_value';
  static const String _receiptCounterDayKey = 'receipt_counter_day';
  static const String _trCounterKey = 'receipt_counter_tr_value';
  static const String _trCounterDayKey = 'receipt_counter_tr_day';
  static const String _saveToDeviceGalleryKey = 'save_to_device_gallery';
  static const String _saveDestinationKey = 'save_destination';
  static const String _valueSizeKey =
      'value_size_level'; // same as SettingsKeys.valueSizeLevel
  // static const String _colorCounterKey = 'receipt_color_counter';

  static bool _busy = false;

  // ---------- TOTAL ----------

  static bool _isHE(String n) =>
      (n.length == 2 &&
          int.tryParse(n[0]) != null &&
          (n[1] == 'H' || n[1] == 'E')) ||
      n == 'AP' ||
      n == 'HP';

  static bool _isV(String n) =>
      n.length == 3 && RegExp(r'^[0-9]{2}V$').hasMatch(n);

  static int _group(String n) => _isV(n) ? 2 : (_isHE(n) ? 1 : 0);

  static int _vCount(String n) {
    final a = int.parse(n[0]);
    final b = int.parse(n[1]);
    final cA = a >= 5 ? a - 5 : a + 5;
    final cB = b >= 5 ? b - 5 : b + 5;
    return <String>{
      '$a$b',
      '$b$a',
      '$cA$cB',
      '$cB$cA',
      '$a$cB',
      '$cB$a',
      '$cA$b',
      '$b$cA',
    }.length;
  }

  static int total(List<Map<String, String>> data, bool isTR) {
    int total = 0;
    for (final item in data) {
      final n = item['num'] ?? '';
      final fr = isTR ? 0 : (int.tryParse(item['fr'] ?? '') ?? 0);
      final sr = int.tryParse(item['sr'] ?? '') ?? 0;

      if (_isHE(n)) {
        total += (fr * 10) + (sr * 10);
      } else if (_isV(n)) {
        final c = _vCount(n);
        total += (fr * c) + (sr * c);
      } else {
        total += fr + sr;
      }
    }
    return total;
  }

  // ---------- CONFIRM DIALOG (overlay, so the keyboard stays open) ----------

  static Future<bool> confirm(BuildContext context, int total) {
    final completer = Completer<bool>();
    final overlay = Overlay.of(context, rootOverlay: true);
    late OverlayEntry entry;

    void close(bool value) {
      if (completer.isCompleted) return;
      entry.remove();
      entry.dispose();
      completer.complete(value);
    }

    entry = OverlayEntry(
      builder: (_) => _ConfirmCard(total: total, onResult: close),
    );
    overlay.insert(entry);
    return completer.future;
  }

  // ---------- RECEIPT NUMBER ----------

  static String _dayKey() {
    final n = DateTime.now();
    return '${n.year}-${n.month}-${n.day}';
  }

  // FR, SR share one counter. TR has its own counter.
  static Future<int> _peekReceiptNo(Directory dir, bool tr) async {
    final prefs = await SharedPreferences.getInstance();
    final today = _dayKey();

    if (prefs.getString(tr ? _trCounterDayKey : _receiptCounterDayKey) ==
        today) {
      return (prefs.getInt(tr ? _trCounterKey : _receiptCounterKey) ?? 0) + 1;
    }

    // First save of the day in this mode: continue after the highest number
    // used today, including images in Trash.
    final now = DateTime.now();
    final numbers = await ReceiptNumbers.loadAll();
    final files = [
      ...await ReceiptStorage.listJpgs(dir),
      ...await ReceiptStorage.listJpgs(await ReceiptStorage.trashDir()),
    ];

    var highest = 0;
    for (final f in files) {
      final m = f.lastModifiedSync();
      final sameDay =
          m.year == now.year && m.month == now.month && m.day == now.day;
      if (!sameDay) continue;

      final saved = numbers[ReceiptTotals.nameOf(f)];
      if ((saved?.tr ?? false) != tr) continue;
      highest = math.max(highest, saved?.no ?? 0);
    }
    return highest + 1;
  }

  static Future<void> _commitReceiptNo(int no, bool tr) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      tr ? _trCounterDayKey : _receiptCounterDayKey,
      _dayKey(),
    );
    await prefs.setInt(tr ? _trCounterKey : _receiptCounterKey, no);
  }

  // Goes up by one for every saved image and never goes down,
  // so deleting images never makes a color repeat.
  // static Future<int> _peekColorIndex() async {
  //   final prefs = await SharedPreferences.getInstance();
  //   return prefs.getInt(_colorCounterKey) ?? 0;
  // }

  // static Future<void> _commitColorIndex(int index) async {
  //   final prefs = await SharedPreferences.getInstance();
  //   await prefs.setInt(_colorCounterKey, index + 1);
  // }

  // static Color _background(int index) {
  //   const colors = [
  //     Color(0xFFFFFFFF),
  //     Color(0xFFFFF59D),
  //     Color(0xFFA5D6A7),
  //     Color(0xFF90CAF9),
  //     Color(0xFFFFCC80),
  //     Color(0xFFCE93D8),
  //     Color(0xFFEF9A9A),
  //     Color(0xFFB0BEC5),
  //     Color(0xFF80DEEA),
  //   ];
  //   return colors[index % colors.length];
  // }

  // 0 = app only, 1 = device gallery only, 2 = both
  static Future<bool> _saveToGalleryToo() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool('auto_encrypt_enabled') ?? false) return false;
    final saved = prefs.getInt(_saveDestinationKey);
    if (saved != null) return saved == 2;
    return prefs.getBool(_saveToDeviceGalleryKey) ?? true;
  }

  // ---------- CAPTURE ----------

  /// Builds the receipt in a temporary overlay, captures it, removes it.
  static Future<({Uint8List rgba, int w, int h})?> _capture(
    BuildContext context,
    Widget receipt,
  ) async {
    final key = GlobalKey();
    final entry = OverlayEntry(
      builder:
          (_) => Positioned(
            left: 0,
            top: 0,
            child: IgnorePointer(
              child: Opacity(
                opacity: 0.01,
                child: RepaintBoundary(key: key, child: receipt),
              ),
            ),
          ),
    );
    Overlay.of(context, rootOverlay: true).insert(entry);

    try {
      await WidgetsBinding.instance.endOfFrame;
      await WidgetsBinding.instance.endOfFrame;

      final boundary = key.currentContext?.findRenderObject();
      if (boundary is! RenderRepaintBoundary ||
          !boundary.attached ||
          !boundary.hasSize) {
        return null;
      }

      final image = await boundary.toImage(pixelRatio: 2.0);
      try {
        final bd = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        if (bd == null) return null;
        return (
          // Exact copy, so the buffer size is exactly width * height * 4.
          rgba: Uint8List.fromList(
            bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes),
          ),
          w: image.width,
          h: image.height,
        );
      } finally {
        image.dispose();
      }
    } finally {
      entry.remove();
      entry.dispose();
    }
  }

  // Runs in a background isolate so the screen does not freeze.
  static Uint8List _encodeJpg(Uint8List rgba, int w, int h) {
    final image = img.Image.fromBytes(
      width: w,
      height: h,
      bytes: rgba.buffer,
      bytesOffset: rgba.offsetInBytes,
      numChannels: 4,
    );
    return Uint8List.fromList(img.encodeJpg(image, quality: 88));
  }

  // Separate function so the isolate closure captures ONLY these three values.
  static Future<Uint8List> _encodeJpgInBackground(
    Uint8List rgba,
    int w,
    int h,
  ) {
    return Isolate.run(() => _encodeJpg(rgba, w, h));
  }

  static Future<void> _viewSaved(BuildContext context, File file) async {
    final files = await ReceiptStorage.listJpgs(
      await ReceiptStorage.receiptsDir(),
    );
    files.sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));

    final index = files.indexWhere((f) => f.path == file.path);
    if (index == -1 || !context.mounted) return;

    await Navigator.push(
      context,
      MaterialPageRoute(
        builder:
            (_) => ReceiptViewerScreen(
              files: files,
              initialIndex: index,
              onShare: (f) => ShareHelper.shareFiles([f]),
            ),
      ),
    );
  }
  // ---------- SAVE ----------

  /// Returns true if the image was saved (app and/or gallery).
  static Future<bool> save(
    BuildContext context, {
    required List<Map<String, String>> data,
    required String name,
    required bool isTRMode,
    required void Function(String message, {VoidCallback? onView}) notify,
  }) async {
    if (_busy) return false;
    _busy = true;

    try {
      final directory = await ReceiptStorage.receiptsDir();
      // final colorIndex = await _peekColorIndex();
      final receiptNo = await _peekReceiptNo(directory, isTRMode);

      final prefs = await SharedPreferences.getInstance();
      final sizeLevel = (prefs.getInt(_valueSizeKey) ?? 0).clamp(-3, 3);

      if (!context.mounted) return false;

      final receipt = _ReceiptView(
        valueSizeLevel: sizeLevel,
        data: data,
        name: name,
        isTR: isTRMode,
        receiptNo: receiptNo,
        background: Colors.white,
        time: DateTime.now(),
        textScaler: TextScaler.noScaling,
        discountPercent: SettingsKeys.discountFor(prefs, total(data, isTRMode)),
      );

      final shot = await _capture(context, receipt);
      if (shot == null) {
        notify('Image capture failed.');
        return false;
      }

      final jpgBytes = await _encodeJpgInBackground(shot.rgba, shot.w, shot.h);

      final now = DateTime.now();
      String two(int n) => n.toString().padLeft(2, '0');
      final hour12 = now.hour % 12 == 0 ? 12 : now.hour % 12;
      final period = now.hour >= 12 ? 'PM' : 'AM';
      final fileName =
          '${two(now.day)}-${two(now.month)}-${two(now.year % 100)}_'
          '${two(hour12)}-${two(now.minute)}-${two(now.second)}_$period.jpg';

      final saveToGallery = await _saveToGalleryToo();
      final file = File('${directory.path}/$fileName');
      await file.writeAsBytes(jpgBytes, flush: true);

      if (!await file.exists() || await file.length() == 0) {
        notify('Image was not saved.');
        return false;
      }

      await ReceiptNumbers.save(fileName, receiptNo, isTRMode);
      await ReceiptTotals.save(fileName, total(data, isTRMode));
      await _commitReceiptNo(receiptNo, isTRMode);
      await VaultBackup.secureAppImages([file]);

      var message = 'Image saved in the app.';
      if (saveToGallery) {
        try {
          var hasAccess = await Gal.hasPermission();
          if (!hasAccess) hasAccess = await Gal.requestPermission();
          if (hasAccess) {
            await Gal.putImage(file.path, album: 'Token Taker');
            message = 'Image saved in the app and device Gallery.';
          } else {
            message = 'Image saved in the app. Gallery permission was denied.';
          }
        } catch (e) {
          message = 'Image saved in the app. Gallery: $e';
        }
      }

      notify(message, onView: () => _viewSaved(context, file));
      return true;
    } catch (e) {
      notify('Could not save Image: $e');
      return false;
    } finally {
      _busy = false;
    }
  }
}

// ================= CONFIRM CARD =================

class _ConfirmCard extends StatefulWidget {
  final int total;
  final void Function(bool value) onResult;

  const _ConfirmCard({required this.total, required this.onResult});

  @override
  State<_ConfirmCard> createState() => _ConfirmCardState();
}

class _ConfirmCardState extends State<_ConfirmCard> {
  // Buttons can't take focus, so the keyboard stays open.
  final FocusNode _cancelFocus = FocusNode(canRequestFocus: false);
  final FocusNode _confirmFocus = FocusNode(canRequestFocus: false);

  @override
  void dispose() {
    _cancelFocus.dispose();
    _confirmFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => widget.onResult(false),
            child: const ColoredBox(color: Colors.black38),
          ),
        ),
        Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Center(
            child: Material(
              elevation: 8,
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              child: SizedBox(
                width: 290,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        'Save this token?',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                          color: Colors.black87,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Total ₹ ${widget.total}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: Colors.blueGrey,
                        ),
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: SizedBox(
                              height: 44,
                              child: OutlinedButton(
                                focusNode: _cancelFocus,
                                onPressed: () => widget.onResult(false),
                                child: const Text(
                                  'Cancel',
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: SizedBox(
                              height: 44,
                              child: ElevatedButton(
                                focusNode: _confirmFocus,
                                onPressed: () => widget.onResult(true),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFF2878D0),
                                  foregroundColor: Colors.white,
                                  elevation: 1,
                                ),
                                child: const Text(
                                  'Confirm',
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// ================= RECEIPT IMAGE =================

class _ReceiptView extends StatelessWidget {
  final List<Map<String, String>> data;
  final String name;
  final bool isTR;
  final int receiptNo;
  final Color background;
  final DateTime time;
  final TextScaler textScaler;
  final int valueSizeLevel; // 0 = default, +1 bigger, -1 smaller
  final double discountPercent; // 0 = discount off

  const _ReceiptView({
    this.valueSizeLevel = 0,
    this.discountPercent = 0,
    required this.data,
    required this.name,
    required this.isTR,
    required this.receiptNo,
    required this.background,
    required this.time,
    required this.textScaler,
  });

  String _money(String v) =>
      (v.trim().isEmpty || v.toLowerCase() == 'nil') ? '' : '₹ $v';

  // True if at least one row has an amount in this column ('fr' or 'sr').
  bool _columnHasAmount(String key) =>
      data.any((item) => _money(item[key] ?? '').isNotEmpty);

  // Amount, or X if the column has other amounts, or blank if it has none.
  String _amountOrX(String v, String key, int index) {
    final m = _money(v);
    if (m.isNotEmpty) return m;

    // Some amounts entered: every blank gets X.
    if (_columnHasAmount(key)) return 'X';

    // Whole column blank: X only on the first and last row.
    return (index == 0 || index == data.length - 1) ? 'X' : '';
  }

  TextSpan _dateSpan(DateTime dt, TextStyle style) {
    String two(int n) => n.toString().padLeft(2, '0');
    final hour12 = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
    final period = dt.hour >= 12 ? 'PM' : 'AM';
    return TextSpan(
      style: style,
      children: [
        TextSpan(
          text:
              '${two(dt.day)}/${two(dt.month)}/${two(dt.year % 100)} | '
              '${two(hour12)}',
        ),
        // Bold colon so it survives black and white printing.
        const TextSpan(
          text: ':',
          style: TextStyle(fontWeight: FontWeight.w900),
        ),
        TextSpan(text: '${two(dt.minute)} $period'),
      ],
    );
  }

  double _textWidth(String text, TextStyle style) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      textScaler: textScaler,
      maxLines: 1,
    )..layout();
    return painter.width;
  }

  /// Draws the ₹ smaller, with only a thin gap before the amount.
  TextSpan _withSmallRupee(String text, TextStyle style, double smaller) {
    if (!text.startsWith('₹')) return TextSpan(text: text, style: style);
    return TextSpan(
      style: style,
      children: [
        TextSpan(
          text: '₹\u2009',
          style: style.copyWith(fontSize: (style.fontSize ?? 17) - smaller),
        ),
        TextSpan(text: text.substring(1).trimLeft()),
      ],
    );
  }

  // How much wider the values are drawn (1.0 = normal). Height is unchanged.
  static const double _valueWidthScale = 1.065;

  Widget _cell(
    String value, {
    bool isHeader = false,
    TextAlign align = TextAlign.center,
    double inset = 0,
    double shift = 0, // moves centered text to the right
  }) {
    final widen = !isHeader && value.trim() != 'X';
    final scaleAlignment =
        align == TextAlign.left
            ? Alignment.centerLeft
            : align == TextAlign.right
            ? Alignment.centerRight
            : Alignment.center;

    final text = Text.rich(
      _withSmallRupee(
        value.isEmpty ? ' ' : value,
        TextStyle(
          color: Colors.black,
          fontSize: isHeader ? 14.0 : (widen ? 19.0 + valueSizeLevel : 17.0),
          fontWeight: isHeader ? FontWeight.w600 : FontWeight.w500,
          height: 1.1,
        ),
        4,
      ),
      textAlign: align,
    );

    return Padding(
      padding: EdgeInsets.fromLTRB(
        align == TextAlign.left ? inset : 3 + shift * 2,
        isHeader ? 5 : 2.4,
        align == TextAlign.right ? inset : 3,
        isHeader ? 5 : 2.4,
      ),
      child:
          widen
              ? Transform.scale(
                scaleX: _valueWidthScale,
                scaleY: 1.0,
                alignment: scaleAlignment,
                child: text,
              )
              : text,
    );
  }

  TableRow _headerRow({required double numInset, required double lastInset}) {
    return TableRow(
      children: [
        _cell('Num', isHeader: true, align: TextAlign.left, inset: numInset),
        if (isTR)
          _cell('TR', isHeader: true, align: TextAlign.right, inset: lastInset)
        else ...[
          _cell('FR', isHeader: true),
          _cell('SR', isHeader: true, align: TextAlign.right, inset: lastInset),
        ],
      ],
    );
  }

  TableRow _dataRow(
    Map<String, String> item, {
    required int index,
    bool showDivider = false,
    required double numInset,
    required double lastInset,
  }) {
    return TableRow(
      decoration:
          showDivider ? _ShortLine(left: numInset, right: lastInset) : null,
      children: [
        // Num: first digit under the "N" of "Num".
        _cell(item['num'] ?? '', align: TextAlign.left, inset: numInset),
        if (isTR)
          // TR: last digit under the end of "TR".
          _cell(
            _amountOrX(item['sr'] ?? '', 'sr', index),
            align: TextAlign.right,
            inset: lastInset,
          )
        else ...[
          // FR: centered under the FR header.
          _cell(_amountOrX(item['fr'] ?? '', 'fr', index)),
          // SR: last digit under the end of "SR".
          _cell(
            _amountOrX(item['sr'] ?? '', 'sr', index),
            align: TextAlign.right,
            inset: lastInset,
          ),
        ],
      ],
    );
  }

  // Label and amount, both right aligned.
  TableRow _amountLine(String label, String amount, {bool big = false}) {
    final style = TextStyle(
      fontSize: big ? 20 : 13,
      fontWeight: big ? FontWeight.bold : FontWeight.w500,
      color: Colors.black,
    );
    Widget cell(String text, double gap) => Padding(
      padding: EdgeInsets.fromLTRB(gap, 1, 0, 1),
      child: Text(text, style: style, textAlign: TextAlign.right),
    );
    return TableRow(children: [cell(label, 0), cell(amount, 12)]);
  }

  @override
  Widget build(BuildContext context) {
    final totalAmount = TokenSaver.total(data, isTR);

    const double receiptWidth = 330;
    const double hPad = 6;
    const double contentWidth = receiptWidth - hPad;

    final cols = isTR ? 2 : 3;
    final colW = contentWidth / cols;

    // weight matches the header cell (w600) so the measured width is exact
    const headerStyle = TextStyle(fontSize: 14, fontWeight: FontWeight.w600);

    const dateStyle = TextStyle(fontSize: 12);

    final receiptTitle =
        receiptNo == 0
            ? name
            : (name.trim().isEmpty ? '$receiptNo.' : '$receiptNo. $name');

    // Name starts exactly above the "Num" text.
    final numW = _textWidth('Num', headerStyle);
    final nameLeft = (colW - numW) / 2;

    // Date ends exactly above the end of the "SR" / "TR" text.
    final lastHeaderW = _textWidth(isTR ? 'TR' : 'SR', headerStyle);
    final lastColStart = colW * (cols - 1);
    final headerRight = lastColStart + (colW + lastHeaderW) / 2;
    final dateRightPad = contentWidth - headerRight;

    // Total's last digit ends exactly below the end of the "SR" / "TR" text.
    final totalRightPad = dateRightPad;
    // Space between the column edge and the header text.
    final numInset = nameLeft; // same start as the name above "Num"
    final lastInset = (colW - lastHeaderW) / 2;
    // Equal gap between the Num / FR / SR header texts.
    final frW = _textWidth('FR', headerStyle);
    final gap =
        isTR ? 0.0 : (headerRight - nameLeft - numW - frW - lastHeaderW) / 2;
    final w0 = nameLeft + numW + gap / 2; // Num column ends mid-gap
    final w1 = frW + gap; // FR centered between the two gaps
    final w2 = contentWidth - w0 - w1; // SR column takes the rest

    final columnWidths =
        isTR
            ? const <int, TableColumnWidth>{
              0: FlexColumnWidth(2),
              1: FlexColumnWidth(2),
            }
            : <int, TableColumnWidth>{
              0: FixedColumnWidth(w0),
              1: FixedColumnWidth(w1),
              2: FixedColumnWidth(w2),
            };

    return MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.noScaling),
      child: Material(
        color: background,
        child: SizedBox(
          width: receiptWidth,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(hPad, 12, 0, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    SizedBox(width: nameLeft),
                    Expanded(
                      child: Text(
                        receiptTitle,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.clip,
                        style: dateStyle.copyWith(color: Colors.black),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text.rich(
                      _dateSpan(time, dateStyle.copyWith(color: Colors.black)),
                      maxLines: 1,
                      softWrap: false,
                    ),
                    SizedBox(width: dateRightPad),
                  ],
                ),
                const SizedBox(height: 6),
                Table(
                  columnWidths: columnWidths,
                  children: [
                    _headerRow(numInset: numInset, lastInset: lastInset),
                    ...data.asMap().entries.map((entry) {
                      final i = entry.key;
                      final item = entry.value;
                      final showDivider =
                          i > 0 &&
                          TokenSaver._group(item['num'] ?? '') !=
                              TokenSaver._group(data[i - 1]['num'] ?? '');
                      return _dataRow(
                        item,
                        index: i,
                        showDivider: showDivider,
                        numInset: numInset,
                        lastInset: lastInset,
                      );
                    }),
                  ],
                ),
                const SizedBox(height: 6),
                Padding(
                  padding: EdgeInsets.only(
                    left: nameLeft,
                    right: totalRightPad < 0 ? 0 : totalRightPad,
                  ),
                  child: Column(
                    children: [
                      const Divider(
                        height: 8,
                        thickness: 1,
                        color: Colors.black,
                      ),
                      Align(
                        alignment: Alignment.centerRight,
                        child: Table(
                          defaultColumnWidth: const IntrinsicColumnWidth(),
                          children: [
                            if (discountPercent > 0) ...[
                              _amountLine('Total', '₹$totalAmount'),
                              _amountLine(
                                'Discount (${SettingsKeys.percentText(discountPercent)}%)',
                                '−₹${totalAmount - SettingsKeys.afterDiscount(totalAmount, discountPercent)}',
                              ),
                              _amountLine(
                                'Net Total',
                                '₹${SettingsKeys.afterDiscount(totalAmount, discountPercent)}',
                                big: true,
                              ),
                            ] else
                              _amountLine('Total', '₹$totalAmount', big: true),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Thin line at the top of a row, inset from both sides.
class _ShortLine extends Decoration {
  final double left;
  final double right;
  const _ShortLine({required this.left, required this.right});

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _ShortLinePainter(this);
}

class _ShortLinePainter extends BoxPainter {
  final _ShortLine line;
  _ShortLinePainter(this.line);

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final width = configuration.size!.width;
    canvas.drawLine(
      offset + Offset(line.left, 0),
      offset + Offset(width - line.right, 0),
      Paint()
        ..color = const Color(0xFF999999)
        ..strokeWidth = 0.6,
    );
  }
}
