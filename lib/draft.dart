import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Stores, loads, saves and expires drafts.
/// Holds no UI and no text controllers, so it can be used from any screen.
class DraftManager {
  static const String _draftsKey = 'token_taker_drafts';

  List<Map<String, dynamic>> drafts = [];
  String? activeDraftId;

  // ================= LOAD / PERSIST =================

  Future<void> persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_draftsKey, jsonEncode(drafts));
  }

  /// Loads drafts from storage, then deletes expired ones.
  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_draftsKey);

    if (saved == null || saved.isEmpty) return;

    try {
      final decoded = jsonDecode(saved) as List<dynamic>;

      drafts =
          decoded
              .map((item) => Map<String, dynamic>.from(item as Map))
              .toList();

      await deleteExpired();
    } catch (_) {
      // Ignore invalid draft data rather than crashing the app.
    }
  }

  // ================= EXPIRY =================

  /// Permanently deletes drafts last saved before today (12:00 AM).
  /// Returns true if anything was deleted.
  Future<bool> deleteExpired() async {
    final now = DateTime.now();
    final startOfToday =
        DateTime(now.year, now.month, now.day).millisecondsSinceEpoch;

    final before = drafts.length;

    drafts.removeWhere((draft) {
      final savedAt =
          draft['updatedAt'] as int? ?? draft['createdAt'] as int? ?? 0;
      return savedAt < startOfToday;
    });

    if (drafts.length == before) return false;

    // If the open draft was deleted, the screen becomes a new unsaved token.
    if (activeDraftId != null &&
        !drafts.any((draft) => draft['id'] == activeDraftId)) {
      activeDraftId = null;
    }

    await persist();
    return true;
  }

  // ================= SAVE / DELETE =================

  /// Creates or updates the active draft from the current screen data.
  Future<void> save({
    required String name,
    required bool isTRMode,
    required List<Map<String, String>> rows,
  }) async {
    final id =
        activeDraftId ?? DateTime.now().microsecondsSinceEpoch.toString();

    final now = DateTime.now().millisecondsSinceEpoch;
    final index = drafts.indexWhere((draft) => draft['id'] == id);

    final createdAt =
        index >= 0
            ? (drafts[index]['createdAt'] as int? ??
                drafts[index]['updatedAt'] as int? ??
                now)
            : now;

    final snapshot = <String, dynamic>{
      'id': id,
      'name': name,
      'isTRMode': isTRMode,
      'rows': rows,
      'createdAt': createdAt,
      'updatedAt': now,
    };

    if (index >= 0) {
      drafts[index] = snapshot;
    } else {
      drafts.add(snapshot);
    }

    activeDraftId = id;

    await persist();
  }

  Future<void> deleteByIds(Set<String> ids) async {
    drafts.removeWhere((draft) => ids.contains(draft['id']));

    if (activeDraftId != null && ids.contains(activeDraftId)) {
      activeDraftId = null;
    }

    await persist();
  }

  // ================= TITLE =================

  static String titleOf(Map<String, dynamic> draft) {
    final name = (draft['name'] as String? ?? '').trim();

    // If a name exists, always show only the name.
    if (name.isNotEmpty) return name;

    // Otherwise, show the first filled row's number and amounts.
    final rows = draft['rows'] as List<dynamic>? ?? [];
    final isTR = draft['isTRMode'] as bool? ?? false;

    for (final item in rows) {
      final row = Map<String, dynamic>.from(item as Map);

      final num = (row['num'] as String? ?? '').trim();
      final fr = (row['fr'] as String? ?? '').trim();
      final sr = (row['sr'] as String? ?? '').trim();

      if (num.isEmpty && fr.isEmpty && sr.isEmpty) continue;

      final parts = <String>[];

      if (num.isNotEmpty) parts.add(num);
      if (fr.isNotEmpty) parts.add('FR ₹$fr');
      if (sr.isNotEmpty) parts.add('${isTR ? 'TR' : 'SR'} ₹$sr');

      return parts.join(' · ');
    }

    return 'Untitled token';
  }
}

