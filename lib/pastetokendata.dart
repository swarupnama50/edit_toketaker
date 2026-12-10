import 'dart:async';
import 'package:token_taker/top_snack.dart';
import 'package:material_ui/material_ui.dart';

/// Reads pasted text (WhatsApp messages, typed lists) into token rows,
/// and shows the "Add rows below?" confirmation.
class PasteTokenData {
  PasteTokenData._();

  // WhatsApp headers such as:
  //   [30/10, 1:52 pm] User Name (t):
  //   [30/10/2026, 1:52:10 PM] Name:
  //   30/10/2026, 1:52 pm - Name:
  // Each header is replaced with a line break, so the message after it
  // (e.g. "45=10") is kept, even when a header is glued to the previous
  // line like "12-180[30/10, 1:52 pm] Name: Fr."
  static final RegExp _whatsappHeader = RegExp(
    r'\[\s*\d{1,2}[/.\-]\d{1,2}(?:[/.\-]\d{2,4})?,?\s*'
    r'\d{1,2}:\d{2}(?::\d{2})?\s*(?:[ap]\.?m\.?)?\s*\]\s*[^:\n\]]*:'
    r'|'
    r'\d{1,2}[/.\-]\d{1,2}[/.\-]\d{2,4},?\s*'
    r'\d{1,2}:\d{2}(?::\d{2})?\s*(?:[ap]\.?m\.?)?\s*[-–]\s*[^:\n]*:',
    caseSensitive: false,
  );

  // Every symbol / space is ignored: only runs of digits or letters are kept.
  static final RegExp _tokenPattern = RegExp(r'\d+|[A-Za-z]+');
  static final RegExp _digitsOnly = RegExp(r'^\d+$');
  static final RegExp _totalLine = RegExp(
    r'^(?:total|grand\s+total)\b',
    caseSensitive: false,
  );

  // Spelled-out words such as "All Pair", "Aal par", "Alfair", "Half Pair".
  static final RegExp _allPair = RegExp(r'^A[AL]{0,3}[PF][AEI]{0,2}RS?$');
  static final RegExp _halfPair = RegExp(
    r'^(?=.*[FP])H[AEL]{0,3}F?P?[AEI]{0,2}RS?$',
  );

  static bool _validAmount(String t) {
    final amount = int.tryParse(t);
    return amount != null &&
        amount >= 1 &&
        amount <= 15000 &&
        !t.startsWith('0');
  }

  static final RegExp _srWord = RegExp(
    r'(?<![A-Za-z])sr(?![A-Za-z])',
    caseSensitive: false,
  );
  static final RegExp _frWord = RegExp(
    r'(?<![A-Za-z])fr(?![A-Za-z])',
    caseSensitive: false,
  );
  static final RegExp _labelAlone = RegExp(
    r'^\W*(fr|sr|tr)\W*$',
    caseSensitive: false,
  );
  static final RegExp _hasDigit = RegExp(r'\d');

  /// Returns, for every line of one block, whether it belongs to SR (true) or FR (false).
  ///
  /// [isMessage] is true when the block is one WhatsApp message (it came after a
  /// "[10/12, 2:25 pm] Name:" separator).
  static List<bool> _sectionLabels(
    List<String> lines, {
    required bool isMessage,
  }) {
    final n = lines.length;
    final result = List<bool>.filled(n, false);

    // ---- WhatsApp message: "sr" anywhere inside it -> whole message SR.
    //      Nothing or only "fr" -> whole message FR.
    if (isMessage) {
      final hasSr = lines.any(_srWord.hasMatch);
      final hasFr = lines.any(_frWord.hasMatch);
      if (!hasSr) return result;
      if (!hasFr) return List<bool>.filled(n, true);
      // both fr and sr in the same message: fall through to section logic
    }

    // ---- Standalone label lines ("fr" / "sr" on a line of their own).
    final alone = <int>[];
    for (int i = 0; i < n; i++) {
      final m = _labelAlone.firstMatch(lines[i].trim());
      if (m != null && m.group(1)!.toLowerCase() != 'tr') alone.add(i);
    }

    if (alone.isNotEmpty) {
      bool isSrAt(int i) => _srWord.hasMatch(lines[i]);

      final rowsBefore = lines.take(alone.first).any(_hasDigit.hasMatch);
      final rowsAfter = lines.skip(alone.last + 1).any(_hasDigit.hasMatch);

      if (rowsBefore && !rowsAfter) {
        // Label AFTER its rows (footer):  rows / fr / rows / sr
        var start = 0;
        for (final idx in alone) {
          for (int j = start; j <= idx; j++) {
            result[j] = isSrAt(idx);
          }
          start = idx + 1;
        }
      } else {
        // Label BEFORE its rows (header):  fr / rows / sr / rows
        // Rows above the first label stay FR.
        for (int k = 0; k < alone.length; k++) {
          final start = alone[k] + 1;
          final end = k + 1 < alone.length ? alone[k + 1] : n;
          for (int j = start; j < end; j++) {
            result[j] = isSrAt(alone[k]);
          }
        }
      }
      return result;
    }

    // ---- Inline labels ("47-25fr", "56-10sr").
    // A row without a label takes the label of the row above it;
    // rows before the first label take the first label below them.
    final labels = List<bool?>.filled(n, null);
    for (int i = 0; i < n; i++) {
      if (!_hasDigit.hasMatch(lines[i])) continue;
      if (_srWord.hasMatch(lines[i])) {
        labels[i] = true;
      } else if (_frWord.hasMatch(lines[i])) {
        labels[i] = false;
      }
    }
    bool? current;
    for (int i = 0; i < n; i++) {
      if (labels[i] != null) {
        current = labels[i];
      } else if (current != null) {
        labels[i] = current;
      }
    }
    current = null;
    for (int i = n - 1; i >= 0; i--) {
      if (labels[i] != null) {
        current = labels[i];
      } else if (current != null) {
        labels[i] = current;
      }
    }
    for (int i = 0; i < n; i++) {
      result[i] = labels[i] ?? false;
    }
    return result;
  }

