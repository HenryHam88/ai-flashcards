import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../models.dart';
import '../services/kp_export.dart';
import '../services/llm.dart';
import '../services/pdf_export.dart';
import '../theme/glass.dart';
import 'ai_widgets.dart';
import 'pdf_export_sheet.dart' show confirmMissingGlyphs;
import 'settings_pages.dart' show SettingsGroup, SwitchTile, fmtSize, saveOrShareFile;

/// 导出知识点 PDF：可多选章节、展开勾选单个知识点，也可按类型筛选。
Future<void> showKpExportSheet(BuildContext context,
    {required String projectId, String? preselectChapter, List<KnowledgePoint>? kps}) {
  return showGlassSheet(
    context,
    (ctx, sc) => KpExportSheet(projectId: projectId, preselectChapter: preselectChapter, initial: kps, controller: sc),
    initial: 0.85,
  );
}

class KpExportSheet extends StatefulWidget {
  final String projectId;
  final String? preselectChapter;
  final List<KnowledgePoint>? initial;
  final ScrollController? controller;
  const KpExportSheet({super.key, required this.projectId, this.preselectChapter, this.initial, this.controller});
  @override
  State<KpExportSheet> createState() => _KpExportSheetState();
}

class _KpExportSheetState extends State<KpExportSheet> {
  KpExportSelection? sel;
  final expanded = <String>{};
  bool includeExplanation = true, includeFollowUps = false, generateMissing = false, showPage = true, showType = true;
  bool busy = false;
  String? error, progress;
  double frac = 0;
  final run = AiRun();

  AppState get s => context.read<AppState>();

  @override
  void dispose() {
    run.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final list = widget.initial ?? await s.repo.kps(widget.projectId);
    final next = KpExportSelection(list);
    final ch = widget.preselectChapter;
    if (ch != null && ch.isNotEmpty) {
      next.preselectChapter(ch);
      expanded.add(ch);
    } else {
      next.selectAllVisible();
    }
    if (mounted) setState(() => sel = next);
  }

