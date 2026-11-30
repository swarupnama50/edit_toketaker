import 'dart:async';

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

  /// Turns pasted text into rows of {'num', 'fr', 'sr'}.
  /// In TR mode the amount is always put in 'sr' (the TR box).
  static List<Map<String, String>> parse(
    String rawText, {
    required bool isTRMode,
    int maxRows = 200,
  }) {
    final text = rawText.replaceAll(_whatsappHeader, '\n');
    if (text.trim().isEmpty) return [];

    final parsedRows = <Map<String, String>>[];

    for (final line in text.split(RegExp(r'\r?\n'))) {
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

      for (int i = next; i < tokens.length; i++) {
        final t = tokens[i];

        if (_digitsOnly.hasMatch(t)) {
          if (_validAmount(t)) {
            if (pendingLabel == 'FR') {
              frLabel = t;
            } else if (pendingLabel == 'SR') {
              srLabel = t;
            } else if (pendingLabel == 'TR') {
              trLabel = t;
            } else {
              unlabelled.add(t);
            }
          }
          pendingLabel = null;
        } else {
          // Words are ignored, except FR / SR / TR labels.
          pendingLabel = (t == 'FR' || t == 'SR' || t == 'TR') ? t : null;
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
        if (fr.isEmpty && rest.isNotEmpty) fr = rest.removeAt(0);
        if (sr.isEmpty && rest.isNotEmpty) sr = rest.removeAt(0);
      }

      parsedRows.add({'num': num, 'fr': fr, 'sr': sr});

      if (parsedRows.length >= maxRows) break;
    }

    return parsedRows;
  }

  /// Snackbar "Add N rows below?" with Cancel / Paste.
  /// Timeout or being replaced by another snackbar counts as Cancel.
  static Future<bool> confirm(
    BuildContext context,
    int rowCount, {
    FocusNode? cancelFocus,
    FocusNode? pasteFocus,
  }) {
    final completer = Completer<bool>();
    final messenger = ScaffoldMessenger.of(context);

    messenger.hideCurrentSnackBar();

    final controller = messenger.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 8),
        behavior: SnackBarBehavior.floating,
        // Bigger side margins = narrower snackbar.
        margin: const EdgeInsets.fromLTRB(40, 0, 40, 100),
        padding: const EdgeInsets.fromLTRB(14, 4, 6, 4),
        content: Row(
          children: [
            Expanded(
              child: Text(
                'Add $rowCount ${rowCount == 1 ? 'row' : 'rows'} below?',
                style: const TextStyle(fontSize: 13),
              ),
            ),
            TextButton(
              focusNode: cancelFocus,
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () {
                if (!completer.isCompleted) completer.complete(false);
                messenger.hideCurrentSnackBar();
              },
              child: const Text(
                'Cancel',
                style: TextStyle(color: Colors.white70, fontSize: 12),
              ),
            ),
            const SizedBox(width: 4),
            // Paste button: bigger and filled, so it stands out.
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
              onPressed: () {
                if (!completer.isCompleted) completer.complete(true);
                messenger.hideCurrentSnackBar();
              },
              child: const Text(
                'Paste',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
      ),
    );

    controller.closed.then((_) {
      if (!completer.isCompleted) completer.complete(false);
    });

    return completer.future;
  }
}