  /// Turns pasted text into rows of {'num', 'fr', 'sr'}.
  /// In TR mode the amount is always put in 'sr' (the TR box).
  static List<Map<String, String>> parse(
    String rawText, {
    required bool isTRMode,
    int maxRows = 200,
  }) {
    // \u0001 marks where one WhatsApp message ends and the next begins.
    final text = rawText.replaceAll(_whatsappHeader, '\n\u0001\n');
    if (text.trim().isEmpty) return [];

    final parsedRows = <Map<String, String>>[];

    // "Fr. total,325" / "Sr. total,400" label the rows above them.
    final footer = RegExp(r'^\s*(fr|sr|tr)\b\W*total', caseSensitive: false);

    final isWhatsapp = text.contains('\u0001');

    final lines = <MapEntry<String, bool>>[];
    for (final block in text.split('\u0001')) {
      final blockLines = block.split(RegExp(r'\r?\n'));

      // Footer-based labelling.
      final isSrLine = List<bool>.filled(blockLines.length, false);
      var sectionStart = 0;
      var usedFooter = false;

      for (int i = 0; i < blockLines.length; i++) {
        final m = footer.firstMatch(blockLines[i].trim());
        if (m == null) continue;
        usedFooter = true;
        final isSr = m.group(1)!.toLowerCase() == 'sr';
        for (int j = sectionStart; j < i; j++) {
          isSrLine[j] = isSr;
        }
        sectionStart = i + 1;
      }

      if (usedFooter) {
        for (int i = 0; i < blockLines.length; i++) {
          lines.add(MapEntry(blockLines[i], isSrLine[i]));
        }
        continue;
      }

      // No footer total: decide FR / SR with the new rules.
      final isSrBlockLine = _sectionLabels(blockLines, isMessage: isWhatsapp);
      for (int i = 0; i < blockLines.length; i++) {
        lines.add(MapEntry(blockLines[i], isSrBlockLine[i]));
      }
    }

    for (final entry in lines) {
      final line = entry.key;
      final blockSr = entry.value;
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      if (_totalLine.hasMatch(trimmed)) continue;

      final tokens =
          _tokenPattern
              .allMatches(trimmed)
              .map((m) => m.group(0)!.toUpperCase())
              .toList();

      if (tokens.isEmpty) continue;

      // ---------- 1. Find the Num ----------
      String num = '';
      int next = 0; // index of the first token after the Num

      final first = tokens[0];
      String? compactAmount;

      if (_digitsOnly.hasMatch(first)) {
        final hasNextLetters =
            tokens.length > 1 && !_digitsOnly.hasMatch(tokens[1]);

        if (first.length == 2) {
          // 45 / 45V / 45!V / 45!velu
          num = first;
          next = 1;
          if (hasNextLetters && tokens[1].startsWith('V')) {
            num += 'V';
            next = 2;
          }
        } else if (first.length == 1) {
          // 4E / 4!E / 4#H / 4 hoze
          if (hasNextLetters &&
              (tokens[1].startsWith('H') || tokens[1].startsWith('E'))) {
            num = first + tokens[1][0];
            next = 2;
          } else {
            continue;
          }
        } else if (first.length > 2) {
          // Joined number and amount: 1510 = Num 15, Amount 10
          final possibleNum = first.substring(0, 2);
          final possibleAmount = first.substring(2);

          if (!_validAmount(possibleAmount)) continue;

          num = possibleNum;
          compactAmount = possibleAmount;
          next = 1;
        } else {
          continue;
        }
      } else {
        // AP / HP, also A!P and H-P, and spelled-out words.
        final second =
            tokens.length > 1 && !_digitsOnly.hasMatch(tokens[1])
                ? tokens[1]
                : '';

        if (first.startsWith('AP') || first.startsWith('HP')) {
          num = first.substring(0, 2);
          next = 1;
        } else if ((first == 'A' || first == 'H') &&
            tokens.length > 1 &&
            tokens[1].startsWith('P')) {
          num = '${first}P';
          next = 2;
        } else if (_allPair.hasMatch(first)) {
          // "Alfair", "Allpair"
          num = 'AP';
          next = 1;
        } else if (_halfPair.hasMatch(first)) {
          // "Halfpair"
          num = 'HP';
          next = 1;
        } else if (second.isNotEmpty && _allPair.hasMatch(first + second)) {
          // "All Pair", "Aal par"
          num = 'AP';
          next = 2;
        } else if (second.isNotEmpty && _halfPair.hasMatch(first + second)) {
          // "Half Pair"
          num = 'HP';
          next = 2;
        } else {
          continue;
        }
      }

      // ---------- 2. Find the amounts ----------
      String? frLabel, srLabel, trLabel;
      final unlabelled = <String>[];

      if (compactAmount != null) {
        unlabelled.add(compactAmount);
      }

      String? pendingLabel;
      // True when the previous token was an amount with no label yet,
      // so a label written after it ("96-10 sr") applies to that amount.
      bool lastWasUnlabelled = compactAmount != null;

      for (int i = next; i < tokens.length; i++) {
        final t = tokens[i];

        if (_digitsOnly.hasMatch(t)) {
          lastWasUnlabelled = false;
          if (_validAmount(t)) {
            if (pendingLabel == 'FR') {
              frLabel = t;
            } else if (pendingLabel == 'SR') {
              srLabel = t;
            } else if (pendingLabel == 'TR') {
              trLabel = t;
            } else {
              unlabelled.add(t);
              lastWasUnlabelled = true;
            }
          }
          pendingLabel = null;
        } else {
          final isLabel = t == 'FR' || t == 'SR' || t == 'TR';

          if (isLabel && lastWasUnlabelled && unlabelled.isNotEmpty) {
            // Label after the amount: "96-10 sr"
            final amount = unlabelled.removeLast();
            if (t == 'FR') frLabel = amount;
            if (t == 'SR') srLabel = amount;
            if (t == 'TR') trLabel = amount;
            pendingLabel = null;
          } else {
            // Label before the amount: "sr 10"
            pendingLabel = isLabel ? t : null;
          }
          lastWasUnlabelled = false;
        }
      }

      // ---------- 3. Assign FR / SR ----------
      String fr = '';
      String sr = '';

      if (isTRMode) {
        sr =
            trLabel ??
            srLabel ??
            frLabel ??
            (unlabelled.isNotEmpty ? unlabelled.last : '');
      } else {
        fr = frLabel ?? '';
        sr = srLabel ?? '';

        final rest = List<String>.from(unlabelled);
        // The message has "sr" somewhere: its plain amounts go to SR.
        if (blockSr && sr.isEmpty && rest.isNotEmpty) sr = rest.removeAt(0);
        if (fr.isEmpty && rest.isNotEmpty) fr = rest.removeAt(0);
        if (sr.isEmpty && rest.isNotEmpty) sr = rest.removeAt(0);
      }

      parsedRows.add({'num': num, 'fr': fr, 'sr': sr});

      if (parsedRows.length >= maxRows) break;
    }

    return parsedRows;
  }

