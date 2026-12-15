import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pathguide/menu/menu_ai.dart';
import 'package:pathguide/menu/menu_controller.dart';
import 'package:pathguide/menu/menu_document.dart';
import 'package:pathguide/menu/menu_page.dart';
import 'package:pathguide/menu/menu_question.dart';
import 'package:pathguide/menu/menu_reader.dart';
import 'package:pathguide/settings/app_settings.dart';

import 'support/fake_menu.dart';

MenuDocument _menu(List<String> rows, {double confidence = .95}) => parseMenu(
  [
    for (var i = 0; i < rows.length; i++)
      MenuLine(
        text: rows[i],
        page: 1,
        left: .1,
        top: .1 + i * .06,
        width: .35,
        height: .04,
        confidence: confidence,
      ),
  ],
  pages: 1,
  menuImage: Uint8List.fromList([1]),
);

const _quote = {
  'kind': 'quote',
  'items': [
    [0, null, 0, r'HK$42.20'],
  ],
};
const _sum = {
  'kind': 'sum',
  'items': [
    [0, null, 0, r'HK$42.20'],
    [1, null, 1, r'HK$10.15'],
  ],
};

MenuDocument _sample() => _menu([r'蕃茄湯 HK$42.20', r'芝士餅 HK$10.15']);