/// The Drafts dialog (list, open on tap, long-press to select and delete).
class DraftsDialog {
  static Future<void> show(
    BuildContext context, {
    required DraftManager manager,
    required Future<void> Function(Map<String, dynamic> draft) onOpen,
    VoidCallback? onChanged,
  }) async {
    final Set<String> selectedDraftIds = {};

    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final sortedDrafts = List<Map<String, dynamic>>.from(manager.drafts)
              ..sort((a, b) {
                final aTime =
                    a['createdAt'] as int? ?? a['updatedAt'] as int? ?? 0;
                final bTime =
                    b['createdAt'] as int? ?? b['updatedAt'] as int? ?? 0;

                // Newest first; oldest remains at the bottom.
                return bTime.compareTo(aTime);
              });

            final isSelecting = selectedDraftIds.isNotEmpty;

            return AlertDialog(
              title: Row(
                children: [
                  const Icon(Icons.drafts_outlined),
                  const SizedBox(width: 8),
                  const Expanded(child: Text('Drafts')),
                  Text(
                    '${sortedDrafts.length}',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ],
              ),
              content: SizedBox(
                width: double.maxFinite,
                child:
                    sortedDrafts.isEmpty
                        ? const Padding(
                          padding: EdgeInsets.symmetric(vertical: 24),
                          child: Center(child: Text('No drafts saved yet')),
                        )
                        : ListView.separated(
                          shrinkWrap: true,
                          itemCount: sortedDrafts.length,
                          separatorBuilder: (_, _) => const Divider(height: 1),
                          itemBuilder: (context, index) {
                            final draft = sortedDrafts[index];
                            final id = draft['id'] as String;
                            final rows = draft['rows'] as List<dynamic>? ?? [];
                            final selected = selectedDraftIds.contains(id);

                            final date = DateTime.fromMillisecondsSinceEpoch(
                              draft['updatedAt'] as int? ?? 0,
                            );

                            final dateText =
                                '${date.day.toString().padLeft(2, '0')}/'
                                '${date.month.toString().padLeft(2, '0')}/'
                                '${date.year} '
                                '${date.hour.toString().padLeft(2, '0')}:'
                                '${date.minute.toString().padLeft(2, '0')}';

                            void toggle() {
                              setDialogState(() {
                                if (selected) {
                                  selectedDraftIds.remove(id);
                                } else {
                                  selectedDraftIds.add(id);
                                }
                              });
                            }

                            return ListTile(
                              selected: selected,
                              leading: Icon(
                                selected
                                    ? Icons.check_circle
                                    : Icons.description_outlined,
                                color: selected ? Colors.blue : null,
                              ),
                              title: Text(
                                DraftManager.titleOf(draft),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                '${rows.length} entries • $dateText',
                              ),
                              onLongPress: toggle,
                              onTap: () async {
                                if (isSelecting) {
                                  toggle();
                                  return;
                                }

                                Navigator.pop(dialogContext);
                                await onOpen(draft);
                              },
                            );
                          },
                        ),
              ),
              actions: [
                if (isSelecting)
                  TextButton.icon(
                    onPressed: () async {
                      final count = selectedDraftIds.length;

                      final confirmed = await showDialog<bool>(
                        context: dialogContext,
                        builder:
                            (confirmContext) => AlertDialog(
                              title: const Text('Delete drafts?'),
                              content: Text(
                                'Delete $count selected '
                                '${count == 1 ? 'draft' : 'drafts'}? '
                                'This cannot be undone.',
                              ),
                              actions: [
                                TextButton(
                                  onPressed:
                                      () =>
                                          Navigator.pop(confirmContext, false),
                                  child: const Text('Cancel'),
                                ),
                                TextButton(
                                  onPressed:
                                      () => Navigator.pop(confirmContext, true),
                                  style: TextButton.styleFrom(
                                    foregroundColor: Colors.red,
                                  ),
                                  child: const Text('Delete'),
                                ),
                              ],
                            ),
                      );

                      if (confirmed != true) return;

                      await manager.deleteByIds(
                        Set<String>.from(selectedDraftIds),
                      );

                      if (!dialogContext.mounted) return;

                      selectedDraftIds.clear();
                      setDialogState(() {});
                      onChanged?.call();
                    },
                    icon: const Icon(Icons.delete_outline),
                    label: Text('Delete (${selectedDraftIds.length})'),
                    style: TextButton.styleFrom(foregroundColor: Colors.red),
                  ),
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Close'),
                ),
              ],
            );
          },
        );
      },
    );
  }
}
