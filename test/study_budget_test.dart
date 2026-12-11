import 'package:ai_flashcards/app_state.dart';
import 'package:ai_flashcards/data/doc_store.dart';
import 'package:ai_flashcards/data/repository.dart';
import 'package:ai_flashcards/models.dart';
import 'package:ai_flashcards/services/llm.dart';
import 'package:ai_flashcards/services/providers.dart';
import 'package:ai_flashcards/services/settings.dart';
import 'package:ai_flashcards/services/study.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'sample_data.dart';

void main() {
  test('内置和常见模型的上下文长度', () {
    expect(ModelCatalog.contextTokens('deepseek-v4.1-flash-1017'), 1000000);
    expect(ModelCatalog.contextTokens('DeepSeek-V4.1-Flash-1017'), 1000000);
    expect(ModelCatalog.contextTokens('deepseek-flash'), 1000000);
    expect(ModelCatalog.contextTokens('deepseek-v4-pro'), 1000000);
    expect(ModelCatalog.contextTokens('kimi-k3'), 1000000);
    expect(ModelCatalog.contextTokens('glm-5.3'), 1000000);
    expect(ModelCatalog.contextTokens('grok-4.3'), 1000000);
    expect(ModelCatalog.contextTokens('grok-4.20'), 1000000);
    expect(ModelCatalog.contextTokens('gemini-2.5-pro'), 1000000);
    expect(ModelCatalog.contextTokens('gemini-2.0-flash'), 1000000);
    expect(ModelCatalog.contextTokens('gemini-1.5-pro'), 1000000);
    expect(ModelCatalog.contextTokens('gpt-4.1'), 1000000);
    expect(ModelCatalog.contextTokens('grok-4.5'), 500000);
    expect(ModelCatalog.contextTokens('grok-4.6'), 500000);
    expect(ModelCatalog.contextTokens('grok-4.7'), 500000);
    expect(ModelCatalog.contextTokens('claude-sonnet-4'), 200000);
    expect(ModelCatalog.contextTokens('qwen-plus'), 128000);
  });

  test('动态资料上限：128K / 200K / 500K / 1M，联网与附件', () {
    final k128 = StudyService.budgetFor(contextTokens: 128000);
    final k128w = StudyService.budgetFor(contextTokens: 128000, web: true);
    final k200 = StudyService.budgetFor(contextTokens: 200000);
    final k500 = StudyService.budgetFor(contextTokens: 500000);
    final k500w = StudyService.budgetFor(contextTokens: 500000, web: true);
    final m1 = StudyService.budgetFor(contextTokens: 1000000);
    final m1w = StudyService.budgetFor(contextTokens: 1000000, web: true);
    final m1a = StudyService.budgetFor(contextTokens: 1000000, web: true, hasAttachments: true);

    expect(k128, inInclusiveRange(55000, 75000));
    expect(k128w, greaterThan(45000));
    expect(k128w, lessThan(k128));
    expect(k200, greaterThan(k128));
    expect(k500, inInclusiveRange(350000, 400000));
    expect(k500w, inInclusiveRange(320000, 400000));
    expect(m1, inInclusiveRange(700000, 850000));
    expect(m1w, inInclusiveRange(700000, 800000));
    expect(m1w, greaterThan(261000));
    expect(m1a, greaterThan(261000));
    expect(m1a, lessThan(m1w));

    // 很小的上下文也不能变成负数或过小
    expect(StudyService.budgetFor(contextTokens: 8000, web: true), 8000);
    expect(StudyService.budgetFor(contextTokens: 0), StudyService.budgetFor(contextTokens: 128000));
  });

  test('自定义 contextK 走端点上的上下文长度', () async {
    SharedPreferences.setMockInitialValues({});
    final s = AppState(Repository(MemoryDocStore()), Settings(await SharedPreferences.getInstance(), MemorySecretStore()));
    s.settings.llmContextK = 500;
    final e = s.studyEndpoint();
    expect(e.contextTokens, 500000);
    final web = s.settings.web();
    expect(
      s.studyMaterialBudget(null),
      StudyService.budgetFor(contextTokens: 500000, web: web != WebMode.off),
    );
    s.settings.llmContextK = 128;
    expect(s.studyEndpoint().contextTokens, 128000);
  });

  test('资料超过动态上限时按该上限截断', () async {
    final repo = Repository(MemoryDocStore());
    await seedSampleData(repo);
    await seedChapterPages(repo);
    final study = StudyService(repo, Settings(await SharedPreferences.getInstance(), MemorySecretStore()));
    final refs = [MaterialRef(docId: 'd1', chapter: '第一章 随机事件与概率', pageFrom: 11, pageTo: 13)];
    final full = await study.material('p1', refs, limit: 1000000);
    expect(full.truncated, isFalse);
    final cut = await study.material('p1', refs, limit: 150);
    expect(cut.truncated, isTrue);
    expect(cut.used, lessThanOrEqualTo(150));
    final big = await study.material('p1', refs, limit: StudyService.budgetFor(contextTokens: 1000000, web: true));
    expect(big.truncated, isFalse);
    expect(big.used, full.used);
  });
}
