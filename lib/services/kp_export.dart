import '../models.dart';

/// 导出 / 批量讲解时的勾选状态：按章节分组，可按类型筛选，全选只作用于当前可见项。
class KpExportSelection {
  final List<KnowledgePoint> all;
  final selectedIds = <String>{};
  /// 为空表示不按类型筛选；否则只显示这些类型。
  final typeFilter = <String>{};

  KpExportSelection(List<KnowledgePoint> kps) : all = List.of(kps) {
    // 章节保持传入时的先后（通常是书中顺序），同一章内按小节、页码排。
    final chapOrder = <String, int>{};
    for (final k in all) {
      chapOrder.putIfAbsent(k.chapter, () => chapOrder.length);
    }
    all.sort((a, b) {
      final c = chapOrder[a.chapter]!.compareTo(chapOrder[b.chapter]!);
      if (c != 0) return c;
      final s = a.section.compareTo(b.section);
      if (s != 0) return s;
      final p = a.page.compareTo(b.page);
      return p != 0 ? p : a.id.compareTo(b.id);
    });
  }

  /// 从某一章打开时，预先勾选这一章的全部知识点。
  void preselectChapter(String chapter) {
    selectedIds
      ..clear()
      ..addAll(all.where((k) => k.chapter == chapter).map((k) => k.id));
  }

  void selectAllVisible() => selectedIds.addAll(visible.map((k) => k.id));
  void selectNoneVisible() {
    final ids = visible.map((k) => k.id).toSet();
    selectedIds.removeWhere(ids.contains);
  }

  void toggle(String id) {
    if (!selectedIds.add(id)) selectedIds.remove(id);
  }

  void setSelected(String id, bool on) => on ? selectedIds.add(id) : selectedIds.remove(id);

  void setChapter(String chapter, bool on) {
    for (final k in visible.where((k) => k.chapter == chapter)) {
      setSelected(k.id, on);
    }
  }

  /// 出现过的类型，按常见顺序再按名称。
  List<String> get types {
    const order = ['定义', '定理', '公式', '方法', '例题', '易错点'];
    final seen = <String>{for (final k in all) if (k.type.isNotEmpty) k.type};
    return [
      for (final t in order) if (seen.remove(t)) t,
      ...seen.toList()..sort(),
    ];
  }

  /// 章节名（按首次出现顺序）。
  List<String> get chapters {
    final out = <String>[];
    for (final k in all) {
      if (!out.contains(k.chapter)) out.add(k.chapter);
    }
    return out;
  }

  List<KnowledgePoint> get visible => [
        for (final k in all)
          if (typeFilter.isEmpty || typeFilter.contains(k.type)) k
      ];

  List<KnowledgePoint> get selected => [for (final k in visible) if (selectedIds.contains(k.id)) k];

  int selectedIn(String chapter) => visible.where((k) => k.chapter == chapter && selectedIds.contains(k.id)).length;
  int visibleIn(String chapter) => visible.where((k) => k.chapter == chapter).length;
  bool chapterAll(String chapter) {
    final n = visibleIn(chapter);
    return n > 0 && selectedIn(chapter) == n;
  }

  bool chapterPartial(String chapter) {
    final n = selectedIn(chapter);
    return n > 0 && n < visibleIn(chapter);
  }

  /// 按章节再按小节分组（小节为空的归入该章直接列表）。
  static List<(String chapter, List<(String section, List<KnowledgePoint> kps)>)> group(List<KnowledgePoint> kps) {
    final chapters = <String>[];
    final byChap = <String, List<KnowledgePoint>>{};
    for (final k in kps) {
      if (!byChap.containsKey(k.chapter)) {
        chapters.add(k.chapter);
        byChap[k.chapter] = [];
      }
      byChap[k.chapter]!.add(k);
    }
    return [
      for (final ch in chapters)
        (
          ch,
          () {
            final secs = <String>[];
            final bySec = <String, List<KnowledgePoint>>{};
            for (final k in byChap[ch]!) {
              if (!bySec.containsKey(k.section)) {
                secs.add(k.section);
                bySec[k.section] = [];
              }
              bySec[k.section]!.add(k);
            }
            return [for (final s in secs) (s, bySec[s]!)];
          }()
        ),
    ];
  }
}
