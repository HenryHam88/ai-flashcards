// 新功能界面截图：flutter test test/screenshots_v7_test.dart --update-goldens
import 'dart:io';

import 'package:ai_flashcards/app_state.dart';
import 'package:ai_flashcards/data/doc_store.dart';
import 'package:ai_flashcards/data/repository.dart';
import 'package:ai_flashcards/main.dart';
import 'package:ai_flashcards/models.dart';
import 'package:ai_flashcards/services/llm.dart';
import 'package:ai_flashcards/services/settings.dart';
import 'package:ai_flashcards/ui/cloud_settings_page.dart';
import 'package:ai_flashcards/ui/favorites_page.dart';
import 'package:ai_flashcards/ui/llm_settings_page.dart' show LlmSettingsPage;
import 'package:ai_flashcards/ui/wrong_book_page.dart';
import 'package:ai_flashcards/ui/study_page.dart';
import 'package:ai_flashcards/ui/mindmap_view.dart';
import 'package:ai_flashcards/ui/notes_page.dart';
import 'package:ai_flashcards/ui/chapter_reparse.dart';
import 'package:ai_flashcards/ui/kp_explain_page.dart';
import 'package:ai_flashcards/ui/kp_export_sheet.dart';
import 'package:ai_flashcards/theme/glass.dart';
import 'package:ai_flashcards/services/pdf_export.dart';
import 'package:ai_flashcards/ui/project_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'sample_data.dart';
import 'screenshots_test.dart' show loadFonts;

