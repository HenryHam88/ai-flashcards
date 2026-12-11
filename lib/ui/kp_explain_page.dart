import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../desktop/platform.dart';
import '../models.dart';
import '../services/attachments.dart';
import '../services/llm.dart';
import '../theme/glass.dart';
import 'ai_widgets.dart';
import 'explain_sheet.dart' show showSourceSheet;
import 'llm_settings_page.dart';
import 'notes_page.dart' show openNoteFor;
import 'settings_pages.dart' show fmtSize;
import 'snippet_bar.dart';
import 'kp_learned.dart';

String _charsLabel(int n) => n >= 10000 ? '约 ${(n / 10000).toStringAsFixed(1)} 万字' : '约 $n 字';

/// 知识点讲解：顶部是可收起的知识点卡片，下面是可追问的对话（和 AI 伴学同一套发送、缓存、附件）。
class KpExplainPage extends StatefulWidget {
  final KnowledgePoint kp;
  const KpExplainPage({super.key, required this.kp});
  @override
  State<KpExplainPage> createState() => _KpExplainPageState();
}

class _KpExplainPageState extends State<KpExplainPage> {
  StudyChat? chat;
  String? error;
  bool loading = true, expanded = true, busy = false;
  String? pending, attachStatus;
  final input = TextEditingController();
  final run = AiRun();
  late final SnippetPicker snippets;
  final scroll = ScrollController();

  KnowledgePoint get kp => widget.kp;
  AppState get s => context.read<AppState>();

  @override
  void initState() {
    super.initState();
    snippets = SnippetPicker(context.read<AppState>(), kp.projectId)..load();
    _open();
  }

  @override
  void dispose() {
    snippets.dispose();
    run.dispose();
    input.dispose();
    scroll.dispose();
    super.dispose();
  }

  Future<void> _open() async {
    try {
      var c = await s.kpChat(kp);
      if (c.messages.isEmpty) {
        c = await s.ensureKpExplanation(kp, io: run.start());
        run.finish();
      }
      if (c.attachments.isNotEmpty) await s.refreshStudyPlan(c);
      if (mounted) setState(() => (chat = c, loading = false, error = null));
    } on LlmCancelled {
      run.finish();
      if (mounted) setState(() => (loading = false, error = '已停止'));
    } catch (e) {
      run.finish();
      if (mounted) setState(() => (loading = false, error = '$e'));
    }
  }