void main() {
  test('quote shows OCR text and calculates sum with integer cents only', () {
    final photo = _sample().photo!;
    final quote = checkedMenuQuestion(photo, _quote);
    expect(quote.text, r'蕃茄湯 HK$42.20');
    expect(quote.previous, [0, null, 0, r'HK$42.20']);
    final sum = checkedMenuQuestion(photo, _sum);
    expect(sum.totalCents, 5235);
    expect(sum.spoken(false), isNot(contains(r'HK$52.35')));
    expect(sum.totalReadout(true), contains(r'HK$52.35'));
    expect(
      checkedMenuQuestion(photo, {'kind': 'clarify'}).kind,
      MenuQuestionKind.clarify,
    );
    expect(
      () => checkedMenuQuestion(photo, {..._sum, 'total': '52.35'}),
      throwsFormatException,
    );
  });

  test('unconfirmed, ambiguous or conditional printed prices never produce a total', () {
    for (final lines in [
      [r'蕃茄湯 HK$42.20 起', r'芝士餅 HK$10.15'],
      [r'蕃茄湯 HK$42.20', r'芝士餅 HK$10.15 / $20'],
      [r'蕃茄湯 HK$42.20', r'加配芝士餅 HK$10.15'],
      [r'蕃茄湯 HK$42.20', r'蕃茄湯 HK$10.15'],
      [r'蕃茄湯 HK$42.20', r'凍飲 +HK$10.15'],
      [r'蕃茄湯 HK$42.20', r'芝士餅 −HK$10.15'],
      [r'會員價 蕃茄湯 HK$42.20', r'芝士餅 HK$10.15'],
      [r'蕃茄湯 HK$42.20', r'芝士餅 HK$10.15', '以下價錢只限會員'],
      [r'蕃茄湯 US$42.20', r'芝士餅 HK$10.15'],
      [r'蕃茄湯 $42.20', r'芝士餅 $10.15', 'All prices USD'],
      [r'蕃茄湯 HK$42.20', r'HK$10.15'],
    ]) {
      final result = checkedMenuQuestion(_menu(lines).photo!, _sum);
      expect(result.kind, MenuQuestionKind.unconfirmed, reason: '$lines');
      expect(result.totalCents, isNull);
    }
    final ambiguousCurrency = checkedMenuQuestion(
      _menu([r'蕃茄湯 US$42.20', r'芝士餅 HK$10.15']).photo!,
      {
        'kind': 'sum',
        'items': [
          [0, null, 0, r'$42.20'],
          [1, null, 1, r'HK$10.15'],
        ],
      },
    );
    expect(ambiguousCurrency.totalCents, isNull);
    final separate = _menu([r'蕃茄湯 HK$42.20', '芝士糕', r'HK$10.15']);
    expect(
      checkedMenuQuestion(separate.photo!, {
        'kind': 'sum',
        'items': [
          [0, null, 0, r'HK$42.20'],
          [1, null, 2, r'HK$10.15'],
        ],
      }).totalCents,
      isNull,
    );
    expect(
      checkedMenuQuestion(
        _menu([r'蕃茄湯 HK$42.20', r'芝士餅 HK$10.15'], confidence: .6).photo!,
        _sum,
      ).totalCents,
      isNull,
    );
  });

  test('retake clears prior quote and cancelled provider reply cannot replace the new photo', () async {
    final reader = FakeMenuReader()..document = _sample();
    final controller = MenuReadingController(reader);
    addTearDown(controller.dispose);
    await controller.read(MenuImageSource.camera);
    await controller.requestQuestion('蕃茄湯幾錢', (_, _, previous, _) async {
      expect(previous, isNull);
      return _quote;
    });
    final pending = Completer<Object?>();
    late bool Function() isCurrent;
    final request = controller.requestQuestion('嗰款係咪細份', (
      _,
      _,
      previous,
      current,
    ) {
      expect(previous, [0, null, 0, r'HK$42.20']);
      isCurrent = current;
      return pending.future;
    });
    await controller.cancel();
    expect(isCurrent(), isFalse);
    reader.document = _menu([r'餃子 $30']);
    await controller.read(MenuImageSource.camera);
    pending.complete(_sum);
    expect(await request, isNull);
    expect(controller.questionAnswer, isNull);
    await controller.requestQuestion('有冇餃子', (_, _, previous, _) async {
      expect(previous, isNull);
      throw StateError('offline');
    });
    expect(controller.canSearch, isTrue);
    expect(controller.activeMenu, same(reader.document));
    expect(controller.message, contains('本機搜尋'));
  });

  testWidgets(
    'menu question sends only after consent, then offers a separately read total',
    (tester) async {
      tester.view.physicalSize = const Size(1150, 2200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final reader = FakeMenuReader()..document = _sample();
      final speaker = MenuTestSpeaker();
      final questions = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: MenuPage(
            settings: AppSettings.memory(),
            onBack: () {},
            reader: reader,
            speaker: speaker,
            questionAnalyzer: (photo, question, previous, current) async {
              expect(current(), isTrue);
              expect(photo, same(reader.document!.photo));
              expect(previous, isNull);
              questions.add(question);
              return _sum;
            },
          ),
        ),
      );
      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      const input = '兩款各要一份要幾多錢？';
      await tap(find.byKey(const ValueKey('capture-menu')));
      final ask = find.byKey(const ValueKey('menu-question'));
      await tap(ask);
      await tester.enterText(find.byType(TextFormField), input);
      await tester.pumpAndSettle();
      expect(questions, isEmpty);
      await tap(find.text('保留本機結果'));
      expect(questions, isEmpty);
      await tap(ask);
      await tester.enterText(find.byType(TextFormField), input);
      await tester.pumpAndSettle();
      await tap(find.text('同意傳送今次問題同餐牌'));
      expect(questions, [input]);
      expect(
        find.byKey(const ValueKey('menu-question-answer')),
        findsOneWidget,
      );
      expect(speaker.utterances.last, contains(r'蕃茄湯 HK$42.20'));
      expect(speaker.utterances.last, isNot(contains(r'HK$52.35')));
      await tap(find.text('按以上兩項各一份讀出小計'));
      expect(speaker.utterances.last, contains(r'HK$52.35'));
      expect(find.text('文字搜尋'), findsOneWidget);
    },
  );
  testWidgets('VoiceOver announces the checked quote once without app TTS', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1150, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(
          accessibleNavigation: true,
          supportsAnnounce: true,
        );
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final messages = <Object?>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockDecodedMessageHandler(SystemChannels.accessibility, (
      message,
    ) async {
      messages.add(message);
      return null;
    });
    addTearDown(
      () => messenger.setMockDecodedMessageHandler(
        SystemChannels.accessibility,
        null,
      ),
    );
    final speaker = MenuTestSpeaker();
    final pairing = Completer<List<MenuEntry>>();
    await tester.pumpWidget(
      MaterialApp(
        home: MenuPage(
          settings: AppSettings.memory(),
          onBack: () {},
          reader: FakeMenuReader()..document = _sample(),
          speaker: speaker,
          analyzer: (_, _) => pairing.future,
          questionAnalyzer: (_, _, _, _) async => _quote,
        ),
      ),
    );
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tap(find.byKey(const ValueKey('capture-menu')));
    await tap(find.byKey(const ValueKey('menu-question')));
    await tester.enterText(find.byType(TextFormField), '蕃茄湯幾錢？');
    await tester.pumpAndSettle();
    messages.clear();
    speaker.utterances.clear();
    await tap(find.text('同意傳送今次問題同餐牌'));
    final announcements = messages.whereType<Map>().where(
      (message) =>
          message['type'] == 'announce' &&
          (message['data'] as Map)['message'].toString().contains(
            r'蕃茄湯 HK$42.20',
          ),
    );
    expect(announcements, hasLength(1));
    expect(speaker.utterances, isEmpty);
    final status = tester.widget<Semantics>(
      find.byKey(const ValueKey('menu-status')),
    );
    expect(status.properties.liveRegion, isFalse);
    await tap(find.byKey(const ValueKey('menu-ai')));
    await tap(find.text('同意傳送今次餐牌'));
    final indicator = find.byKey(const ValueKey('menu-status'));
    expect(tester.widget<Semantics>(indicator).properties.liveRegion, isTrue);
    pairing.complete(checkedMenuItems(_sample().photo!, _quote['items']));
    await tester.pumpAndSettle();
    expect(tester.widget<Semantics>(indicator).properties.liveRegion, isTrue);
  });
}