void main() {
  late AppState state;
  late Directory dir;

  setUpAll(loadFonts);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    state = AppState(Repository(MemoryDocStore()), Settings(await SharedPreferences.getInstance(), MemorySecretStore()));
    dir = Directory.systemTemp.createTempSync('afc_shots');
    state.appDirOverride = dir;
    await seedSampleData(state.repo);
  });

  Future<void> settle(WidgetTester t, [int n = 10]) async {
    for (var i = 0; i < n; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> shoot(WidgetTester t, Widget home, String name, {Future<void> Function()? after}) async {
    t.view.physicalSize = const Size(1170, 2532);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await t.pumpWidget(StudyApp(state: state, fontFamily: 'NotoSansSC', home: home));
    await settle(t);
    if (after != null) await after();
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/$name.png'));
  }

  Future<void> configureCloud() async {
    final st = state.settings;
    st.cloudProvider = 'aliyun';
    st.cloudRegion = 'cn-hangzhou';
    st.cloudBucket = 'my-notes';
    await st.setCloudKeyId('LTAI5tExampleKeyId');
    await st.setCloudSecret('example-secret');
    // 一份已放到云端的资料 + 一份可以释放的资料
    final f = File('${dir.path}/pdfs/d1.pdf')..createSync(recursive: true);
    f.writeAsBytesSync(List.filled(3 * 1024 * 1024, 1));
    final docs = await state.repo.docs('p1');
    final d = docs.first
      ..path = f.path
      ..status = '已解析';
    await state.repo.saveDoc(d);
    await state.repo.saveMedia(MediaAsset(
        id: 'doc_x', projectId: 'p1', kind: 'doc', ownerId: 'x', localPath: '${dir.path}/pdfs/x.pdf', fileName: '线性代数.pdf',
        size: 18 * 1024 * 1024, cloudKey: 'ai-flashcards/doc/p1/doc_x.pdf', offloaded: true));
  }

  testWidgets('云端存储：已配置，显示空间与释放', (t) async {
    await t.runAsync(configureCloud);
    await shoot(t, const CloudSettingsPage(), '50_cloud_settings', after: () async {
      await t.scrollUntilVisible(find.text('释放空间'), 300, scrollable: find.byType(Scrollable).first);
      await settle(t, 3);
    });
  });

  testWidgets('云端存储：未配置', (t) async {
    await shoot(t, const CloudSettingsPage(), '51_cloud_empty');
  });

  testWidgets('释放空间面板', (t) async {
    await t.runAsync(configureCloud);
    await shoot(t, const ProjectPage(projectId: 'p1'), '52_release_sheet', after: () async {
      showReleaseSheet(t.element(find.byType(ProjectPage)), projectId: 'p1');
      await settle(t);
    });
  });

  Future<void> seedFavorites() async {
    final r = state.repo;
    await r.saveKps([
      KnowledgePoint(id: 'kp1', projectId: 'p1', docId: 'd1', chapter: '第一章 随机事件与概率', title: '条件概率',
          content: r'$P(A\mid B)=\dfrac{P(AB)}{P(B)}$，其中 $P(B)>0$', page: 12),
    ]);
    final c = (await r.card('c3'))!..kpId = 'kp1';
    await r.saveCards([c]);
    await r.saveFavorite(FavoriteItem(projectId: 'p1', kind: 'kp', targetId: 'kp1', title: '条件概率'));
    await r.saveFavorite(FavoriteItem(projectId: 'p1', kind: 'card', targetId: 'c3', title: c.front));
    await r.saveFavorite(FavoriteItem(projectId: 'p2', kind: 'question', targetId: 'q1', title: ''));
  }

  testWidgets('收藏页：知识点、闪卡、题目', (t) async {
    await t.runAsync(seedFavorites);
    await shoot(t, const FavoritesPage(), '53_favorites');
  });

  testWidgets('导出错题 PDF 面板；生成后登记为导出文件', (t) async {
    await t.runAsync(() async {
      await state.repo.saveQuestions([
        Question(id: 'q9', projectId: 'p2', chapter: '第二章 一阶微分方程', type: QType.judge, stem: r"方程 $y'=ky^2$ 是线性方程", answer: '错'),
      ]);
      await state.repo.saveWrong(WrongEntry(id: 'q1', projectId: 'p2', questionId: 'q1', lastAnswer: 'A'));
      await state.repo.saveWrong(WrongEntry(id: 'q9', projectId: 'p2', questionId: 'q9', mark: '不确定'));
    });
    state.pdfExporterOverride = () async => PdfExportService(File('assets/fonts/NotoSansSC-Regular-subset.ttf').readAsBytesSync());
    await shoot(t, const WrongBookPage(projectId: 'p2'), '54_wrong_export', after: () async {
      await t.tap(find.text('导出 PDF'));
      await settle(t, 8);
    });
    await t.tap(find.text('全部放在最后'));
    await t.pump();
    await t.tap(find.text('生成 PDF'));
    await settle(t, 20);
    expect(find.textContaining('PDF 已生成'), findsOneWidget);
    final media = await t.runAsync(() => state.repo.media());
    final m = media!.singleWhere((e) => e.kind == 'export');
    expect(m.fileName, startsWith('常微分方程-错题集-'));
    expect(File(m.localPath).readAsBytesSync().take(4), '%PDF'.codeUnits);
  });

  ChapterMindMap sampleMap() => ChapterMindMap(
        projectId: 'p1',
        docId: 'd1',
        chapter: '第一章 随机事件与概率',
        root: MindNode(text: '第一章 随机事件与概率', children: [
          MindNode(text: '随机事件', children: [MindNode(text: r'样本空间 $\Omega$'), MindNode(text: '事件的运算')]),
          MindNode(text: '概率的性质', page: 11, children: [
            MindNode(text: r'$P(\varnothing)=0$'),
            MindNode(text: '有限可加性'),
            MindNode(text: r'$P(\bar A)=1-P(A)$'),
          ]),
          MindNode(text: r'条件概率 $P(A\mid B)$', note: r'$P(B)>0$ 时，$P(A\mid B)=\dfrac{P(AB)}{P(B)}$', page: 12, children: [
            MindNode(text: '乘法公式'),
            MindNode(text: '全概率公式', children: [MindNode(text: '完备事件组')]),
            MindNode(text: '贝叶斯公式'),
          ]),
        ]),
      );

  testWidgets('学习板块：章节列表、按需生成导图、AI 伴学收起栏', (t) async {
    await t.runAsync(() async {
      await seedChapterPages(state.repo);
      await state.repo.saveMindMap(sampleMap());
      await state.repo.saveKps([
        KnowledgePoint(id: 'kp1', projectId: 'p1', docId: 'd1', chapter: '第一章 随机事件与概率', title: '条件概率', page: 12),
      ]);
    });
    await shoot(t, const StudyPage(projectId: 'p1'), '55_study_page');
  });

  testWidgets('思维导图：横向树、公式节点、展开收起', (t) async {
    await shoot(t, MindMapPage(map: sampleMap(), onAsk: (_) {}), '56_mindmap');
  });

  testWidgets('AI 伴学面板：资料范围 + 对话', (t) async {
    await t.runAsync(() async {
      await seedChapterPages(state.repo);
      await state.repo.saveStudyChat(StudyChat(id: 'sc1', projectId: 'p1', title: '为什么要求 P(B)>0', attachments: [
        ChatAttachment(id: 'chatfile_a', name: '课程作业要求.docx', kind: 'word', size: 52000, text: '作业要求' * 800, chars: 3200),
        ChatAttachment(id: 'chatfile_b', name: '板书.jpg', kind: 'image', size: 312000),
      ], scope: [
        MaterialRef(docId: 'd1', chapter: '第一章 随机事件与概率', pageFrom: 11, pageTo: 13)
      ], messages: [
        {'role': 'user', 'content': r'为什么条件概率要求 $P(B)>0$？'},
        {'role': 'assistant', 'content': r'''### 直观理解
条件概率是在「$B$ 已经发生」这个前提下重新衡量 $A$ 的可能性，相当于把样本空间缩小到 $B$。

$$P(A\mid B)=\frac{P(AB)}{P(B)}$$

如果 $P(B)=0$，分母为零，「在 $B$ 发生的条件下」本身就没有意义（教材第 12 页）。''',
          'sources': WebSource.encode(const [
            WebSource(url: 'https://zh.wikipedia.org/wiki/条件概率', title: '条件概率 - 维基百科', cited: true),
            WebSource(url: 'https://math.example.edu/prob/ch1', title: '概率论讲义 第一章'),
          ])},
      ]));
    });
    await shoot(t, const StudyPage(projectId: 'p1'), '57_study_chat', after: () async {
      await t.tap(find.text('AI 伴学 · 为什么要求 P(B)>0'));
      await settle(t, 8);
    });
  });

  testWidgets('AI 伴学：思考小标签 + 可折叠的思考过程', (t) async {
    final provider = state.settings.providers.firstWhere((p) => p.isDeepSeek);
    provider.models.add('deepseek-v4.1-flash-1017');
    state.settings.upsertProvider(provider);
    await t.runAsync(() async {
      await seedChapterPages(state.repo);
      await state.repo.saveStudyChat(StudyChat(
        id: 'sc2',
        projectId: 'p1',
        title: '只用教材原理解答',
        llmProvider: provider.id,
        llmModel: 'deepseek-v4.1-flash-1017',
        web: false,
        scope: [MaterialRef(docId: 'd1', chapter: '第一章 随机事件与概率', pageFrom: 11, pageTo: 13)],
        messages: [
          {'role': 'user', 'content': '只用教材原理解答：为什么条件概率要求 P(B)>0？'},
          {
            'role': 'assistant',
            'content': r'''### 教材里的依据
条件概率 $P(A\mid B)=\dfrac{P(AB)}{P(B)}$ 是用分母 $P(B)$ 把样本空间缩小到 $B$ 之后再度量 $A$（教材第 12 页）。

所以必须有 $P(B)>0$，否则分母为零，「在 $B$ 发生的条件下」没有意义。''',
            'reasoning': '先回到教材第 12 页的定义：P(A|B)=P(AB)/P(B)。\n条件概率本质上是把样本空间缩小到 B，再看 A 占多少。\n分母是 P(B)，为零时除法无意义，所以定义里必须要求 P(B)>0。\n用户要求只用教材原理，所以不引入测度论里「几乎处处」之类的延伸。',
          },
        ],
      ));
    });
    await shoot(t, const StudyPage(projectId: 'p1'), '71_study_thinking', after: () async {
      await t.tap(find.text('AI 伴学 · 只用教材原理解答'));
      await settle(t, 8);
      expect(find.byKey(const ValueKey('thinking-chip')), findsOneWidget);
      expect(find.text('思考 高'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('thinking-toggle')));
      await settle(t, 4);
      expect(find.byKey(const ValueKey('thinking-text')), findsOneWidget);
    });
  });

  testWidgets('出题模型：AI 联网（默认开启、深度搜索）', (t) async {
    await shoot(t, const LlmSettingsPage(), '60_llm_web', after: () async {
      await t.drag(find.byType(ListView).first, const Offset(0, -300));
      await settle(t, 3);
    });
  });

  Future<StudyNote> seedNote() async {
    await seedChapterPages(state.repo);
    await state.repo.saveKps([
      KnowledgePoint(id: 'kp1', projectId: 'p1', docId: 'd1', chapter: '第一章 随机事件与概率', title: '条件概率', content: r'设 $P(B)>0$，$P(A\mid B)=\dfrac{P(AB)}{P(B)}$', page: 12),
    ]);
    final day = DateTime(2026, 11, 26, 10);
    final n = StudyNote(
      id: 'n1',
      projectId: 'p1',
      kpId: 'kp1',
      chapter: '第一章 随机事件与概率',
      title: '条件概率',
      own: r'$B$ 已经发生，相当于把样本空间缩小到 $B$，再看 $A$ 占多少。',
      ai: r'**关键**：分母 $P(B)$ 必须大于零，否则「在 $B$ 发生的条件下」没有意义。',
      questionIds: ['q1'],
      quotes: [NoteQuote(docId: 'd1', page: 12, text: r'为在事件 $B$ 发生的条件下事件 $A$ 发生的**条件概率**。')],
      createdAt: day,
      updatedAt: day,
    );
    await state.repo.saveNote(n);
    await state.repo.saveNote(StudyNote(id: 'n2', projectId: 'p1', chapter: '第一章 随机事件与概率', title: '概率的性质', own: '有限可加性要求两两互不相容。', createdAt: day.add(const Duration(minutes: 5)), updatedAt: day.add(const Duration(minutes: 5))));
    return n;
  }

  testWidgets('笔记列表：按章节分组', (t) async {
    await t.runAsync(seedNote);
    await shoot(t, const NotesPage(projectId: 'p1'), '58_notes');
  });

  testWidgets('笔记编辑：知识点、我的理解、AI 讲解、题目、引用原文', (t) async {
    final n = await t.runAsync(seedNote);
    await shoot(t, NoteEditorPage(note: n!), '59_note_editor');
  });
  Future<List<KnowledgePoint>> seedKps() async {
    await seedChapterPages(state.repo);
    final list = [
      KnowledgePoint(id: 'k12_k0', projectId: 'p1', docId: 'd1', chapter: '第一章 随机事件与概率', section: '1.3 条件概率', type: '定义', page: 12, title: '条件概率', content: r'设 $P(B)>0$，$P(A\mid B)=\dfrac{P(AB)}{P(B)}$'),
      KnowledgePoint(id: 'k12_k1', projectId: 'p1', docId: 'd1', chapter: '第一章 随机事件与概率', section: '1.3 条件概率', type: '定理', page: 12, title: '乘法公式', content: r'$P(AB)=P(A)P(B\mid A)$'),
      KnowledgePoint(id: 'k12_k2', projectId: 'p1', docId: 'd1', chapter: '第一章 随机事件与概率', section: '1.4 全概率', type: '定理', page: 13, title: '全概率公式', content: r'$P(A)=\sum_i P(B_i)P(A\mid B_i)$'),
      KnowledgePoint(id: 'k20_k0', projectId: 'p1', docId: 'd1', chapter: '第二章 随机变量及其分布', section: '2.1', type: '定义', page: 20, title: '随机变量', content: '取值由试验结果确定的变量。'),
    ];
    await state.repo.saveKps(list);
    await state.repo.saveExplain(ExplainCache(
      id: 'k12_k0',
      projectId: 'p1',
      kind: 'kp',
      title: '条件概率',
      messages: [
        {'role': 'user', 'content': '讲解条件概率'},
        {'role': 'assistant', 'content': r'**关键**：分母 $P(B)$ 必须大于零，否则「在 $B$ 发生的条件下」没有意义。$P(A\mid B)=\dfrac{P(AB)}{P(B)}$。'},
      ],
    ));
    return list;
  }

  testWidgets('知识点详情：完整内容和已缓存的 AI 讲解', (t) async {
    final list = await t.runAsync(seedKps);
    await shoot(t, KpExplainPage(kp: list!.first), '64_kp_detail', after: () async {
      await settle(t, 6);
      expect(find.text('知识点讲解'), findsOneWidget);
      expect(find.text('重新生成'), findsOneWidget);
      expect(find.text('存为笔记'), findsOneWidget);
      expect(find.text('查看原文'), findsOneWidget);
    });
  });

  testWidgets('知识点讲解对话：第一条讲解和追问', (t) async {
    final list = await t.runAsync(seedKps);
    await t.runAsync(() async {
      await state.repo.saveStudyChat(StudyChat(
        id: 'kpchat_k12_k0',
        projectId: 'p1',
        title: '条件概率',
        kpId: 'k12_k0',
        messages: [
          {'role': 'assistant', 'content': r'**关键**：分母 $P(B)$ 必须大于零，否则「在 $B$ 发生的条件下」没有意义。$P(A\mid B)=\dfrac{P(AB)}{P(B)}$。'},
          {'role': 'user', 'content': '能再举一个书上的例子吗？'},
          {'role': 'assistant', 'content': r'书上的不放回抽样：第一次取到一等品记为 $A$，第二次取到一等品记为 $B$，则 $P(B\mid A)=\dfrac{2}{3}$。'},
        ],
      ));
    });
    await shoot(t, KpExplainPage(kp: list!.first), '67_kp_chat', after: () async {
      await settle(t, 6);
      expect(find.text('能再举一个书上的例子吗？'), findsOneWidget);
      expect(find.text('存为笔记'), findsWidgets);
      expect(find.text('重新生成'), findsOneWidget);
    });
  });

  testWidgets('本章知识点：整章批量讲解确认', (t) async {
    await t.runAsync(seedKps);
    final doc = PdfDoc(id: 'd1', projectId: 'p1', name: '概率论教材', path: '', type: 'pdf', status: '已解析', pageCount: 40, parsedPages: 40);
    await shoot(
      t,
      Scaffold(
        backgroundColor: M.sheet,
        body: SafeArea(
          child: ChapterKpSheet(doc: doc, range: ChapterRange('第一章 随机事件与概率', 11, 13), scroll: ScrollController()),
        ),
      ),
      '65_batch_explain',
      after: () async {
        await settle(t, 6);
        expect(find.textContaining('整章批量讲解'), findsOneWidget);
        await t.tap(find.textContaining('整章批量讲解'));
        await settle(t, 4);
        expect(find.text('整章批量讲解？'), findsOneWidget);
      },
    );
  });

  testWidgets('导出知识点 PDF：预选一章、可筛选类型', (t) async {
    await t.runAsync(seedKps);
    await shoot(
      t,
      Scaffold(backgroundColor: M.sheet, body: SafeArea(child: const KpExportSheet(projectId: 'p1', preselectChapter: '第一章 随机事件与概率'))),
      '66_kp_export',
      after: () async {
        await settle(t, 6);
        expect(find.text('导出知识点 PDF'), findsOneWidget);
        expect(find.text('全选'), findsOneWidget);
        expect(find.text('先补生成没有讲解的'), findsOneWidget);
      },
    );
  });

  Future<void> seedLimits() async {
    await state.repo.saveProject(Project(id: 'p1', name: '数学分析'));
    await state.repo.saveDoc(PdfDoc(id: 'd1', projectId: 'p1', name: '数学分析教程', path: '', type: 'pdf', status: '已解析', pageCount: 80, parsedPages: 80));
    await state.repo.savePages([
      PageText(docId: 'd1', projectId: 'p1', page: 3, source: 'deepseek_text', text: r'''**定义** 若数列 $\{a_n\}$ 存在极限 $A$，则称该数列收敛于 $A$，记作
$$\lim_{n\to\infty}a_n=A.$$
也就是说，对任意的 $\varepsilon>0$，存在正整数 $N$，使得当 $n>N$ 时，有 $|a_n-A|<\varepsilon$。'''),
      PageText(docId: 'd1', projectId: 'p1', page: 4, source: 'deepseek_text', text: r'''**定理**（单调有界）单调有界数列必有极限。
**定理**（夹逼准则）若 $x_n\le y_n\le z_n$，且 $\lim x_n=\lim z_n=A$，则 $\lim y_n=A$。'''),
      PageText(docId: 'd1', projectId: 'p1', page: 21, source: 'deepseek_text', text: r'''**定义** 设函数 $f$ 在点 $x_0$ 的某去心邻域内有定义。若对任意 $\varepsilon>0$，存在 $\delta>0$，使得当 $0<|x-x_0|<\delta$ 时有 $|f(x)-A|<\varepsilon$，则称 $\lim_{x\to x_0}f(x)=A$。'''),
      PageText(docId: 'd1', projectId: 'p1', page: 22, source: 'deepseek_text', text: r'''连续：若 $\lim_{x\to x_0}f(x)=f(x_0)$，则称 $f$ 在 $x_0$ 连续。'''),
    ]);
    await state.repo.saveChapterPlan(ChapterPlan(docId: 'd1', projectId: 'p1', source: 'toc', chapters: [
      ChapterRange('第一章 数列的极限', 1, 20),
      ChapterRange('第二章 函数的极限', 21, 40),
    ]));
    await state.repo.replaceChunks('p1', 'd1', [
      Chunk(id: 'c1', projectId: 'p1', docId: 'd1', chapter: '第一章 数列的极限', section: '1.1 收敛数列', pageStart: 3, pageEnd: 3, text: ''),
      Chunk(id: 'c2', projectId: 'p1', docId: 'd1', chapter: '第一章 数列的极限', section: '1.2 单调有界与夹逼', pageStart: 4, pageEnd: 4, text: ''),
      Chunk(id: 'c3', projectId: 'p1', docId: 'd1', chapter: '第二章 函数的极限', section: '2.1 极限的定义', pageStart: 21, pageEnd: 22, text: ''),
    ]);
    final at = DateTime(2026, 12, 8, 21);
    await state.repo.saveKps([
      KnowledgePoint(id: 'c1_k0', projectId: 'p1', docId: 'd1', chapter: '第一章 数列的极限', section: '1.1 收敛数列', type: '定义', page: 3, title: '收敛数列', content: r'若数列 $\{a_n\}$ 存在极限 $A$，则称该数列收敛于 $A$。', learned: true, learnedAt: at),
      KnowledgePoint(id: 'c1_k1', projectId: 'p1', docId: 'd1', chapter: '第一章 数列的极限', section: '1.1 收敛数列', type: '定义', page: 3, title: '极限的精确定义', content: r'$\lim_{n\to\infty}a_n=A$ 表示 $a_n$ 无限接近 $A$。'),
      KnowledgePoint(id: 'c1_k2', projectId: 'p1', docId: 'd1', chapter: '第一章 数列的极限', section: '1.1 收敛数列', type: '定义', page: 3, title: r'$\varepsilon$-$N$ 定义', content: r'$\forall\varepsilon>0$，存在 $N\in\mathbb{N}$，使得当 $n>N$ 时有 $|a_n-A|<\varepsilon$。'),
      KnowledgePoint(id: 'c2_k0', projectId: 'p1', docId: 'd1', chapter: '第一章 数列的极限', section: '1.2 单调有界与夹逼', type: '定理', page: 4, title: '单调有界定理', content: '单调有界数列必有极限。', learned: true, learnedAt: at),
      KnowledgePoint(id: 'c2_k1', projectId: 'p1', docId: 'd1', chapter: '第一章 数列的极限', section: '1.2 单调有界与夹逼', type: '方法', page: 4, title: '夹逼准则', content: r'若 $x_n\le y_n\le z_n$ 且两端极限同为 $A$，则 $\lim y_n=A$。'),
      KnowledgePoint(id: 'c3_k0', projectId: 'p1', docId: 'd1', chapter: '第二章 函数的极限', section: '2.1 极限的定义', type: '定义', page: 21, title: r'函数极限的 $\varepsilon$-$\delta$ 定义', content: r'$\forall\varepsilon>0$，存在 $\delta>0$，使得当 $0<|x-x_0|<\delta$ 时有 $|f(x)-A|<\varepsilon$。', learned: true, learnedAt: at),
      KnowledgePoint(id: 'c3_k1', projectId: 'p1', docId: 'd1', chapter: '第二章 函数的极限', section: '2.1 极限的定义', type: '定义', page: 22, title: '函数的连续性', content: r'若 $\lim_{x\to x_0}f(x)=f(x_0)$，则称 $f$ 在 $x_0$ 连续。'),
    ]);
  }

  testWidgets('本章知识点：已学勾选、进度和全部筛选', (t) async {
    await t.runAsync(seedLimits);
    final doc = PdfDoc(id: 'd1', projectId: 'p1', name: '数学分析教程', path: '', type: 'pdf', status: '已解析', pageCount: 80, parsedPages: 80);
    await shoot(
      t,
      Scaffold(
        backgroundColor: M.sheet,
        body: SafeArea(
          child: ChapterKpSheet(doc: doc, range: ChapterRange('第一章 数列的极限', 1, 20), scroll: ScrollController()),
        ),
      ),
      '68_kp_learned',
      after: () async {
        await settle(t, 6);
        expect(find.text('已学 2 / 5'), findsOneWidget);
        expect(find.text('全部'), findsOneWidget);
        expect(find.text('收敛数列'), findsOneWidget);
        expect(find.text('极限的精确定义'), findsOneWidget);
        expect(find.text('夹逼准则'), findsOneWidget);
      },
    );
  });

  testWidgets('本章知识点：没学筛选', (t) async {
    await t.runAsync(seedLimits);
    final doc = PdfDoc(id: 'd1', projectId: 'p1', name: '数学分析教程', path: '', type: 'pdf', status: '已解析', pageCount: 80, parsedPages: 80);
    await shoot(
      t,
      Scaffold(
        backgroundColor: M.sheet,
        body: SafeArea(
          child: ChapterKpSheet(doc: doc, range: ChapterRange('第一章 数列的极限', 1, 20), scroll: ScrollController()),
        ),
      ),
      '69_kp_unlearned_filter',
      after: () async {
        await settle(t, 6);
        await t.tap(find.text('没学'));
        await settle(t, 4);
        expect(find.text('已学 2 / 5'), findsOneWidget);
        expect(find.text('收敛数列'), findsNothing);
        expect(find.text('极限的精确定义'), findsOneWidget);
        expect(find.text('夹逼准则'), findsOneWidget);
        expect(find.text('单调有界定理'), findsNothing);
      },
    );
  });

  testWidgets('学习板块：章节卡片显示已学进度', (t) async {
    await t.runAsync(seedLimits);
    await shoot(t, const StudyPage(projectId: 'p1'), '70_chapter_progress', after: () async {
      await settle(t, 6);
      expect(find.textContaining('已学 2 / 5'), findsOneWidget);
      expect(find.textContaining('已学 1 / 2'), findsOneWidget);
      expect(find.text('第一章 数列的极限'), findsOneWidget);
      expect(find.text('第二章 函数的极限'), findsOneWidget);
    });
  });


}
