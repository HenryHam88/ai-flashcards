import 'package:ai_flashcards/app_state.dart';
import 'package:ai_flashcards/data/doc_store.dart';
import 'package:ai_flashcards/data/repository.dart';
import 'package:ai_flashcards/models.dart';
import 'package:ai_flashcards/services/kp_export.dart';
import 'package:ai_flashcards/services/llm.dart';
import 'package:ai_flashcards/services/pdf_export.dart';
import 'package:ai_flashcards/services/settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'pdf_export_test.dart' show FakeRaster, font, pdfText;
import 'sample_data.dart';
import 'study_test.dart' show FakeLlm;

KnowledgePoint kp(String id, {String chapter = '第一章', String section = '1.1', String type = '定义', int page = 1, String title = '', String content = ''}) =>
    KnowledgePoint(id: id, projectId: 'p1', docId: 'd1', chapter: chapter, section: section, type: type, page: page, title: title.isEmpty ? id : title, content: content);

void main() {
  group('勾选和筛选', () {
    test('预选一章、全选只作用于筛选后的可见项、按章节再按小节分组', () {
      final list = [
        kp('a1', chapter: '第一章', section: '1.1', type: '定义', page: 2, title: '样本空间'),
        kp('a2', chapter: '第一章', section: '1.2', type: '定理', page: 4, title: '加法公式'),
        kp('b1', chapter: '第二章', section: '2.1', type: '定义', page: 10, title: '随机变量'),
        kp('a0', chapter: '第一章', section: '1.1', type: '公式', page: 1, title: r'$P(\Omega)=1$'),
      ];
      final s = KpExportSelection(list);
      expect(s.chapters, ['第一章', '第二章']); // 保持传入的章节顺序
      expect(s.types, ['定义', '定理', '公式']);
      s.preselectChapter('第一章');
      expect(s.selected.map((k) => k.id), ['a0', 'a1', 'a2']); // 同一节按页码
      expect(s.chapterAll('第一章'), isTrue);
      expect(s.chapterAll('第二章'), isFalse);

      s.typeFilter.add('定义');
      expect(s.visible.map((k) => k.id), ['a1', 'b1']);
      expect(s.selected.map((k) => k.id), ['a1']); // 可见的选中项只剩定义
      s.selectNoneVisible();
      expect(s.selected, isEmpty);
      expect(s.selectedIds, {'a0', 'a2'}, reason: '被筛掉的勾选保持原样');
      s.selectAllVisible();
      expect(s.selected.map((k) => k.id).toSet(), {'a1', 'b1'});
      // 全选不会改动当前筛掉的项
      expect(s.selectedIds.contains('a2'), isTrue);

      s.typeFilter.clear();
      s.selectNoneVisible();
      s.setChapter('第二章', true);
      expect(s.chapterPartial('第一章'), isFalse);
      expect(s.chapterAll('第二章'), isTrue);

      final g = KpExportSelection.group(s.all);
      expect(g.map((e) => e.$1), ['第一章', '第二章']);
      expect(g.first.$2.map((e) => e.$1), ['1.1', '1.2']);
      expect(g.first.$2.first.$2.map((k) => k.id), ['a0', 'a1']);
    });
  });

  group('讲解缓存与批量', () {
    late AppState s;
    late CountingLlm llm;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      llm = CountingLlm();
      s = AppState(Repository(MemoryDocStore()), Settings(await SharedPreferences.getInstance(), MemorySecretStore()),
          llmFactory: (_, _) => llm, studyLlmFactory: (_, _) => llm);
      await seedSampleData(s.repo);
      await seedChapterPages(s.repo);
      await s.repo.saveKps([
        KnowledgePoint(id: 'kp1', projectId: 'p1', docId: 'd1', chapter: '第一章 随机事件与概率', title: '条件概率', content: '设 P(B)>0', page: 12),
        KnowledgePoint(id: 'kp2', projectId: 'p1', docId: 'd1', chapter: '第一章 随机事件与概率', title: '乘法公式', content: 'P(AB)=P(A)P(B|A)', page: 12),
        KnowledgePoint(id: 'kp3', projectId: 'p1', docId: 'd1', chapter: '第一章 随机事件与概率', title: '全概率公式', content: '全概率', page: 13),
      ]);
    });

    test('讲解使用解释提示词和教材原文，按知识点 id 缓存，再次打开不请求', () async {
      final k = (await s.repo.kp('kp1'))!;
      final a = await s.explainKp(k);
      expect(a.kind, 'kp');
      expect(a.id, 'kp1');
      expect(a.firstAnswer, contains('条件概率 讲解'));
      expect(llm.calls, 1);
      final prompt = llm.chats.single.last['content']!;
      expect(prompt, contains('条件概率'));
      expect(prompt, contains('设 P(B)>0'));
      expect(prompt, contains('乘法定理'), reason: '第 12 页原文');
      final again = await s.explainKp(k);
      expect(again.firstAnswer, a.firstAnswer);
      expect(llm.calls, 1, reason: '命中缓存');
      await s.explainKp(k, force: true);
      expect(llm.calls, 2);
    });

    test('存为笔记：把讲解写入同一知识点的 StudyNote.ai', () async {
      final k = (await s.repo.kp('kp1'))!;
      final a = await s.explainKp(k);
      final n = await s.noteFor(projectId: 'p1', kpId: k.id);
      n.ai = a.firstAnswer;
      await s.saveNote(n);
      final again = await s.noteFor(projectId: 'p1', kpId: k.id);
      expect(again.id, n.id);
      expect(again.ai, contains('条件概率 讲解'));
    });

    test('批量讲解走并发上限，已有缓存的跳过；取消后不再开新任务', () async {
      s.settings.concurrency = 2;
      final kps = [for (final id in ['kp1', 'kp2', 'kp3']) (await s.repo.kp(id))!];
      await s.explainKp(kps.first); // 已有缓存
      llm.calls = 0;
      llm.delay = const Duration(milliseconds: 40);
      final r = await s.explainKps(kps, onlyMissing: true);
      expect(r.ok, 2);
      expect(r.total, 2);
      expect(llm.calls, 2);
      expect(llm.peak, 2);
      expect(llm.peak, lessThanOrEqualTo(2));

      // 再跑一次全部命中缓存
      llm.calls = 0;
      final r2 = await s.explainKps(kps);
      expect((r2.ok, r2.total, llm.calls), (0, 0, 0));

      // 取消：第一个还在进行时取消
      final more = [
        for (var i = 0; i < 8; i++)
          KnowledgePoint(id: 'x$i', projectId: 'p1', docId: 'd1', chapter: '第一章', title: 'K$i', content: 'c$i', page: 12)
      ];
      await s.repo.saveKps(more);
      llm.delay = const Duration(milliseconds: 80);
      llm.calls = 0;
      llm.peak = 0;
      s.settings.concurrency = 2;
      final cancel = AiCancel();
      final fut = s.explainKps(more, cancel: cancel);
      await Future.delayed(const Duration(milliseconds: 20));
      cancel.cancel();
      final r3 = await fut;
      expect(r3.cancelled, isTrue);
      expect(llm.calls, lessThan(8));
    });
  });

  test('知识点 PDF：按章节和小节分组，含公式、类型、页码和 AI 讲解', () async {
    final items = [
      KpExportRow(kp('a', chapter: '第一章', section: '1.1', type: '定义', page: 12, title: '条件概率', content: r'设 $P(B)>0$，$P(A\mid B)=\dfrac{P(AB)}{P(B)}$'),
          explanation: r'**关键**：分母不能为零。'),
      KpExportRow(kp('b', chapter: '第一章', section: '1.2', type: '定理', page: 14, title: '乘法公式', content: 'P(AB)=P(A)P(B|A)')),
      KpExportRow(kp('c', chapter: '第二章', section: '2.1', type: '定义', page: 20, title: '随机变量', content: 'X 的分布')),
    ];
    final r = FakeRaster();
    const o = KpPdfOptions();
    final bytes = await PdfExportService(font(), math: r).knowledgePoints('概率论', items, o, now: DateTime(2026, 12, 5));
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    final t = pdfText(bytes);
    for (final s in ['概率论 · 知识点', '共 3 个知识点', '其中 1 个有 AI 讲解', '2026-12-05', '第一章', '1.1', '1.2', '第二章', '条件概率', '乘法公式', '随机变量', '定义', '第 12 页', 'AI 讲解', '关键']) {
      expect(t, contains(s), reason: s);
    }
    expect(t.indexOf('第一章'), lessThan(t.indexOf('第二章')));
    expect(t.indexOf('1.1'), lessThan(t.indexOf('1.2')));
    expect(r.seen, contains(r'P(A\mid B)=\dfrac{P(AB)}{P(B)}'));
    // 关掉页码和类型后不再出现
    final t2 = pdfText(await PdfExportService(font(), math: FakeRaster())
        .knowledgePoints('概率论', items, const KpPdfOptions(includeExplanation: false, showPage: false, showType: false), now: DateTime(2026, 12, 5)));
    expect(t2, isNot(contains('第 12 页')));
    expect(t2, isNot(contains('AI 讲解')));
    expect(t2, isNot(contains('其中 1 个有 AI 讲解')));
  });

  group('讲解对话', () {
    late AppState s;
    late CountingLlm llm;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      llm = CountingLlm();
      s = AppState(Repository(MemoryDocStore()), Settings(await SharedPreferences.getInstance(), MemorySecretStore()),
          llmFactory: (_, _) => llm, studyLlmFactory: (_, _) => llm);
      await seedSampleData(s.repo);
      await seedChapterPages(s.repo);
      await s.repo.saveKps([
        KnowledgePoint(id: 'kp1', projectId: 'p1', docId: 'd1', chapter: '第一章 随机事件与概率', title: '条件概率', content: '设 P(B)>0', page: 12, type: '定义'),
      ]);
    });

    test('第一条来自缓存，再次打开不请求；对话会保存，再加载还能恢复', () async {
      final k = (await s.repo.kp('kp1'))!;
      await s.explainKp(k);
      expect(llm.calls, 1);
      final chat = await s.ensureKpExplanation(k);
      expect(chat.kpId, 'kp1');
      expect(chat.title, '条件概率');
      expect(chat.messages, hasLength(1));
      expect(chat.messages.single['role'], 'assistant');
      expect(chat.messages.single['content'], contains('条件概率 讲解'));
      expect(llm.calls, 1, reason: '用缓存填第一条，不再请求');
      expect(chat.scope, isNotEmpty);

      final loaded = await s.kpChat(k);
      expect(loaded.id, chat.id);
      expect(loaded.messages.single['content'], chat.messages.single['content']);
      final fromRepo = await s.repo.studyChatForKp('p1', 'kp1');
      expect(fromRepo?.messages.single['content'], contains('条件概率 讲解'));
    });

    test('追问把知识点内容和教材原文放进系统提示，可见对话里没有系统消息', () async {
      final k = (await s.repo.kp('kp1'))!;
      final chat = await s.ensureKpExplanation(k);
      llm.calls = 0;
      await s.kpAsk(chat, k, '为什么分母不能为零？');
      expect(llm.calls, 1);
      final sent = llm.chats.last;
      expect(sent.first['role'], 'system');
      expect(sent.first['content'], contains('条件概率'));
      expect(sent.first['content'], contains('设 P(B)>0'));
      expect(sent.first['content'], contains('乘法定理'), reason: '教材原文（该章）');
      expect(sent.last['role'], 'user');
      expect(sent.last['content'], '为什么分母不能为零？');
      expect(chat.messages.length, 3);
      expect(chat.messages.every((m) => m['role'] != 'system'), isTrue);
      expect(chat.messages[1]['content'], '为什么分母不能为零？');
      expect((await s.repo.studyChatForKp('p1', 'kp1'))!.messages, hasLength(3));
    });

    test('重新开始后只留下缓存里的第一条讲解', () async {
      final k = (await s.repo.kp('kp1'))!;
      final chat = await s.ensureKpExplanation(k);
      await s.kpAsk(chat, k, '再举个例子');
      expect(chat.messages.length, 3);
      final reset = await s.resetKpChat(k);
      expect(reset.messages, hasLength(1));
      expect(reset.messages.single['role'], 'assistant');
      expect(reset.messages.single['content'], contains('条件概率 讲解'));
    });
  });

  test('知识点 PDF：打开「包含追问对话」后会附上提问和回答', () async {
    final items = [
      KpExportRow(
        kp('a', chapter: '第一章', section: '1.1', type: '定义', page: 12, title: '条件概率', content: r'设 $P(B)>0$'),
        explanation: '分母必须大于零。',
        followUps: [
          {'role': 'user', 'content': '为什么？'},
          {'role': 'assistant', 'content': r'否则 $P(A\mid B)$ 没有定义。'},
        ],
      ),
    ];
    final r = FakeRaster();
    final t = pdfText(await PdfExportService(font(), math: r).knowledgePoints(
      '概率论',
      items,
      const KpPdfOptions(includeFollowUps: true),
      now: DateTime(2026, 12, 5),
    ));
    expect(t, contains('AI 讲解'));
    expect(t, contains('分母必须大于零'));
    expect(t, contains('追问'));
    expect(t, contains('为什么？'));
    expect(t, contains('回答'));
    expect(t, contains('没有定义'));
    expect(r.seen, contains(r'P(A\mid B)'));
    final t2 = pdfText(await PdfExportService(font(), math: FakeRaster()).knowledgePoints(
      '概率论',
      items,
      const KpPdfOptions(),
      now: DateTime(2026, 12, 5),
    ));
    expect(t2, contains('分母必须大于零'));
    expect(t2, isNot(contains('追问')));
    expect(t2, isNot(contains('为什么？')));
  });
}

/// 记录并发峰值的假模型，每个知识点返回带标题的讲解。
class CountingLlm extends FakeLlm {
  int calls = 0, running = 0, peak = 0;
  Duration delay = Duration.zero;
  CountingLlm() : super(answer: '占位');

  @override
  Future<LlmReply> ask(List<Map<String, String>> messages,
      {WebMode web = WebMode.off, bool json = false, double temperature = 0.7, int retries = 3, void Function(String text)? onDelta, LlmStatus? onStatus, AiCancel? cancel}) async {
    calls++;
    running++;
    if (running > peak) peak = running;
    chats.add(messages);
    webs.add(web);
    final prompt = messages.last['content'] ?? '';
    final title = RegExp(r'条件概率|乘法公式|全概率公式|K\d+').firstMatch(prompt)?[0] ?? '知识点';
    final text = '$title 讲解：结合原文。';
    if (delay > Duration.zero) {
      final step = Duration(milliseconds: 10);
      var waited = Duration.zero;
      while (waited < delay) {
        if (cancel?.cancelled == true) {
          running--;
          throw LlmCancelled();
        }
        await Future.delayed(step);
        waited += step;
      }
    }
    running--;
    onDelta?.call(text);
    return LlmReply(text);
  }
}