  /// "Add N rows below?" with Cancel / Paste, shown just above [aboveKey]
  /// (the bottom bar), with any keyboard. Timeout counts as Cancel.
  static Future<bool> confirm(
    BuildContext context,
    int rowCount, {
    FocusNode? cancelFocus,
    FocusNode? pasteFocus,
    GlobalKey? aboveKey,
  }) {
    final completer = Completer<bool>();
    final overlay = Overlay.of(context, rootOverlay: true);

    TopSnack.hide();

    double bottom = 100;
    final box = aboveKey?.currentContext?.findRenderObject();
    if (box is RenderBox && box.attached) {
      final y = box.localToGlobal(Offset.zero).dy;
      bottom = MediaQuery.sizeOf(context).height - y + 8;
    }

    late OverlayEntry entry;
    Timer? timer;

    void close(bool value) {
      if (completer.isCompleted) return;
      timer?.cancel();
      entry.remove();
      entry.dispose();
      completer.complete(value);
    }

    entry = OverlayEntry(
      builder:
          (_) => Positioned(
            left: 0,
            right: 0,
            bottom: bottom,
            child: SwipeDismiss(
              onDismiss: () => close(false),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 320),
                  child: Material(
                    color: const Color(0xFF323232),
                    elevation: 4,
                    borderRadius: BorderRadius.circular(10),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 4, 6, 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              'Add $rowCount ${rowCount == 1 ? 'row' : 'rows'} below?',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          TextButton(
                            focusNode: cancelFocus,
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                              minimumSize: const Size(0, 32),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: () => close(false),
                            child: const Text(
                              'Cancel',
                              style: TextStyle(
                                color: Colors.white70,
                                fontSize: 12,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          ElevatedButton(
                            focusNode: pasteFocus,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF8AB8F0),
                              foregroundColor: Colors.black,
                              elevation: 0,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 22,
                                vertical: 10,
                              ),
                              minimumSize: const Size(80, 40),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            onPressed: () => close(true),
                            child: const Text(
                              'Paste',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
    );

    overlay.insert(entry);
    timer = Timer(const Duration(seconds: 8), () => close(false));

    return completer.future;
  }
}
