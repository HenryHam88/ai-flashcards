// 知识点「已学」：模型往返、筛选、计数、持久化、备份迁移、界面筛选与勾选。
import 'dart:convert';
import 'dart:typed_data';

import 'package:ai_flashcards/app_state.dart';
import 'package:ai_flashcards/data/doc_store.dart';
import 'package:ai_flashcards/data/repository.dart';
import 'package:ai_flashcards/main.dart';
import 'package:ai_flashcards/models.dart';
import 'package:ai_flashcards/services/backup.dart';
import 'package:ai_flashcards/services/settings.dart';
import 'package:ai_flashcards/theme/glass.dart';
import 'package:ai_flashcards/ui/chapter_reparse.dart';
import 'package:ai_flashcards/ui/kp_explain_page.dart';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'backup_test.dart' show Phone;
import 'sample_data.dart';

KnowledgePoint kp(
  String id, {
  bool learned = false,
  DateTime? at,
  String title = '收敛数列',
  String chapter = '第一章 数列的极限',
}) => KnowledgePoint(
  id: id,
  projectId: 'p1',
  docId: 'd1',
  chapter: chapter,
  title: title,
  type: '定义',
  content: r'$\lim_{n\to\infty}a_n=A$',
  page: 3,
  learned: learned,
  learnedAt: at,
);

