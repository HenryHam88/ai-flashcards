import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../models.dart';
import '../services/llm.dart';
import '../theme/glass.dart';
import 'ai_widgets.dart';
import 'explain_sheet.dart' show showSourceSheet;
import 'notes_page.dart' show openNoteFor;

/// 知识点详情：完整内容 + 「AI 讲解」（有缓存直接显示）。
class KpExplainPage extends StatefulWidget {
  final KnowledgePoint kp;
  const KpExplainPage({super.key, required this.kp});
  @override
  State<KpExplainPage> createState() => _KpExplainPageState();
}

class _KpExplainPageState extends State<KpExplainPage> {
  ExplainCache? cache;
  String? error;
  bool loading = true;
  final run = AiRun();

  KnowledgePoint get kp => widget.kp;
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
    final c = await s.repo.explain(kp.id);
    if (mounted) {
      setState(() {
        cache = (c != null && c.messages.isNotEmpty) ? c : null;
        loading = false;
      });
    }
  }

  Future<void> _generate({bool force = false}) async {
    setState(() {
      error = null;
      if (force) cache = null;
    });
    try {
      final c = await s.explainKp(kp, io: run.start(), force: force);
      if (mounted) setState(() => cache = c);
    } on LlmCancelled {
      if (mounted) toast(context, '已停止');
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
    run.finish();
  }

  Future<void> _saveNote() async {
    final text = cache?.firstAnswer ?? '';
    if (text.trim().isEmpty) return;
    await openNoteFor(context, projectId: kp.projectId, kpId: kp.id, title: kp.title, chapter: kp.chapter, ai: text);
  }

  @override
  Widget build(BuildContext context) {
    final meta = [
      if (kp.type.isNotEmpty) kp.type,
      if (kp.chapter.isNotEmpty) kp.chapter,
      if (kp.section.isNotEmpty) kp.section,
      if (kp.page > 0) '第 ${kp.page} 页',
    ].join(' · ');
    return GlassScaffold(
      title: '知识点',
      body: ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 32), children: [
        MathText(kp.title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700, height: 1.4)),
        if (meta.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(meta, style: TextStyle(color: M.sub, fontSize: 13)),
        ],
        if (kp.content.isNotEmpty) ...[
          const SizedBox(height: 14),
          Glass(child: MathText(kp.content, style: const TextStyle(fontSize: 15, height: 1.6))),
        ],
        if (kp.docId.isNotEmpty && kp.page > 0) ...[
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: GlassButton(
              label: '查看原文',
              icon: Icons.menu_book_outlined,
              onTap: () => showSourceSheet(context, docId: kp.docId, page: kp.page, chapter: kp.chapter, section: kp.section),
            ),
          ),
        ],
        const SizedBox(height: 20),
        Row(children: [
          const Expanded(child: Text('AI 讲解', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
          if (cache != null && !run.running)
            TextButton.icon(
              onPressed: () => _generate(force: true),
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('重新生成'),
              style: TextButton.styleFrom(foregroundColor: M.sageDark),
            ),
        ]),
        const SizedBox(height: 8),
        if (loading)
          const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
        else if (run.running) ...[
          AiRunView(run: run, idle: '正在讲解…'),
        ] else if (cache != null) ...[
          Glass(child: MathText(cache!.firstAnswer, style: const TextStyle(fontSize: 15, height: 1.65))),
          const SizedBox(height: 12),
          GlassButton(label: '存为笔记', icon: Icons.note_alt_outlined, tint: M.sage, expand: true, onTap: _saveNote),
        ] else ...[
          Text('结合教材原文讲解这个知识点，结果会记住，下次打开不用再花额度。', style: TextStyle(color: M.sub, fontSize: 13, height: 1.5)),
          const SizedBox(height: 10),
          GlassButton(label: 'AI 讲解', icon: Icons.auto_awesome_rounded, tint: M.sage, expand: true, onTap: () => _generate()),
        ],
        if (error != null) ...[
          const SizedBox(height: 10),
          Text(error!, style: TextStyle(color: M.roseDark, fontSize: 13)),
        ],
      ]),
    );
  }
}
