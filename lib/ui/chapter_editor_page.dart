import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../models.dart';
import '../services/chapters.dart';
import '../theme/glass.dart';
import '../help/help_articles.dart' show HelpIds;
import 'chapter_reparse.dart';
import 'chapter_view_page.dart';
import 'help_page.dart' show HelpButton;
import 'home_page.dart' show promptText;
import 'kp_export_sheet.dart';

/// 编辑一份资料的章节：重命名、新增、删除、与下一章合并、按页拆分、调整起始页；
/// 也可以按页数自动切分、让 AI 重新分章或恢复自动识别。保存后用于生成范围和出处显示。
class ChapterEditorPage extends StatefulWidget {
  final PdfDoc doc;
  const ChapterEditorPage({super.key, required this.doc});
  @override
  State<ChapterEditorPage> createState() => _ChapterEditorPageState();
}

class _ChapterEditorPageState extends State<ChapterEditorPage> {
  List<ChapterRange> list = [];
  String source = 'manual';
  int total = 1;
  bool loading = true, dirty = false, busy = false;

  AppState get s => context.read<AppState>();
  PdfDoc get doc => widget.doc;
  String get unit => doc.isSectioned ? '节' : '页';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final pages = await s.repo.pages(doc.projectId, docId: doc.id);
    total = [1, doc.pageCount, if (pages.isNotEmpty) pages.last.page].reduce((a, b) => a > b ? a : b);
    var plan = await s.repo.chapterPlan(doc.id);
    // 旧版本解析的资料还没有方案：先用不花钱的自动识别生成一个
    plan ??= await s.chapterService.autoPlan(doc, allowAi: false);
    if (!mounted) return;
    setState(() {
      list = plan!.chapters;
      source = plan.source;
      loading = false;
    });
  }

  void _set(List<ChapterRange> l, {String src = 'manual'}) => setState(() {
        list = l;
        source = src;
        dirty = true;
      });

  Future<int?> _askPage(String title, {int? initial, String hint = ''}) async {
    final v = await promptText(context, title, initial: initial?.toString() ?? '', hint: hint);
    final n = int.tryParse(v?.trim() ?? '');
    if (v != null && n == null && mounted) toast(context, '请输入数字');
    return n;
  }

  /// 只读查看这一章解析出的文字。点「用这章出题」时：章节已保存则带着选项返回项目页，未保存先提示保存。
  Future<void> _view(int i) async {
    final r = await Navigator.push<GenOptions>(
        context, MaterialPageRoute(builder: (_) => ChapterViewPage(doc: doc, initialIndex: i, chapters: list)));
    if (r == null || !mounted) return;
    if (dirty) {
      toast(context, '章节有未保存的修改，请先保存再出题');
      return;
    }
    Navigator.pop(context, r);
  }

  /// 重新解析 / 恢复上次解析 / 知识点：都按已保存的分章进行，有未保存的修改时先提示保存。
  Future<void> _chapterAction(String v, int i) async {
    if (dirty) {
      toast(context, '章节有未保存的修改，请先保存');
      return;
    }
    final r = list[i];
    switch (v) {
      case 'reparse':
        await startChapterReparse(context, doc, r, onRedetect: _auto);
      case 'undo':
        await undoChapterReparse(context, doc, r);
      case 'kps':
        await showChapterKps(context, doc, r);
      case 'reanalyze':
        await showChapterKps(context, doc, r, reanalyze: true);
      case 'export_kps':
        await showKpExportSheet(context, projectId: doc.projectId, preselectChapter: r.title);
    }
  }

  Future<void> _rename(int i) async {
    final t = await promptText(context, '重命名章节', initial: list[i].title);
    if (t != null && t.trim().isNotEmpty) _set(renameChapter(list, i, t));
  }

  Future<void> _split(int i) async {
    final c = list[i];
    if (c.end <= c.start) return toast(context, '这一章只有 1 $unit，无法拆分');
    final p = await _askPage('从第几$unit开始拆出新章节？', hint: '${c.start + 1}–${c.end}');
    if (p == null) return;
    if (p <= c.start || p > c.end) return mounted ? toast(context, '请输入 ${c.start + 1}–${c.end} 之间的$unit码') : null;
    final t = mounted ? await promptText(context, '新章节名称', hint: '例如：第三章 随机变量') : null;
    _set(splitChapter(list, i, p, t ?? ''));
  }

  Future<void> _start(int i) async {
    final lo = list[i - 1].start + 1, hi = list[i].end;
    final p = await _askPage('「${list[i].title}」从第几$unit开始？', initial: list[i].start, hint: '$lo–$hi');
    if (p == null) return;
    if (p < lo || p > hi) return mounted ? toast(context, '请输入 $lo–$hi 之间的$unit码') : null;
    _set(setChapterStart(list, i, p));
  }

  Future<void> _add() async {
    final p = await _askPage('新章节从第几$unit开始？', hint: '1–$total');
    if (p == null) return;
    if (p < 1 || p > total) return mounted ? toast(context, '请输入 1–$total 之间的$unit码') : null;
    final t = mounted ? await promptText(context, '新章节名称') : null;
    if (t == null || t.trim().isEmpty) return;
    _set(addChapter(list, p, t));
  }

  Future<void> _fixed() async {
    final n = await _askPage('每几$unit切成一章？', initial: defaultEvery(total, word: doc.isSectioned));
    if (n == null || n < 1) return;
    _set(fixedRanges(total, n, word: doc.isSectioned), src: 'fixed');
  }

  Future<void> _ai() async {
    setState(() => busy = true);
    try {
      final pages = await s.repo.pages(doc.projectId, docId: doc.id);
      final r = await s.chapterService.aiRanges(doc, pages);
      if (!mounted) return;
      if (r.isEmpty) {
        toast(context, 'AI 分章失败（可能未配置出题模型密钥），已保留当前章节');
      } else {
        _set(r, src: 'ai');
        toast(context, 'AI 分为 ${r.length} 章，确认后点「保存」');
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _auto() async {
    final plan = await s.chapterService.autoPlan(doc, allowAi: false, keepManual: false);
    if (!mounted) return;
    _set(plan.chapters, src: plan.source);
    toast(context, '已按「${chapterSourceNames[plan.source]}」重新识别为 ${plan.chapters.length} 章');
  }

  Future<void> _save() async {
    if (!validRanges(list, total)) return toast(context, '章节范围有误，请检查');
    setState(() => busy = true);
    await s.chapterService.apply(doc, ChapterPlan(docId: doc.id, projectId: doc.projectId, source: source, chapters: list));
    s.changed();
    if (!mounted) return;
    setState(() => (busy = false, dirty = false));
    toast(context, '已保存，生成范围和卡片出处已按新章节更新');
    Navigator.pop(context, true);
  }

  Future<bool> _confirmLeave() async {
    if (!dirty) return true;
    final r = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: M.sheet,
        title: const Text('放弃修改？'),
        content: const Text('章节的修改还没有保存。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('继续编辑')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('放弃')),
        ],
      ),
    );
    return r == true;
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await _confirmLeave() && context.mounted) Navigator.pop(context);
      },
      child: GlassScaffold(
        title: '编辑章节',
        actions: [
          const HelpButton(HelpIds.chapters),
          TextButton(
            onPressed: busy || loading ? null : _save,
            child: Text('保存', style: TextStyle(fontWeight: FontWeight.w700, color: dirty ? M.sageDark : M.sub)),
          ),
        ],
        body: loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 40), children: [
                Glass(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Icon(doc.isWord ? Icons.description_outlined : doc.isText ? Icons.article_outlined : Icons.picture_as_pdf_outlined,
                          size: 20, color: doc.isWord ? M.wordBlue : doc.isText ? M.sageDark : M.roseDark),
                      const SizedBox(width: 8),
                      Expanded(
                          child: Text(doc.name,
                              maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700))),
                    ]),
                    const SizedBox(height: 6),
                    Text('共 $total $unit · ${list.length} 章 · 来源：${chapterSourceNames[source] ?? source}${dirty ? '（未保存）' : ''}',
                        style: TextStyle(color: M.sub, fontSize: 12)),
                    const SizedBox(height: 10),
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      _chip(Icons.add, '新增章节', _add),
                      _chip(Icons.view_agenda_outlined, '按$unit数切分', _fixed),
                      _chip(Icons.auto_awesome_outlined, '让 AI 重新分章', _ai),
                      _chip(Icons.restart_alt_rounded, '恢复自动识别', _auto),
                    ]),
                    if (busy) ...[
                      const SizedBox(height: 10),
                      LinearProgressIndicator(minHeight: 3, color: M.sage, backgroundColor: M.glass.withValues(alpha: 0.5)),
                    ],
                  ]),
                ),
                const SizedBox(height: 6),
                Padding(
                  padding: EdgeInsets.fromLTRB(4, 6, 4, 8),
                  child: Text('点章节可重命名，点眼睛图标查看解析出的内容；右侧菜单可拆分、合并、调整起始页或删除。',
                      style: TextStyle(color: M.sub, fontSize: 12)),
                ),
                for (var i = 0; i < list.length; i++) _tile(i),
              ]),
      ),
    );
  }

  Widget _chip(IconData icon, String label, VoidCallback onTap) => ActionChip(
        avatar: Icon(icon, size: 16, color: M.sageDark),
        label: Text(label),
        onPressed: busy ? null : onTap,
      );

  Widget _tile(int i) {
    final c = list[i];
    final pages = c.end - c.start + 1;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Glass(
        onTap: () => _rename(i),
        padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
        child: Row(children: [
          Container(
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: M.sage.withValues(alpha: 0.18), shape: BoxShape.circle),
            child: Text('${i + 1}', style: TextStyle(color: M.sageDark, fontWeight: FontWeight.w700, fontSize: 13)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(c.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              Text('第 ${c.start}–${c.end} $unit · 共 $pages $unit', style: TextStyle(color: M.sub, fontSize: 12)),
            ]),
          ),
          IconButton(
            tooltip: '查看内容',
            icon: Icon(Icons.visibility_outlined, color: M.sub, size: 22),
            onPressed: () => _view(i),
          ),
          PopupMenuButton<String>(
            icon: Icon(Icons.more_vert_rounded, color: M.sub),
            onSelected: (v) {
              switch (v) {
                case 'view':
                  _view(i);
                case 'rename':
                  _rename(i);
                case 'split':
                  _split(i);
                case 'start':
                  _start(i);
                case 'merge':
                  _set(mergeWithNext(list, i));
                case 'delete':
                  _set(deleteChapter(list, i));
                case 'reparse' || 'undo' || 'kps' || 'reanalyze':
                  _chapterAction(v, i);
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'view', child: Text('查看内容')),
              const PopupMenuItem(value: 'rename', child: Text('重命名')),
              if (c.end > c.start) PopupMenuItem(value: 'split', child: Text('在某一$unit拆分')),
              if (i > 0) const PopupMenuItem(value: 'start', child: Text('调整起始页')),
              if (i < list.length - 1) const PopupMenuItem(value: 'merge', child: Text('与下一章合并')),
              if (list.length > 1) const PopupMenuItem(value: 'delete', child: Text('删除（并入相邻章节）')),
              const PopupMenuDivider(),
              const PopupMenuItem(value: 'reparse', child: Text('重新解析这一章')),
              const PopupMenuItem(value: 'undo', child: Text('恢复上次解析')),
              const PopupMenuItem(value: 'kps', child: Text('查看知识点')),
              const PopupMenuItem(value: 'reanalyze', child: Text('重新分析知识点')),
              const PopupMenuItem(value: 'export_kps', child: Text('导出 PDF')),
            ],
          ),
        ]),
      ),
    );
  }
}
