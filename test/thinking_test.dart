import 'dart:async';
import 'dart:convert';

import 'package:ai_flashcards/app_state.dart';
import 'package:ai_flashcards/data/doc_store.dart';
import 'package:ai_flashcards/data/repository.dart';
import 'package:ai_flashcards/models.dart';
import 'package:ai_flashcards/services/llm.dart';
import 'package:ai_flashcards/services/providers.dart';
import 'package:ai_flashcards/services/settings.dart';
import 'package:ai_flashcards/theme/rich_text.dart';
import 'package:ai_flashcards/ui/ai_widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const flash = 'deepseek-v4.1-flash-1017';
final msgs = [
  {'role': 'user', 'content': 'hi'}
];

LlmClient mk(String model, {String kind = 'custom', String? reasoning, http.Client? client}) =>
    LlmClient(baseUrl: 'https://relay.example/v1', apiKey: 'k', model: model, kind: kind, reasoning: reasoning, client: client);

void main() {
  late Settings st;
  late AppState app;
  late LlmProvider provider;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    st = Settings(await SharedPreferences.getInstance(), MemorySecretStore());
    provider = st.providers.firstWhere((p) => p.isDeepSeek);
    provider.models.add(flash);
    st.upsertProvider(provider);
    app = AppState(Repository(MemoryDocStore()), st);
  });

  group('没选过档位：发模型默认档', () {
    test('deepseek-v4.1-flash-1017 也识别为 DeepSeek，默认 high', () {
      final b = mk(flash).requestBody(msgs);
      expect(b['thinking'], {'type': 'enabled'});
      expect(b['reasoning_effort'], 'high');
      expect(Reasoning.of('custom', flash)!.defaultId, 'high');
      expect(ModelCatalog.contextTokens(flash), 1000000);
    });

    test('选过档位就按选的；选「关闭」明确关思考', () {
      expect(mk(flash, reasoning: 'max').requestBody(msgs)['reasoning_effort'], 'max');
      final off = mk(flash, reasoning: 'none').requestBody(msgs);
      expect(off['thinking'], {'type': 'disabled'});
      expect(off.containsKey('reasoning_effort'), isFalse);
    });

    test('不在这个模型档位里的值当作没选，回到默认档', () {
      expect(mk(flash, reasoning: 'budget_mid').requestBody(msgs)['reasoning_effort'], 'high');
    });

    test('深度搜索一定开思考并带上档位；普通联网关思考', () {
      final deep = mk(flash).requestBody(msgs, web: WebMode.deep);
      expect(deep['thinking'], {'type': 'enabled'});
      expect(deep['reasoning_effort'], 'high');
      final deepOff = mk(flash, reasoning: 'none').requestBody(msgs, web: WebMode.deep);
      expect(deepOff['thinking'], {'type': 'enabled'});
      expect(deepOff.containsKey('reasoning_effort'), isFalse);
      final normal = mk(flash).requestBody(msgs, web: WebMode.normal);
      expect(normal['thinking'], {'type': 'disabled'});
      expect(normal.containsKey('reasoning_effort'), isFalse);
    });

    test('其它家族也发各自的默认档；不认识的模型什么都不加', () {
      expect(mk('grok-4.3', kind: 'xai').requestBody(msgs)['reasoning_effort'], 'low');
      expect(mk('gpt-5.1').requestBody(msgs)['reasoning_effort'], 'medium');
      final unknown = mk('my-local-model').requestBody(msgs);
      expect(unknown.keys.where((k) => k == 'thinking' || k == 'reasoning_effort' || k == 'enable_thinking'), isEmpty);
    });

    test('Qwen3 非流式不替用户打开思考（接口要求非流式必须关）；流式才用默认档', () {
      final c = mk('qwen3-max', kind: 'qwen');
      expect(c.requestBody(msgs).containsKey('enable_thinking'), isFalse);
      final s = c.requestBody(msgs, stream: true);
      expect(s['enable_thinking'], isTrue);
      expect(s['thinking_budget'], 16384);
    });

    test('effectiveLevel：对话 → 设置里存的 → 模型默认', () {
      final spec = Reasoning.of('deepseek', 'deepseek-flash');
      expect(Reasoning.effectiveLevel(spec), 'high');
      expect(Reasoning.effectiveLevel(spec, saved: 'max'), 'max');
      expect(Reasoning.effectiveLevel(spec, saved: 'max', chat: 'low'), 'low');
      expect(Reasoning.effectiveLevel(spec, saved: 'bogus', chat: 'bogus2'), 'high');
      expect(Reasoning.effectiveLevel(spec, chat: ''), 'high');
      expect(Reasoning.effectiveLevel(null, chat: 'low'), isNull);
      expect(Reasoning.shortLabel('none'), '关');
      expect(Reasoning.shortLabel('max'), '极高');
    });
  });

  group('对话自己的思考档位', () {
    test('优先级：对话 → 设置里存的 → 模型默认，并且真的写进请求', () async {
      final chat = StudyChat(id: 'c1', projectId: 'p1', llmProvider: provider.id, llmModel: flash);
      Future<Map<String, Object?>> body() async => (await app.studyLlm(chat: chat)).requestBody(msgs);

      expect((await body())['reasoning_effort'], 'high', reason: '都没选：模型默认');
      st.setReasoning(LlmUse.study, provider.id, flash, 'max');
      expect((await body())['reasoning_effort'], 'max', reason: '设置里存的');
      chat.reasoning = 'low';
      expect((await body())['reasoning_effort'], 'low', reason: '对话自己选的最优先');
      chat.reasoning = 'none';
      expect((await body())['thinking'], {'type': 'disabled'});
      chat.reasoning = null;
      expect((await body())['reasoning_effort'], 'max', reason: '清掉后回到设置里存的');
    });

    test('保存和读取：对话的模型、思考档位都带着；旧对话（没有这些字段）照常读', () {
      final c = StudyChat(id: 'c1', projectId: 'p1', llmProvider: 'pv', llmModel: flash, reasoning: 'low', messages: [
        {'role': 'user', 'content': 'q'},
        {'role': 'assistant', 'content': 'a', 'reasoning': '先想想'},
      ]);
      final back = StudyChat.fromJson(jsonDecode(jsonEncode(c.toJson())));
      expect(back.llmProvider, 'pv');
      expect(back.llmModel, flash);
      expect(back.reasoning, 'low');
      expect(back.messages.last['reasoning'], '先想想');

      final old = StudyChat.fromJson({
        'id': 'old',
        'messages': [
          {'role': 'assistant', 'content': '旧回答'}
        ]
      });
      expect(old.reasoning, isNull);
      expect(old.llmModel, isNull);
      expect(old.messages.single['reasoning'], isNull);
    });

    test('对话选过的服务商已被删除时，当作没选，跟随设置', () {
      final chat = StudyChat(id: 'c1', projectId: 'p1', llmProvider: 'gone', llmModel: 'x');
      expect(app.studyEndpoint(chat).model, isNot('x'));
    });
  });

  group('temperature：不指定就不发', () {
    test('requestBody 默认没有 temperature；明确传了才有', () {
      expect(mk(flash).requestBody(msgs).containsKey('temperature'), isFalse);
      expect(mk(flash).requestBody(msgs, temperature: 0.2)['temperature'], 0.2);
    });

    test('真实发出的请求（流式、非流式、chat）都不带 temperature', () async {
      final bodies = <Map>[];
      final c = mk(
        flash,
        client: MockClient.streaming((req, body) async {
          final j = jsonDecode(await body.bytesToString()) as Map;
          bodies.add(j);
          if (j['stream'] == true) {
            final sse = 'data: ${jsonEncode({'choices': [{'delta': {'content': '好'}, 'finish_reason': 'stop'}]})}\n\ndata: [DONE]\n\n';
            return http.StreamedResponse(Stream.value(utf8.encode(sse)), 200);
          }
          final one = jsonEncode({'choices': [{'message': {'content': '好'}, 'finish_reason': 'stop'}]});
          return http.StreamedResponse(Stream.value(utf8.encode(one)), 200, headers: {'content-type': 'application/json; charset=utf-8'});
        }),
      );
      await c.ask(msgs, onDelta: (_) {});
      await c.ask(msgs);
      await c.chat(msgs);
      expect(bodies, hasLength(3));
      for (final b in bodies) {
        expect(b.containsKey('temperature'), isFalse);
      }
      await c.chat(msgs, temperature: 0.3);
      expect(bodies.last['temperature'], 0.3);
    });
  });

  group('流式思考内容', () {
    test('边收边回调，结束后和回答一起存进消息；回答正文不含思考', () async {
      final chunks = [
        {'choices': [{'delta': {'reasoning_content': '先看'}}]},
        {'choices': [{'delta': {'reasoning_content': '定义'}}]},
        {'choices': [{'delta': {'content': '条件'}}]},
        {'choices': [{'delta': {'content': '概率'}, 'finish_reason': 'stop'}]},
      ];
      final sse = '${chunks.map((c) => 'data: ${jsonEncode(c)}\n\n').join()}data: [DONE]\n\n';
      final c = mk(flash, client: MockClient.streaming((req, body) async => http.StreamedResponse(Stream.value(utf8.encode(sse)), 200)));
      final live = <String>[];
      final status = <String>[];
      c.onReasoning = live.add;
      final r = await c.ask(msgs, onDelta: (_) {}, onStatus: status.add);
      expect(live, ['先看', '先看定义']);
      expect(status, contains('正在思考…'));
      expect(r.content, '条件概率');
      expect(r.reasoning, '先看定义');
      final saved = {'role': 'assistant', 'content': r.content, ...r.extras()};
      expect(saved['reasoning'], '先看定义');
      expect(saved['content'], isNot(contains('先看')));
    });

    test('AiRun 把思考内容传给界面，结束后清空', () {
      final run = AiRun();
      final io = run.start();
      io.onReasoning!('想一想');
      expect(run.reasoning, '想一想');
      run.finish();
      expect(run.reasoning, isEmpty);
      run.dispose();
    });
  });

  group('界面', () {
    Future<void> pump(WidgetTester t, Widget child) =>
        t.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: child))));

    testWidgets('「思考过程」默认折叠，点一下展开，再点收起', (t) async {
      await pump(t, const ChatMessageView(text: r'答案 $x^2$', reasoning: '第一步：回忆定义。\n第二步：套公式。'));
      expect(find.text('思考过程'), findsOneWidget);
      expect(find.byKey(const ValueKey('thinking-text')), findsNothing);
      await t.tap(find.byKey(const ValueKey('thinking-toggle')));
      await t.pump();
      expect(find.byKey(const ValueKey('thinking-text')), findsOneWidget);
      expect(find.textContaining('回忆定义'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('thinking-toggle')));
      await t.pump();
      expect(find.byKey(const ValueKey('thinking-text')), findsNothing);
    });

    testWidgets('没有思考内容（旧对话）不显示这一块；公式照常用 MathText 渲染', (t) async {
      await pump(t, const ChatMessageView(text: r'答案 $x^2$'));
      expect(find.text('思考过程'), findsNothing);
      expect(find.byType(MathText), findsOneWidget);
      await pump(t, const ChatMessageView(text: r'答案 $x^2$', reasoning: '想过'));
      expect(find.byType(MathText), findsOneWidget, reason: '思考内容是纯文字，不走公式渲染');
    });

    testWidgets('复制只复制回答正文，不含思考', (t) async {
      final copied = <String>[];
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
        return null;
      });
      await pump(t, const ChatMessageView(text: '最终回答', reasoning: '机密思路'));
      await t.tap(find.text('复制'));
      await t.pump();
      expect(copied, ['最终回答']);
    });

    testWidgets('生成中：思考内容实时出现，可展开，回答开始后变成「N 字」', (t) async {
      final run = AiRun();
      final io = run.start();
      await t.pumpWidget(MaterialApp(home: Scaffold(body: AiRunView(run: run))));
      expect(find.text('思考过程'), findsNothing);
      io.onReasoning!('正在推导');
      await t.pump(const Duration(milliseconds: 120));
      expect(find.text('思考过程'), findsOneWidget);
      expect(find.text('正在思考…'), findsWidgets);
      await t.tap(find.byKey(const ValueKey('thinking-toggle')));
      await t.pump();
      expect(find.textContaining('正在推导'), findsOneWidget);
      io.onDelta!('开始回答');
      await t.pump(const Duration(milliseconds: 120));
      expect(find.text('4 字'), findsOneWidget);
      run.finish();
      run.dispose();
    });

    testWidgets('思考小标签：显示当前档位，点开换档只影响这个对话；不支持思考的模型不显示', (t) async {
      ChatThinkingChoice? picked;
      Widget chip({String? model, String? level, WebMode web = WebMode.off, String? pid}) => MaterialApp(
            home: Scaffold(
              body: ChatThinkingChip(
                state: app,
                providerId: pid ?? provider.id,
                modelId: model ?? flash,
                level: level,
                web: web,
                onChanged: (v) => picked = v,
              ),
            ),
          );
      await t.pumpWidget(chip());
      expect(find.text('思考 高'), findsOneWidget, reason: '没选过：模型默认档');
      await t.pumpWidget(chip(level: 'max'));
      expect(find.text('思考 极高'), findsOneWidget);
      await t.pumpWidget(chip(level: 'none'));
      expect(find.text('思考 关'), findsOneWidget);
      await t.pumpWidget(chip(web: WebMode.normal));
      expect(find.text('思考 关'), findsOneWidget, reason: 'DeepSeek 普通联网搜索会关闭思考');
      await t.pumpWidget(chip(level: 'none', web: WebMode.deep));
      expect(find.text('思考 开'), findsOneWidget, reason: '深度搜索一定开思考');

      final custom = st.addPreset(ProviderPreset.of('custom'));
      custom.models.add('my-local-model');
      st.upsertProvider(custom);
      await t.pumpWidget(chip(model: 'my-local-model', pid: custom.id));
      expect(find.byKey(const ValueKey('thinking-chip')), findsNothing);

      await t.pumpWidget(chip());
      await t.tap(find.byKey(const ValueKey('thinking-chip')));
      await t.pumpAndSettle();
      expect(find.text('这个对话的思考强度'), findsOneWidget);
      expect(find.text('较低'), findsOneWidget);
      await t.tap(find.text('较低'));
      await t.pumpAndSettle();
      expect(picked?.level, 'low');
      await t.tap(find.byKey(const ValueKey('thinking-chip')));
      await t.pumpAndSettle();
      await t.tap(find.textContaining('跟随设置'));
      await t.pumpAndSettle();
      expect(picked?.level, isNull, reason: '跟随设置');
    });
  });
}