  Future<void> _go() async {
    final picked = sel?.selected ?? [];
    if (picked.isEmpty) return;
    final s = this.s;
    setState(() => (busy = true, error = null, progress = '准备中…', frac = 0));
    try {
      if (includeExplanation && generateMissing) {
        final missing = [for (final k in picked) if ((await s.repo.explain(k.id))?.firstAnswer.isEmpty != false) k];
        if (missing.isNotEmpty) {
          final r = await s.explainKps(missing, onlyMissing: true, cancel: run.start().cancel, onProgress: (d, t, cur) {
            if (mounted) {
              setState(() {
                progress = t == 0 ? '这些知识点都已经有讲解了' : '正在讲解（$d/$t）${cur.isEmpty ? '' : ' · $cur'}';
                frac = t == 0 ? 1 : d / t;
              });
            }
          });
          run.finish();
          if (r.cancelled) {
            if (mounted) setState(() => (busy = false, progress = null, error = r.summary));
            return;
          }
        }
      }
      if (!mounted) return;
      setState(() => progress = '正在排版…');
      final rows = <KpExportRow>[];
      for (final k in picked) {
        var explanation = includeExplanation ? ((await s.repo.explain(k.id))?.firstAnswer ?? '') : '';
        var follow = <Map<String, String>>[];
        if (includeExplanation) {
          final chat = await s.repo.studyChatForKp(widget.projectId, k.id);
          if (chat != null && chat.messages.isNotEmpty) {
            if (explanation.trim().isEmpty) {
              for (final m in chat.messages) {
                if (m['role'] == 'assistant' && (m['content'] ?? '').trim().isNotEmpty) {
                  explanation = m['content']!;
                  break;
                }
              }
            }
            if (includeFollowUps) follow = kpFollowUps(chat.messages);
          }
        }
        rows.add(KpExportRow(k, explanation: explanation, followUps: follow));
      }
      final opt = KpPdfOptions(includeExplanation: includeExplanation, includeFollowUps: includeFollowUps, showPage: showPage, showType: showType);
      final svc = await s.pdfExporter();
      final project = await s.repo.project(widget.projectId);
      final title = project?.name ?? '知识点';
      if (!mounted) return;
      if (!await confirmMissingGlyphs(context, svc.missingGlyphs(KpPdf.kpTexts(title, rows, opt)))) {
        if (mounted) setState(() => busy = false);
        return;
      }
      final bytes = await svc.knowledgePoints(title, rows, opt);
      final name = '$title-知识点-${PdfExportService.dateLabel(DateTime.now())}.pdf'.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      await s.saveExport(widget.projectId, name, bytes);
      if (!mounted) return;
      final outer = Navigator.of(context).context;
      Navigator.pop(context);
      if (!outer.mounted) return;
      await saveOrShareFile(outer, bytes, name, title: 'PDF 已生成（${fmtSize(bytes.length)}）', mimeType: 'application/pdf');
    } on LlmCancelled {
      run.finish();
      if (mounted) setState(() => (busy = false, progress = null, error = '已停止'));
    } catch (e) {
      run.finish();
      if (mounted) setState(() => (busy = false, error = '导出失败：$e'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final sel = this.sel;
    if (sel == null) {
      return const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()));
    }
    final n = sel.selected.length;
    final grouped = KpExportSelection.group(sel.visible);
    return ListView(controller: widget.controller, padding: const EdgeInsets.fromLTRB(20, 8, 20, 30), children: [
      const Text('导出知识点 PDF', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
      const SizedBox(height: 6),
      Text('已选 $n 个。按章节、小节排版，公式按应用里的样式。', style: TextStyle(color: M.sub, fontSize: 13, height: 1.5)),
      const SizedBox(height: 10),
      Wrap(spacing: 8, runSpacing: 0, children: [
        TextButton(onPressed: busy ? null : () => setState(sel.selectAllVisible), child: const Text('全选')),
        TextButton(onPressed: busy ? null : () => setState(sel.selectNoneVisible), child: const Text('全不选')),
      ]),
      if (sel.types.isNotEmpty) ...[
        Text('按类型筛选', style: TextStyle(color: M.sub, fontSize: 12)),
        const SizedBox(height: 6),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final t in sel.types)
            FilterChip(
              label: Text(t),
              selected: sel.typeFilter.contains(t),
              showCheckmark: true,
              onSelected: busy
                  ? null
                  : (v) => setState(() {
                        if (v) {
                          sel.typeFilter.add(t);
                        } else {
                          sel.typeFilter.remove(t);
                        }
                      }),
            ),
        ]),
        const SizedBox(height: 8),
      ],
      for (final (ch, secs) in grouped)
        _chapter(sel, ch, secs),
      const SizedBox(height: 8),
      SettingsGroup(children: [
        SwitchTile(
            icon: Icons.auto_awesome_outlined,
            title: '包含 AI 讲解',
            subtitle: '只放入已经生成过的讲解',
            value: includeExplanation,
            onChanged: busy ? (_) {} : (v) => setState(() => includeExplanation = v)),
        if (includeExplanation)
          SwitchTile(
              icon: Icons.playlist_add_check_rounded,
              title: '先补生成没有讲解的',
              subtitle: '用「并发数」同时讲解，可随时停止；失败的仍会导出正文',
              value: generateMissing,
              onChanged: busy ? (_) {} : (v) => setState(() => generateMissing = v)),
        if (includeExplanation)
          SwitchTile(
              icon: Icons.forum_outlined,
              title: '包含追问对话',
              subtitle: '把讲解后面的提问和回答也写进 PDF，默认不包含',
              value: includeFollowUps,
              onChanged: busy ? (_) {} : (v) => setState(() => includeFollowUps = v)),
        SwitchTile(
            icon: Icons.pin_outlined,
            title: '显示页码',
            value: showPage,
            onChanged: busy ? (_) {} : (v) => setState(() => showPage = v)),
        SwitchTile(
            icon: Icons.label_outline_rounded,
            title: '显示类型标签',
            value: showType,
            onChanged: busy ? (_) {} : (v) => setState(() => showType = v)),
      ]),
      if (error != null) ...[
        const SizedBox(height: 10),
        Text(error!, style: TextStyle(color: M.roseDark, fontSize: 13)),
      ],
      if (busy) ...[
        const SizedBox(height: 12),
        Text(progress ?? '正在处理…', style: const TextStyle(fontSize: 13)),
        const SizedBox(height: 6),
        LinearProgressIndicator(value: frac <= 0 ? null : frac.clamp(0.0, 1.0), color: M.sage, backgroundColor: M.glass.withValues(alpha: 0.5)),
        if (run.running) ...[
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(onPressed: run.stop, icon: const Icon(Icons.stop_rounded), label: const Text('停止')),
          ),
        ],
      ],
      const SizedBox(height: 14),
      GlassButton(
        label: busy ? '正在生成…' : (n == 0 ? '请先选择知识点' : '生成 PDF'),
        icon: Icons.picture_as_pdf_outlined,
        tint: M.sage,
        expand: true,
        onTap: busy || n == 0 ? null : _go,
      ),
    ]);
  }

  Widget _chapter(KpExportSelection sel, String ch, List<(String, List<KnowledgePoint>)> secs) {
    final open = expanded.contains(ch);
    final all = sel.chapterAll(ch);
    final part = sel.chapterPartial(ch);
    final title = ch.isEmpty ? '未分章' : ch;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Glass(
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
        child: Column(children: [
          Row(children: [
            Checkbox(
              value: all ? true : (part ? null : false),
              tristate: true,
              onChanged: busy ? null : (v) => setState(() => sel.setChapter(ch, v != false)),
            ),
            Expanded(
              child: InkWell(
                onTap: () => setState(() => open ? expanded.remove(ch) : expanded.add(ch)),
                child: Text('$title（${sel.selectedIn(ch)}/${sel.visibleIn(ch)}）', style: const TextStyle(fontWeight: FontWeight.w700)),
              ),
            ),
            IconButton(
              onPressed: () => setState(() => open ? expanded.remove(ch) : expanded.add(ch)),
              icon: Icon(open ? Icons.expand_less_rounded : Icons.expand_more_rounded),
            ),
          ]),
          if (open)
            for (final (sec, kps) in secs) ...[
              if (sec.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 8, 2),
                  child: Align(alignment: Alignment.centerLeft, child: Text(sec, style: TextStyle(color: M.sub, fontSize: 12, fontWeight: FontWeight.w600))),
                ),
              for (final k in kps)
                CheckboxListTile(
                  dense: true,
                  contentPadding: const EdgeInsets.only(left: 8, right: 8),
                  value: sel.selectedIds.contains(k.id),
                  onChanged: busy ? null : (v) => setState(() => sel.setSelected(k.id, v == true)),
                  title: MathText(k.title, style: const TextStyle(fontSize: 14)),
                  subtitle: Text([if (k.type.isNotEmpty) k.type, if (k.page > 0) '第 ${k.page} 页'].join(' · '),
                      style: TextStyle(color: M.sub, fontSize: 11)),
                ),
            ],
        ]),
      ),
    );
  }
}

/// 讲解对话里第一条助手回复之后的追问和回答。
List<Map<String, String>> kpFollowUps(List<Map<String, String>> messages) {
  final i = messages.indexWhere((m) => m['role'] == 'assistant');
  if (i < 0 || i + 1 >= messages.length) return const [];
  return messages.sublist(i + 1);
}