  Future<void> _generateFirst({bool force = false}) async {
    setState(() => (busy = true, error = null));
    try {
      final c = await s.ensureKpExplanation(kp, io: run.start(), force: force);
      if (mounted) setState(() => chat = c);
    } on LlmCancelled {
      if (mounted) toast(context, '已停止');
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
    run.finish();
    if (mounted) setState(() => busy = false);
  }

  Future<void> _send(String q) async {
    q = snippets.compose(q);
    if (q.trim().isEmpty || busy) return;
    snippets.clearSelection();
    var c = chat ?? await s.kpChat(kp);
    if (c.messages.isEmpty) {
      c = await s.ensureKpExplanation(kp);
    }
    setState(() => (busy = true, pending = q, chat = c, error = null));
    input.clear();
    try {
      final r = await s.kpAsk(c, kp, q, io: run.start());
      if (mounted) setState(() => chat = r);
    } on LlmCancelled {
      if (mounted) toast(context, '已停止');
    } catch (e) {
      if (mounted) toast(context, '$e');
    }
    run.finish();
    if (mounted) setState(() => (busy = false, pending = null));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!scroll.hasClients) return;
      scroll.animateTo(scroll.position.maxScrollExtent, duration: const Duration(milliseconds: 240), curve: Curves.easeOut);
    });
  }

  Future<void> _regen() async {
    final c = chat;
    if (c == null || busy) return;
    setState(() => (busy = true, error = null));
    try {
      final r = await s.regenerateKpReply(c, kp, io: run.start());
      if (mounted) setState(() => chat = r);
    } on LlmCancelled {
      if (mounted) toast(context, '已停止');
    } catch (e) {
      if (mounted) toast(context, '$e');
    }
    run.finish();
    if (mounted) setState(() => busy = false);
  }

  Future<void> _reset() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: M.sheet,
        title: const Text('重新开始？'),
        content: const Text('会清空这一知识点的追问对话。已缓存的讲解会重新作为第一条，也可以再点「重新生成」。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('重新开始')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => (busy = true, error = null));
    try {
      final c = await s.resetKpChat(kp);
      if (mounted) setState(() => chat = c);
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> _saveNote(String text) async {
    if (text.trim().isEmpty) return;
    await openNoteFor(context, projectId: kp.projectId, kpId: kp.id, title: kp.title, chapter: kp.chapter, ai: text);
  }

  Future<void> _addBytes(String name, Uint8List bytes) async {
    final c = chat ?? await s.kpChat(kp);
    if (chat == null) setState(() => chat = c);
    setState(() => attachStatus = '正在读取「$name」…');
    try {
      await s.addChatAttachment(c, name, bytes, onStatus: (st) {
        if (mounted) setState(() => attachStatus = st);
      });
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) toast(context, '$e');
    }
    if (mounted) setState(() => attachStatus = null);
  }

  Future<void> _pickFiles() async {
    final r = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: [...AttachmentService.docExts, ...AttachmentService.imageExts]);
    if (r.isEmpty || !mounted) return;
    for (final f in r) {
      if (f.path == null) continue;
      final file = File(f.path!);
      final err = AttachmentService.check(f.name, await file.length(), (chat?.attachments.length ?? 0));
      if (!mounted) return;
      if (err != null) {
        toast(context, err);
        continue;
      }
      await _addBytes(f.name, await file.readAsBytes());
      if (!mounted) return;
    }
  }

  Future<void> _pickImage(ImageSource src) async {
    try {
      final x = await ImagePicker().pickImage(source: src, maxWidth: 1600, maxHeight: 1600, imageQuality: 80);
      if (x == null || !mounted) return;
      final name = x.name.contains('.') ? x.name : '${x.name}.jpg';
      await _addBytes(name, await x.readAsBytes());
    } catch (e) {
      if (mounted) toast(context, '添加图片失败：$e');
    }
  }

  void _attachMenu() => showMenuSheet<void>(
        context,
        (ctx) => SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const SizedBox(height: 8),
            ListTile(
                leading: const Icon(Icons.description_outlined),
                title: const Text('选择文件'),
                subtitle: Text('PDF、Word、TXT 或图片，单个不超过 ${AttachmentService.maxBytes ~/ 1024 ~/ 1024} MB'),
                onTap: () {
                  Navigator.pop(ctx);
                  _pickFiles();
                }),
            if (!Desk.platform)
              ListTile(
                  leading: const Icon(Icons.photo_camera_outlined),
                  title: const Text('拍照'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _pickImage(ImageSource.camera);
                  }),
            ListTile(
                leading: const Icon(Icons.photo_library_outlined),
                title: Text(Desk.platform ? '选择图片' : '从相册选择'),
                onTap: () {
                  Navigator.pop(ctx);
                  _pickImage(ImageSource.gallery);
                }),
            const SizedBox(height: 8),
          ]),
        ),
      );

  Widget _attachments() {
    final l = chat?.attachments ?? const <ChatAttachment>[];
    if (l.isEmpty && attachStatus == null) return const SizedBox();
    final plan = chat?.plan;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final a in l)
            Glass(
              radius: 12,
              padding: const EdgeInsets.fromLTRB(10, 4, 2, 4),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(
                    switch (a.kind) {
                      'image' => Icons.image_outlined,
                      'pdf' => Icons.picture_as_pdf_outlined,
                      _ => Icons.description_outlined,
                    },
                    size: 14,
                    color: M.sageDark),
                const SizedBox(width: 4),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 150),
                  child: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                ),
                const SizedBox(width: 4),
                Text(a.isImage ? fmtSize(a.size) : _charsLabel(a.chars), style: TextStyle(color: M.sub, fontSize: 11)),
                InkWell(
                  onTap: busy
                      ? null
                      : () async {
                          await s.removeChatAttachment(chat!, a.id);
                          if (mounted) setState(() {});
                        },
                  child: Padding(padding: const EdgeInsets.all(4), child: Icon(Icons.close_rounded, size: 14, color: M.sub)),
                ),
              ]),
            ),
        ]),
        if (attachStatus != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(children: [
              SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2, color: M.sage)),
              const SizedBox(width: 8),
              Expanded(child: Text(attachStatus!, style: TextStyle(color: M.sub, fontSize: 12))),
            ]),
          )
        else if (plan != null && (plan.attachCut || plan.historyDropped > 0))
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
                plan.historyDropped > 0
                    ? '附件较长，较早的几轮对话这次没有发给模型'
                    : '附件文字共${_charsLabel(plan.attachChars)}，这次只发送前 ${plan.attachSent} 字',
                style: TextStyle(color: M.roseDark, fontSize: 12, height: 1.4)),
          ),
      ]),
    );
  }

  Widget _kpCard() {
    final meta = [
      if (kp.type.isNotEmpty) kp.type,
      if (kp.chapter.isNotEmpty) kp.chapter,
      if (kp.section.isNotEmpty) kp.section,
      if (kp.page > 0) '第 ${kp.page} 页',
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Glass(
        padding: const EdgeInsets.fromLTRB(14, 8, 8, 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
              child: InkWell(
                onTap: () => setState(() => expanded = !expanded),
                child: Row(children: [
                  Expanded(child: MathText(kp.title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, height: 1.4))),
                  Icon(expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: M.sub),
                ]),
              ),
            ),
            const SizedBox(width: 4),
            KpLearnedToggle(kp: kp, showLabel: true, onChanged: () => setState(() {})),
          ]),
          if (meta.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(meta, style: TextStyle(color: M.sub, fontSize: 12)),
          ],
          if (expanded) ...[
            if (kp.content.isNotEmpty) ...[
              const SizedBox(height: 8),
              MathText(kp.content, style: const TextStyle(fontSize: 14, height: 1.55)),
            ],
            if (kp.docId.isNotEmpty && kp.page > 0) ...[
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => showSourceSheet(context, docId: kp.docId, page: kp.page, chapter: kp.chapter, section: kp.section),
                  icon: const Icon(Icons.menu_book_outlined, size: 16),
                  label: const Text('查看原文'),
                  style: TextButton.styleFrom(foregroundColor: M.sageDark, visualDensity: VisualDensity.compact),
                ),
              ),
            ],
          ],
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final msgs = chat?.messages ?? [];
    final lastAssistant = msgs.isNotEmpty && msgs.last['role'] == 'assistant';
    return GlassScaffold(
      title: '知识点讲解',
      actions: [
        IconButton(tooltip: '重新开始', onPressed: busy || loading ? null : _reset, icon: const Icon(Icons.refresh_rounded)),
      ],
      body: Column(children: [
        _kpCard(),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Wrap(spacing: 8, runSpacing: 6, children: [
              WebModeChip(
                state: s,
                on: chat?.web,
                mode: chat?.webMode,
                enabled: !busy,
                onChanged: (v) async {
                  final c = chat ?? await s.kpChat(kp);
                  setState(() {
                    chat = c;
                    c.web = v.on;
                    c.webMode = v.mode;
                  });
                  if (c.messages.isNotEmpty) await s.repo.saveStudyChat(c);
                },
              ),
              ChatModelChip(
                state: s,
                providerId: chat?.llmProvider,
                modelId: chat?.llmModel,
                enabled: !busy,
                onChanged: (v) async {
                  final c = chat ?? await s.kpChat(kp);
                  setState(() {
                    chat = c;
                    if (v.follow) {
                      c.llmProvider = null;
                      c.llmModel = null;
                    } else {
                      c.llmProvider = v.providerId;
                      c.llmModel = v.modelId;
                    }
                    c.reasoning = null; // 不同模型的思考档位不一样，换模型后回到跟随设置
                  });
                  if (c.messages.isNotEmpty) await s.repo.saveStudyChat(c);
                },
              ),
              ChatThinkingChip(
                state: s,
                providerId: chat?.llmProvider,
                modelId: chat?.llmModel,
                level: chat?.reasoning,
                web: chatWebMode(s, chat?.web, chat?.webMode),
                enabled: !busy,
                onChanged: (v) async {
                  final c = chat ?? await s.kpChat(kp);
                  setState(() {
                    chat = c;
                    c.reasoning = v.level;
                  });
                  if (c.messages.isNotEmpty) await s.repo.saveStudyChat(c);
                },
              ),
            ]),
          ),
        ),
        _attachments(),
        Expanded(
          child: ListView(controller: scroll, padding: const EdgeInsets.fromLTRB(20, 8, 20, 16), children: [
            if (loading && msgs.isEmpty)
              const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
            else if (msgs.isEmpty && !busy) ...[
              Text('结合教材原文讲解这个知识点，之后可以继续追问。', style: TextStyle(color: M.sub, fontSize: 13, height: 1.5)),
              const SizedBox(height: 10),
              GlassButton(label: 'AI 讲解', icon: Icons.auto_awesome_rounded, tint: M.sage, expand: true, onTap: () => _generateFirst()),
            ],
            for (var i = 0; i < msgs.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: ChatMessageView(
                  text: msgs[i]['content']!,
                  user: msgs[i]['role'] == 'user',
                  sources: sourcesOf(msgs[i]),
                  reasoning: msgs[i]['reasoning'] ?? '',
                  actions: msgs[i]['role'] == 'user'
                      ? const []
                      : [
                          TextButton.icon(
                            onPressed: busy ? null : () => _saveNote(msgs[i]['content']!),
                            icon: const Icon(Icons.edit_note_rounded, size: 18),
                            label: const Text('存为笔记'),
                            style: TextButton.styleFrom(foregroundColor: M.sageDark, visualDensity: VisualDensity.compact),
                          ),
                          if (lastAssistant && i == msgs.length - 1)
                            TextButton.icon(
                              onPressed: busy ? null : _regen,
                              icon: const Icon(Icons.refresh_rounded, size: 18),
                              label: const Text('重新生成'),
                              style: TextButton.styleFrom(foregroundColor: M.sageDark, visualDensity: VisualDensity.compact),
                            ),
                        ],
                ),
              ),
            if (pending != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Align(
                    alignment: Alignment.centerRight,
                    child: Glass(
                        tint: M.greyBlue,
                        radius: 16,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        child: Text(pending!, style: const TextStyle(color: Colors.white)))),
              ),
            if (busy)
              Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: AiRunView(run: run, idle: aiIdleText(s, web: chatWebMode(s, chat?.web, chat?.webMode)))),
            if (error != null) ...[
              const SizedBox(height: 4),
              Text(error!, style: TextStyle(color: M.roseDark, fontSize: 13)),
            ],
          ]),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.fromLTRB(8, 4, 16, 10 + MediaQuery.of(context).viewInsets.bottom),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Padding(padding: const EdgeInsets.fromLTRB(12, 0, 0, 8), child: SnippetBar(picker: snippets, enabled: !busy)),
              Row(children: [
                IconButton(
                    tooltip: '添加附件',
                    onPressed: busy || attachStatus != null ? null : _attachMenu,
                    icon: Icon(Icons.attach_file_rounded, color: M.sub)),
                Expanded(
                    child: TextField(
                        controller: input,
                        onSubmitted: _send,
                        decoration: const InputDecoration(hintText: '追问这个知识点，比如「为什么要这样定义」'))),
                const SizedBox(width: 8),
                IconButton.filled(
                    style: IconButton.styleFrom(backgroundColor: M.sage),
                    onPressed: busy || attachStatus != null ? null : () => _send(input.text),
                    icon: const Icon(Icons.send_rounded)),
              ]),
            ]),
          ),
        ),
      ]),
    );
  }
}
