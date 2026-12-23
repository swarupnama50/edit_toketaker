import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Stores, loads, saves and expires manual and auto drafts.
class DraftManager {
  static const String _draftsKey = 'token_taker_drafts';
  static const String _autoKey = 'token_taker_auto_drafts';

  List<Map<String, dynamic>> drafts = []; // manual
  List<Map<String, dynamic>> autoDrafts = [];
  String? activeDraftId;

  // ================= LOAD / PERSIST =================

  Future<void> persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_draftsKey, jsonEncode(drafts));
    await prefs.setString(_autoKey, jsonEncode(autoDrafts));
  }

  static List<Map<String, dynamic>> _decode(String? saved) {
    if (saved == null || saved.isEmpty) return [];
    try {
      return (jsonDecode(saved) as List<dynamic>)
          .map((item) => Map<String, dynamic>.from(item as Map))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    drafts = _decode(prefs.getString(_draftsKey));
    autoDrafts = _decode(prefs.getString(_autoKey));
    await deleteExpired();
  }

  // ================= EXPIRY =================

  /// Deletes drafts last saved before today. True if anything was deleted.
  Future<bool> deleteExpired() async {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day).millisecondsSinceEpoch;

    bool expired(Map<String, dynamic> d) =>
        (d['updatedAt'] as int? ?? d['createdAt'] as int? ?? 0) < start;

    final before = drafts.length + autoDrafts.length;
    drafts.removeWhere(expired);
    autoDrafts.removeWhere(expired);
    if (drafts.length + autoDrafts.length == before) return false;

    if (!drafts.any((d) => d['id'] == activeDraftId)) activeDraftId = null;

    await persist();
    return true;
  }

  // ================= SAVE / DELETE =================

  /// Manual: creates or updates the active draft.
  Future<void> save({
    required String name,
    required bool isTRMode,
    required List<Map<String, String>> rows,
  }) async {
    final id =
        activeDraftId ?? DateTime.now().microsecondsSinceEpoch.toString();
    final now = DateTime.now().millisecondsSinceEpoch;
    final index = drafts.indexWhere((d) => d['id'] == id);

    final snapshot = <String, dynamic>{
      'id': id,
      'name': name,
      'isTRMode': isTRMode,
      'rows': rows,
      'createdAt': index >= 0 ? drafts[index]['createdAt'] ?? now : now,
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

  /// Auto: one new entry for every saved image.
  Future<void> addAuto({
    required String name,
    required bool isTRMode,
    required List<Map<String, String>> rows,
  }) async {
    final now = DateTime.now();
    autoDrafts.add({
      'id': 'auto_${now.microsecondsSinceEpoch}',
      'auto': true,
      'name': name,
      'isTRMode': isTRMode,
      'rows': rows,
      'createdAt': now.millisecondsSinceEpoch,
      'updatedAt': now.millisecondsSinceEpoch,
    });
    await persist();
  }

  Future<void> deleteByIds(Set<String> ids) async {
    drafts.removeWhere((d) => ids.contains(d['id']));
    autoDrafts.removeWhere((d) => ids.contains(d['id']));
    if (ids.contains(activeDraftId)) activeDraftId = null;
    await persist();
  }

  // ================= TITLE =================

  static String titleOf(Map<String, dynamic> draft) {
    final name = (draft['name'] as String? ?? '').trim();
    if (name.isNotEmpty) return name;

    final isTR = draft['isTRMode'] as bool? ?? false;

    for (final item in draft['rows'] as List<dynamic>? ?? []) {
      final row = Map<String, dynamic>.from(item as Map);
      final num = (row['num'] as String? ?? '').trim();
      final fr = (row['fr'] as String? ?? '').trim();
      final sr = (row['sr'] as String? ?? '').trim();

      final parts = <String>[
        if (num.isNotEmpty) num,
        if (fr.isNotEmpty) 'FR ₹$fr',
        if (sr.isNotEmpty) '${isTR ? 'TR' : 'SR'} ₹$sr',
      ];
      if (parts.isNotEmpty) return parts.join(' · ');
    }

    return 'Untitled token';
  }
}

/// Full screen Drafts with Manual and Auto tabs.
class DraftsDialog {
  static Future<void> show(
    BuildContext context, {
    required DraftManager manager,
    required Future<void> Function(Map<String, dynamic> draft) onOpen,
    VoidCallback? onChanged,
  }) async {
    final picked = await Navigator.push<Map<String, dynamic>>(
      context,
      MaterialPageRoute(
        builder:
            (_) => DefaultTabController(
              length: 2,
              child: Scaffold(
                appBar: AppBar(
                  title: const Text('Drafts'),
                  bottom: const TabBar(
                    tabs: [Tab(text: 'Manual'), Tab(text: 'Auto')],
                  ),
                ),
                body: TabBarView(
                  children: [
                    _DraftList(
                      manager: manager,
                      auto: false,
                      onChanged: onChanged,
                    ),
                    _DraftList(
                      manager: manager,
                      auto: true,
                      onChanged: onChanged,
                    ),
                  ],
                ),
              ),
            ),
      ),
    );

    if (picked != null) await onOpen(picked);
  }
}

class _DraftList extends StatefulWidget {
  final DraftManager manager;
  final bool auto;
  final VoidCallback? onChanged;

  const _DraftList({required this.manager, required this.auto, this.onChanged});

  @override
  State<_DraftList> createState() => _DraftListState();
}

class _DraftListState extends State<_DraftList> {
  final Set<String> _selected = {};

  void _toggle(String id) {
    setState(() {
      if (!_selected.remove(id)) _selected.add(id);
    });
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (c) => AlertDialog(
            title: const Text('Delete drafts?'),
            content: Text(
              'Delete ${_selected.length} selected? This cannot be undone.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: const Text('Cancel'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(c, true),
                style: TextButton.styleFrom(foregroundColor: Colors.red),
                child: const Text('Delete'),
              ),
            ],
          ),
    );
    if (confirmed != true) return;

    await widget.manager.deleteByIds(Set<String>.from(_selected));
    if (!mounted) return;
    setState(_selected.clear);
    widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    final list = List<Map<String, dynamic>>.from(
      widget.auto ? widget.manager.autoDrafts : widget.manager.drafts,
    )..sort(
      (a, b) =>
          (b['createdAt'] as int? ?? 0).compareTo(a['createdAt'] as int? ?? 0),
    );

    if (list.isEmpty) {
      return Center(
        child: Text(widget.auto ? 'No auto drafts yet' : 'No drafts saved yet'),
      );
    }

    String two(int n) => n.toString().padLeft(2, '0');

    return Column(
      children: [
        Expanded(
          child: ListView.separated(
            itemCount: list.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, index) {
              final draft = list[index];
              final id = draft['id'] as String;
              final rows = draft['rows'] as List<dynamic>? ?? [];
              final selected = _selected.contains(id);
              final d = DateTime.fromMillisecondsSinceEpoch(
                draft['updatedAt'] as int? ?? 0,
              );

              return ListTile(
                selected: selected,
                leading: Icon(
                  selected ? Icons.check_circle : Icons.description_outlined,
                ),
                title: Text(
                  DraftManager.titleOf(draft),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  '${rows.length} entries • '
                  '${draft['isTRMode'] == true ? 'TR' : 'FR, SR'} • '
                  '${two(d.day)}/${two(d.month)}/${d.year} '
                  '${two(d.hour)}:${two(d.minute)}',
                ),
                onLongPress: () => _toggle(id),
                onTap: () {
                  if (_selected.isNotEmpty) {
                    _toggle(id);
                  } else {
                    Navigator.pop(context, draft);
                  }
                },
              );
            },
          ),
        ),
        if (_selected.isNotEmpty)
          SafeArea(
            top: false,
            child: TextButton.icon(
              onPressed: _delete,
              icon: const Icon(Icons.delete_outline),
              label: Text('Delete (${_selected.length})'),
              style: TextButton.styleFrom(foregroundColor: Colors.red),
            ),
          ),
      ],
    );
  }
}