void main() {
  test('旧 JSON 没有已学字段时视为未学；写出时未学不写字段', () {
    final old = KnowledgePoint.fromJson({
      'id': 'k1',
      'projectId': 'p1',
      'title': '收敛数列',
    });
    expect(old.learned, isFalse);
    expect(old.learnedAt, isNull);
    expect(old.toJson().containsKey('learned'), isFalse);
    expect(old.toJson().containsKey('learnedAt'), isFalse);

    final at = DateTime.utc(2026, 12, 9, 8, 30);
    final on = kp('k2', learned: true, at: at);
    expect(on.toJson()['learned'], isTrue);
    expect(on.toJson()['learnedAt'], at.toIso8601String());
    final back = KnowledgePoint.fromJson(
      jsonDecode(jsonEncode(on.toJson())) as Map<String, dynamic>,
    );
    expect(back.learned, isTrue);
    expect(back.learnedAt, at);
  });

  test('筛选：全部 / 没学 / 已学，计数只统计已学', () {
    final list = [
      kp('a', learned: true, title: '收敛数列'),
      kp('b', title: '极限的精确定义'),
      kp('c', learned: true, title: r'$\varepsilon$-$N$ 定义'),
    ];
    expect(kpLearnedCount(list), 2);
    expect(applyKpLearnedFilter(list, KpLearnedFilter.all).map((k) => k.id), [
      'a',
      'b',
      'c',
    ]);
    expect(
      applyKpLearnedFilter(list, KpLearnedFilter.unlearned).map((k) => k.id),
      ['b'],
    );
    expect(
      applyKpLearnedFilter(list, KpLearnedFilter.learned).map((k) => k.id),
      ['a', 'c'],
    );
  });

  test('勾选已学会写入仓库，取消会清掉时间', () async {
    SharedPreferences.setMockInitialValues({});
    final s = AppState(
      Repository(MemoryDocStore()),
      Settings(await SharedPreferences.getInstance(), MemorySecretStore()),
    );
    final k = kp('k1');
    await s.repo.saveKps([k]);
    await s.setKpLearned(k, true);
    expect(k.learned, isTrue);
    expect(k.learnedAt, isNotNull);
    final saved = (await s.repo.kps('p1')).single;
    expect(saved.learned, isTrue);
    expect(saved.learnedAt, isNotNull);
    await s.setKpLearned(k, false);
    expect(k.learned, isFalse);
    expect(k.learnedAt, isNull);
    final again = (await s.repo.kps('p1')).single;
    expect(again.learned, isFalse);
    expect(again.learnedAt, isNull);
  });

  test('章节列表统计已学数量', () async {
    SharedPreferences.setMockInitialValues({});
    final s = AppState(
      Repository(MemoryDocStore()),
      Settings(await SharedPreferences.getInstance(), MemorySecretStore()),
    );
    await seedSampleData(s.repo);
    await seedChapterPages(s.repo);
    await s.repo.saveKps([
      kp('a', chapter: '第一章 随机事件与概率', learned: true),
      kp('b', chapter: '第一章 随机事件与概率'),
      kp('c', chapter: '第二章 随机变量及其分布', learned: true),
    ]);
    final chapters = await s.study.chapters('p1');
    final c1 = chapters.firstWhere((c) => c.title == '第一章 随机事件与概率');
    expect(c1.kpCount, 2);
    expect(c1.learnedCount, 1);
  });

  test('备份往返保留已学；schema 7 的旧备份也能导入', () async {
    final a = await Phone.create({});
    await seedSampleData(a.repo);
    final at = DateTime.utc(2026, 12, 1, 12);
    await a.repo.saveKps([
      kp('k_on', learned: true, at: at, title: '收敛数列'),
      kp('k_off', title: '极限的精确定义'),
    ]);
    final bytes = await a.backup.export();
    final zip = ZipDecoder().decodeBytes(bytes);
    final manifest = jsonDecode(
      utf8.decode(zip.findFile('manifest.json')!.content),
    ) as Map<String, dynamic>;
    expect(manifest['schemaVersion'], SqliteDocStore.schemaVersion);

    final b = await Phone.create({});
    await b.backup.import(b.backup.read(bytes), ImportMode.overwrite);
    final restored = await b.repo.kps('p1');
    expect(restored.firstWhere((k) => k.id == 'k_on').learned, isTrue);
    expect(restored.firstWhere((k) => k.id == 'k_on').learnedAt, at);
    expect(restored.firstWhere((k) => k.id == 'k_off').learned, isFalse);

    // v7 备份没有已学字段：导出未学的知识点，只把清单改回 7，导入后仍是未学
    final oldPhone = await Phone.create({});
    await seedSampleData(oldPhone.repo);
    await oldPhone.repo.saveKps([kp('k_legacy', title: '收敛数列')]);
    final oldBytes = await oldPhone.backup.export();
    final oldZip = ZipDecoder().decodeBytes(oldBytes);
    final oldManifest = jsonDecode(
      utf8.decode(oldZip.findFile('manifest.json')!.content),
    ) as Map<String, dynamic>;
    oldManifest['schemaVersion'] = 7;
    final out = Archive();
    for (final f in oldZip.files) {
      out.addFile(
        f.name == 'manifest.json'
            ? ArchiveFile.string('manifest.json', jsonEncode(oldManifest))
            : f,
      );
    }
    final c = await Phone.create({});
    await c.backup.import(
      c.backup.read(Uint8List.fromList(ZipEncoder().encode(out))),
      ImportMode.overwrite,
    );
    final migrated = (await c.repo.kps('p1'))
        .firstWhere((k) => k.id == 'k_legacy');
    expect(migrated.learned, isFalse);
    expect(migrated.learnedAt, isNull);
  });

  Future<void> settle(WidgetTester t, [int n = 8]) async {
    for (var i = 0; i < n; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('本章知识点：进度、筛选，勾选不打开讲解且会保存', (t) async {
    SharedPreferences.setMockInitialValues({});
    final s = AppState(
      Repository(MemoryDocStore()),
      Settings(await SharedPreferences.getInstance(), MemorySecretStore()),
    );
    await seedSampleData(s.repo);
    await seedChapterPages(s.repo);
    await s.repo.saveKps([
      KnowledgePoint(
        id: 'k12_k0',
        projectId: 'p1',
        docId: 'd1',
        chapter: '第一章 随机事件与概率',
        title: '收敛数列',
        type: '定义',
        page: 12,
        learned: true,
        learnedAt: DateTime.utc(2026, 12, 1),
      ),
      KnowledgePoint(
        id: 'k12_k1',
        projectId: 'p1',
        docId: 'd1',
        chapter: '第一章 随机事件与概率',
        title: '极限的精确定义',
        type: '定义',
        page: 12,
        content: r'$\lim_{n\to\infty}a_n=A$',
      ),
      KnowledgePoint(
        id: 'k12_k2',
        projectId: 'p1',
        docId: 'd1',
        chapter: '第一章 随机事件与概率',
        title: r'$\varepsilon$-$N$ 定义',
        type: '定义',
        page: 12,
      ),
    ]);
    final doc = (await s.repo.docs('p1')).firstWhere((d) => d.id == 'd1');
    t.view.physicalSize = const Size(1170, 2532);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      StudyApp(
        state: s,
        home: Scaffold(
          backgroundColor: M.sheet,
          body: ChapterKpSheet(
            doc: doc,
            range: ChapterRange('第一章 随机事件与概率', 11, 13),
            scroll: ScrollController(),
          ),
        ),
      ),
    );
    await settle(t);
    expect(find.text('已学 1 / 3'), findsOneWidget);
    expect(find.text('全部'), findsOneWidget);
    expect(find.text('没学'), findsOneWidget);
    expect(find.text('已学'), findsWidgets);
    expect(find.text('收敛数列'), findsOneWidget);
    expect(find.text('极限的精确定义'), findsOneWidget);

    await t.tap(find.text('没学'));
    await settle(t, 4);
    expect(find.text('收敛数列'), findsNothing);
    expect(find.text('极限的精确定义'), findsOneWidget);

    await t.tap(find.text('已学').first);
    await settle(t, 4);
    expect(find.text('收敛数列'), findsOneWidget);
    expect(find.text('极限的精确定义'), findsNothing);

    await t.tap(find.text('全部'));
    await settle(t, 4);
    expect(find.text('极限的精确定义'), findsOneWidget);

    await t.tap(find.byTooltip('标记已学').first);
    await settle(t, 6);
    expect(find.byType(KpExplainPage), findsNothing);
    expect(find.text('知识点讲解'), findsNothing);
    expect(find.text('已学 2 / 3'), findsOneWidget);
    final saved = await t.runAsync(() => s.repo.kps('p1'));
    expect(saved!.where((k) => k.learned).length, 2);
  });
}
