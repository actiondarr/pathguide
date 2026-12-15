import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pathguide/menu/menu_controller.dart';
import 'package:pathguide/menu/menu_document.dart';
import 'package:pathguide/menu/menu_page.dart';
import 'package:pathguide/menu/menu_reader.dart';
import 'package:pathguide/menu/reading_question.dart';
import 'package:pathguide/settings/app_settings.dart';

import 'support/fake_menu.dart';

MenuDocument sample({
  bool limited = false,
  double confidence = .9,
  int pages = 1,
}) => parseMenu(
  [],
  pages: pages,
  menuUnavailable: true,
  readingLimited: limited,
  readingImage: Uint8List.fromList([1]),
  readingLines: [
    const MenuLine(
      text: '東翼暫停開放',
      page: 1,
      left: .7,
      top: .04,
      width: .2,
      height: .1,
      confidence: .9,
    ),
    MenuLine(
      text: '星期三重開',
      page: 1,
      left: .1,
      top: .8,
      width: .4,
      height: .08,
      confidence: confidence,
    ),
  ],
);

const visible = {
  'kind': 'visible',
  'refs': [1],
};

void main() {
  test(
    'two prices stay separate and a partial answer names the missing item',
    () {
      final complete = checkedPhotoReading({
        'kind': 'visible',
        'answer': r'蒜香肉排 $62，粟米斑腩 $58。',
        'excerpts': [r'蒜香肉排 $62', r'粟米斑腩 $58'],
      }, asking: true);
      expect(complete.spoken(false), r'蒜香肉排 $62，粟米斑腩 $58。');
      final partial = checkedPhotoReading({
        'kind': 'partial',
        'answer': r'蒜香肉排 $62，粟米斑腩未能確認。',
        'excerpts': [r'蒜香肉排 $62'],
      }, asking: true);
      expect(partial.spoken(false), contains('粟米斑腩未能確認'));
      expect(partial.spoken(false), isNot(contains(r'$58')));
    },
  );

  test(
    'invalid AI reply reports verification failure and clears after success',
    () async {
      final c = MenuReadingController(FakeMenuReader()..document = sample());
      addTearDown(c.dispose);
      await c.read(MenuImageSource.camera);
      await c.requestPhotoReading(
        '兩款幾錢？',
        (_, _, _, _) async => {'kind': 'visible'},
      );
      expect(c.photoFailed, isTrue);
      expect(c.message, contains('未能核對 AI 回覆'));
      await c.requestPhotoReading(
        '幾多錢？',
        (_, _, _, _) async => {'kind': 'unconfirmed'},
      );
      expect(c.photoFailed, isFalse);
    },
  );

  for (final voiceOver in [false, true]) {
    testWidgets(
      'entry opens camera once with VoiceOver=$voiceOver, cancellation allows manual retry',
      (tester) async {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(accessibleNavigation: true);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        final reader = FakeMenuReader()..voiceOver = voiceOver;
        await tester.pumpWidget(
          MaterialApp(
            home: MenuPage(
              settings: AppSettings.memory(),
              onBack: () {},
              generalReading: true,
              openCameraOnEntry: true,
              reader: reader,
              speaker: MenuTestSpeaker(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(reader.reads, 1);
        expect(
          reader.lastSource,
          voiceOver ? MenuImageSource.guided : MenuImageSource.camera,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(reader.reads, 1);
        await tester.tap(find.text('拍攝文字'));
        await tester.pumpAndSettle();
        expect(reader.reads, 2);
      },
    );
  }

  test(
    'short reading limits are independent of full reading and question mode',
    () {
      Map<String, Object> reply(List<String> text) => {
        'kind': 'visible',
        'excerpts': text,
      };
      expect(
        checkedPhotoReading(reply(List.filled(6, '字' * 60))).excerpts,
        hasLength(6),
      );
      for (final lines in [
        List.filled(7, '字'),
        [...List.filled(3, '字' * 120), '字'],
      ]) {
        expect(() => checkedPhotoReading(reply(lines)), throwsFormatException);
        expect(checkedPhotoReading(reply(lines), full: true).excerpts, lines);
      }
      expect(
        () => checkedPhotoReading(reply(List.filled(65, '字')), full: true),
        throwsFormatException,
      );
      expect(
        () =>
            checkedPhotoReading(reply(List.filled(31, '字' * 120)), full: true),
        throwsFormatException,
      );
    },
  );

  test('document microphone prompts for a question', () async {
    final controller = MenuReadingController(
      FakeMenuReader()..document = sample(),
    );
    addTearDown(controller.dispose);
    await controller.read(MenuImageSource.camera);
    final messages = <String>[];
    controller.addListener(() => messages.add(controller.message));
    await controller.listen(forQuestion: true);
    expect(messages.first, contains('講出問題'));
    expect(messages.join(), isNot(contains('菜式')));
  });

  testWidgets(
    'read the same photo offline before sending or after service fails',
    (tester) async {
      final reader = FakeMenuReader()
        ..document = MenuDocument(
          entries: const [],
          original: '',
          pages: 1,
          truncated: false,
          readingLimited: true,
          readingLines: [
            ...List.filled(8, sample().readingLines.first),
            sample().readingLines.last,
          ],
          readingPhoto: (
            jpeg: Uint8List.fromList([1]),
            lines: const <MenuLine>[],
          ),
        );
      final speaker = MenuTestSpeaker();
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: MenuPage(
            settings: AppSettings.memory(),
            onBack: () {},
            generalReading: true,
            openCameraOnEntry: true,
            reader: reader,
            speaker: speaker,
            photoReadingAnalyzer: (photo, _, _, _) async {
              calls++;
              expect(photo.lines, isEmpty);
              throw StateError('unavailable');
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(calls, 0);
      await tester.tap(find.text('更多選項'));
      await tester.pumpAndSettle();
      final offline = find.text('讀手機原文');
      await tester.ensureVisible(offline);
      await tester.tap(offline);
      await tester.pumpAndSettle();
      expect(speaker.utterances, hasLength(2));
      expect(speaker.utterances.first, contains('可能只讀到部分文字'));
      expect(speaker.utterances.first, contains('東翼暫停開放'));
      expect(speaker.utterances.last, '星期三重開');
      expect(calls, 0);

      await tester.tap(find.byKey(const ValueKey('photo-question-submit')));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(calls, 1);
      await tester.ensureVisible(offline);
      await tester.tap(offline);
      await tester.pumpAndSettle();
      expect(speaker.utterances.last, '星期三重開');
      expect(calls, 1);
      expect(reader.reads, 1);
      expect(find.text('菜單查價'), findsNothing);
    },
  );

  testWidgets(
    'one arrow reads or answers without a second confirmation or OCR upload',
    (tester) async {
      final reader = FakeMenuReader()
        ..document = parseMenu(
          [],
          pages: 1,
          readingImage: Uint8List.fromList([1]),
        );
      final calls = <String>[];
      final speaker = MenuTestSpeaker();
      await tester.pumpWidget(
        MaterialApp(
          home: MenuPage(
            settings: AppSettings.memory(),
            onBack: () {},
            generalReading: true,
            reader: reader,
            speaker: speaker,
            photoReadingAnalyzer: (photo, question, previous, current) async {
              expect(photo.lines, isEmpty);
              expect(previous, isNull);
              calls.add(question);
              return {
                'kind': 'partial',
                if (question.isNotEmpty)
                  'answer': question.contains('牛腩飯')
                      ? r'相中牛腩飯標示 HK$53。'
                      : '星期三重開。',
                'excerpts': [question.contains('牛腩飯') ? r'牛腩飯 HK$53' : '星期三重開'],
              };
            },
          ),
        ),
      );
      Future<void> tap(String text) async {
        final target = find.text(text);
        await tester.ensureVisible(target);
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      final input = find.byKey(const ValueKey('photo-question-input'));
      final mic = find.byKey(const ValueKey('photo-question-mic'));
      final submit = find.byKey(const ValueKey('photo-question-submit'));
      Future<void> primary(String label) async {
        final arrow = tester.widget<IconButton>(submit);
        expect(arrow.tooltip, label);
        expect((arrow.icon as Icon).icon, Icons.arrow_upward);
        await tester.tap(submit);
        await tester.pumpAndSettle();
      }

      expect(input, findsNothing);
      await tap('拍攝文字');
      expect(input, findsOneWidget);
      expect(find.text('問呢張相'), findsNothing);
      expect(find.text('用 AI 讀呢張相'), findsNothing);
      expect(calls, isEmpty);
      await primary('完整朗讀');
      expect(find.byType(AlertDialog), findsNothing);
      expect(calls, ['']);
      expect(speaker.utterances.last, isNot(contains('未經獨立核對')));
      expect(speaker.utterances.last, contains('星期三重開'));
      await primary('重聽 AI 讀相結果');
      expect(calls, ['']);
      reader.phrase = '你好我想問吓幾時重開？';
      await tester.tap(mic);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(input).controller!.text, reader.phrase);
      expect(speaker.utterances.last, contains(reader.phrase!));
      expect(calls, ['']);
      await tester.enterText(input, '幾時重開？');
      await tester.pumpAndSettle();
      expect(find.textContaining('同意傳送'), findsNothing);
      expect(find.textContaining('送出會將相片'), findsNothing);
      await primary('送出問題');
      expect(find.byType(AlertDialog), findsNothing);
      expect(calls, ['', '幾時重開？']);
      await tester.enterText(input, '牛腩飯幾錢？');
      await tester.pumpAndSettle();
      await primary('送出問題');
      expect(find.byType(AlertDialog), findsNothing);
      expect(calls, ['', '幾時重開？', '牛腩飯幾錢？']);
      expect(speaker.utterances.last, contains(r'相中牛腩飯標示 HK$53。'));
      expect(speaker.utterances.last, isNot(contains('未經獨立核對')));
    },
  );

  testWidgets(
    'AI route ignores conflicting legacy OCR and has no local menu switch',
    (tester) async {
      final row = const MenuLine(
        text: r'牛腩飯 HK$53',
        page: 1,
        left: .1,
        top: .15,
        width: .7,
        height: .06,
        confidence: .99,
      );
      final image = Uint8List.fromList([1]);
      final reader = FakeMenuReader()
        ..document = parseMenu(
          [row],
          pages: 1,
          readingImage: image,
          menuImage: image,
        );
      final speaker = MenuTestSpeaker();
      final prices = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: MenuPage(
            settings: AppSettings.memory(),
            onBack: () {},
            generalReading: true,
            reader: reader,
            speaker: speaker,
            photoReadingAnalyzer: (_, question, _, _) async {
              prices.add(question);
              return {
                'kind': 'visible',
                'answer': r'相中牛腩飯標示 HK$35。',
                'excerpts': [r'牛腩飯 HK$35'],
              };
            },
            questionAnalyzer: (_, _, _, _) =>
                throw StateError('Legacy price path must not run'),
          ),
        ),
      );
      Future<void> tap(String text) async {
        final target = find.text(text);
        await tester.ensureVisible(target);
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tap('拍攝文字');
      await tester.enterText(
        find.byKey(const ValueKey('photo-question-input')),
        '牛腩飯幾多錢？',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('photo-question-submit')));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(prices, ['牛腩飯幾多錢？']);
      expect(speaker.utterances.last, contains(r'HK$35'));
      expect(speaker.utterances.last, isNot(contains(r'HK$53')));
      expect(speaker.utterances.last, isNot(contains('未經獨立核對')));
      await tap('更多選項');
      expect(find.text('菜單查價'), findsNothing);
      expect(find.text('讀手機原文'), findsNothing);
    },
  );

  testWidgets(
    'compact composer keeps icons reachable and online speech needs separate consent',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final reader = FakeMenuReader()
        ..document = parseMenu(
          [],
          pages: 1,
          readingImage: Uint8List.fromList([1]),
        )
        ..speechError = const MenuFailure(
          '無離線粵語',
          code: 'offline_speech_unavailable',
        );
      await tester.pumpWidget(
        MaterialApp(
          builder: (ctx, child) => MediaQuery(
            data: MediaQuery.of(ctx)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: MenuPage(
            settings: AppSettings.memory(),
            onBack: () {},
            generalReading: true,
            reader: reader,
            speaker: MenuTestSpeaker(),
            photoReadingAnalyzer: (_, _, _, _) =>
                throw StateError('Unexpected upload'),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('capture-menu')));
      await tester.pumpAndSettle();
      final mic = find.byKey(const ValueKey('photo-question-mic'));
      final submit = find.byKey(const ValueKey('photo-question-submit'));
      expect(tester.getSize(mic).width, greaterThanOrEqualTo(48));
      expect(tester.getSize(submit).width, greaterThanOrEqualTo(48));
      await tester.enterText(
        find.byKey(const ValueKey('photo-question-input')),
        '兩款幾錢？',
      );
      tester.view.viewInsets = const FakeViewPadding(bottom: 180);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(tester.getBottomRight(submit).dy, lessThan(390));
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      await tester.tap(mic);
      await tester.pumpAndSettle();
      expect(find.text('使用 Apple 線上語音輸入？'), findsOneWidget);
      final cancel = find.text('取消，改用文字');
      await tester.ensureVisible(cancel);
      await tester.tap(cancel);
      await tester.pumpAndSettle();
      expect(reader.listens, 1);
      final input = find.byKey(const ValueKey('photo-question-input'));
      await tester.enterText(input, '草稿');
      await tester.pumpAndSettle();
      final retake = find.byKey(const ValueKey('capture-menu'));
      await tester.ensureVisible(retake);
      await tester.tap(retake);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(input).controller!.text, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  test('full reading accepts a dense menu but targeted questions only speak the answer', () {
    final entries = [
      '陽光餐廳',
      ...List.generate(52, (i) => '小菜第 \${i + 1} 款 70 蚊'),
      '熱飲加 4 蚊',
    ];
    final full = checkedPhotoReading({
      'kind': 'visible',
      'excerpts': entries,
    }, full: true);
    expect(full.excerpts, hasLength(54));
    expect(full.spoken(false), contains(entries[1]));
    expect(full.spoken(false), contains(entries[52]));
    expect(full.spoken(false), endsWith('熱飲加 4 蚊'));
    final target = checkedPhotoReading({
      'kind': 'visible',
      'answer': '鎮江炒肉排 71 蚊。',
      'excerpts': ['鎮江炒肉排 71 蚊', '相中紅色標價'],
    }, asking: true);
    expect(target.spoken(false), '鎮江炒肉排 71 蚊。');
    expect(target.excerpts, hasLength(2));
    final list = checkedPhotoReading({
      'kind': 'visible',
      'answer': entries.join('，'),
      'excerpts': entries,
    }, asking: true);
    expect(list.spoken(false), endsWith(entries.last));
    expect(list.excerpts, entries);
  });

  test('photo questions enforce answer and evidence bounds independently', () {
    ReadingAnswer parse(int size, List<String> lines) => checkedPhotoReading({
      'kind': 'visible',
      'answer': '字' * size,
      'excerpts': lines,
    }, asking: true);
    final limit = [...List.filled(63, '字' * 56), '字' * 72];
    expect(parse(1200, limit).excerpts, hasLength(64));
    expect(() => parse(1201, limit), throwsFormatException);
    expect(() => parse(1200, List.filled(65, '字')), throwsFormatException);
    expect(
      () => parse(1200, [...limit.take(63), '字' * 73]),
      throwsFormatException,
    );
    expect(() => parse(1200, ['字' * 121]), throwsFormatException);
  });

  test('photo reading speaks text directly and suggests retaking only for missing text', () {
    final complete = checkedPhotoReading({
      'kind': 'visible',
      'excerpts': ['星期三重開'],
    });
    expect(complete.spoken(false), '星期三重開');
    expect(complete.spoken(true), '星期三重開');
    final partial = checkedPhotoReading({
      'kind': 'partial',
      'excerpts': ['星期三重開'],
    });
    expect(partial.spoken(false), startsWith('星期三重開'));
    expect(partial.spoken(false), contains('請重拍'));
    expect(
      checkedPhotoReading({'kind': 'unconfirmed'}).spoken(false),
      '搵唔到清楚嘅文字，請影近啲再試。',
    );
  });

  test(
    'photo-only rejects extra fields, missing evidence and control characters',
    () {
      for (final reply in [
        {
          'kind': 'visible',
          'excerpts': ['可見'],
          'refs': [0],
        },
        {'kind': 'visible', 'excerpts': []},
        {
          'kind': 'visible',
          'excerpts': ['文字\u202E'],
        },
      ]) {
        expect(() => checkedPhotoReading(reply), throwsFormatException);
      }
    },
  );

  test('receipt and packaging use selected text in model order without guessing totals or instructions', () async {
    for (final (question, heading, detail) in [
      ('張單有冇收送貨錢？', '運費', r'HK$15'),
      ('開封之後擺邊好？', '貯存方法', '開封後須冷藏'),
    ]) {
      final document = parseMenu(
        [],
        pages: 1,
        readingImage: Uint8List.fromList([1]),
        readingLines: [
          MenuLine(
            text: detail,
            page: 1,
            left: .65,
            top: .4,
            width: .3,
            height: .08,
            confidence: .9,
          ),
          MenuLine(
            text: heading,
            page: 1,
            left: .1,
            top: .4,
            width: .3,
            height: .08,
            confidence: .9,
          ),
        ],
      );
      final controller = MenuReadingController(
        FakeMenuReader()..document = document,
      );
      addTearDown(controller.dispose);
      await controller.read(MenuImageSource.camera);
      final answer = await controller.requestReadingQuestion(question, (
        photo,
        input,
        previous,
        current,
      ) async {
        expect(input, question);
        return {
          'kind': 'visible',
          'refs': [1, 0],
        };
      });
      expect(answer!.spoken(false), endsWith('中間 · $heading 中間 · $detail'));
    }
  });
  test('use original reading regions even if menu OCR failed, reject multiple pages', () {
    expect(sample().photo, isNull);
    expect(sample(pages: 2).readingPhoto, isNull);
    final photo = sample().readingPhoto!;
    final answer = checkedReadingAnswer(photo, visible, limited: true);
    expect(answer.spoken(false), contains('只見到部分'));
    expect(answer.spoken(true), contains('Bottom · 星期三重開'));
    expect(
      checkedReadingAnswer(photo, {'kind': 'clarify'}, limited: false).ids,
      isEmpty,
    );
    expect(
      checkedReadingAnswer(photo, {
        'kind': 'unconfirmed',
      }, limited: false).spoken(false),
      contains('未能確認'),
    );
  });

  test('reject invented answers, duplicate and invalid references', () {
    for (final reply in [
      {...visible, 'text': '每日開放'},
      {
        'kind': 'complete',
        'refs': [0],
      },
      for (final refs in [
        [],
        [0, 0],
        [2],
        [-1],
        ['1'],
        [0, 1, 2, 3, 4],
      ])
        {...visible, 'refs': refs},
    ]) {
      expect(
        () =>
            checkedReadingAnswer(sample().readingPhoto!, reply, limited: false),
        throwsFormatException,
      );
    }
  });

  test(
    'an AI reply with mixed OCR certainty retains verifiable lines',
    () async {
      final document = sample(confidence: .2);
      final controller = MenuReadingController(
        FakeMenuReader()..document = document,
      );
      addTearDown(controller.dispose);
      await controller.read(MenuImageSource.camera);
      final mixed = await controller.requestReadingQuestion('告示寫咩？', (
        _,
        _,
        previous,
        _,
      ) async {
        expect(previous, isNull);
        return {
          'kind': 'visible',
          'refs': [1, 0],
        };
      });
      expect(
        mixed?.kind,
        'partial',
        reason: 'A weak reference must not hide good OCR.',
      );
      expect(mixed!.ids, [0]);
      expect(mixed.spoken(false), contains('東翼暫停開放'));
      expect(mixed.spoken(false), isNot(contains('星期三重開')));
      final weak = await controller.requestReadingQuestion('幾時重開？', (
        _,
        _,
        previous,
        _,
      ) async {
        expect(previous, [0]);
        return visible;
      });
      expect(weak?.kind, 'unconfirmed');
      expect(weak!.spoken(false), contains('原文未能確認'));
      expect(controller.document, same(document));
      expect(controller.canSearch, isTrue);
    },
  );

  test('follow-up uses checked passages only, cancel and retake discard late reply and context', () async {
    final reader = FakeMenuReader()..document = sample(limited: true);
    final controller = MenuReadingController(reader);
    addTearDown(controller.dispose);
    await controller.read(MenuImageSource.library);
    await controller.requestReadingQuestion('東翼幾時再開？', (
      _,
      _,
      previous,
      _,
    ) async {
      expect(previous, isNull);
      return visible;
    });
    expect(controller.readingAnswer!.kind, 'partial');
    final pending = Completer<Object?>();
    final result = controller.requestReadingQuestion('咁邊度受影響？', (
      _,
      _,
      previous,
      _,
    ) {
      expect(previous, [1]);
      return pending.future;
    });
    await controller.cancel();
    reader.document = sample();
    await controller.read(MenuImageSource.camera);
    pending.complete(visible);
    expect(await result, isNull);
    expect(controller.readingAnswer, isNull);
    await controller.requestReadingQuestion('張收據有冇列出運費？', (
      _,
      _,
      previous,
      _,
    ) async {
      expect(previous, isNull);
      throw StateError('offline');
    });
    expect(controller.message, MenuReadingController.readingFailure);
    expect(controller.document, same(reader.document));
    expect(controller.canSearch, isTrue);
  });

  testWidgets(
    'consent each time, VoiceOver announces once, source can be reread and retake clears it',
    (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(
            accessibleNavigation: true,
            supportsAnnounce: true,
          );
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final messages = <String>[];
      messenger.setMockDecodedMessageHandler(SystemChannels.accessibility, (
        message,
      ) async {
        if (message is Map && message['type'] == 'announce') {
          messages.add(message['data']['message'] as String);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockDecodedMessageHandler(
          SystemChannels.accessibility,
          null,
        ),
      );
      final speaker = MenuTestSpeaker();
      final questions = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: MenuPage(
            settings: AppSettings.memory(),
            onBack: () {},
            generalReading: true,
            reader: FakeMenuReader()..document = sample(),
            speaker: speaker,
            photoOnly: false,
            readingAnalyzer: (photo, question, previous, current) async {
              questions.add(question);
              return visible;
            },
          ),
        ),
      );
      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      final capture = find.byKey(const ValueKey('capture-menu'));
      await tap(capture);
      for (final action in ['保留本機結果', '同意傳送今次問題同相片']) {
        await tap(find.text('問呢張相'));
        await tester.enterText(find.byType(TextFormField), '幾時先再開返？');
        await tester.pumpAndSettle();
        expect(questions, isEmpty);
        await tap(find.text(action));
      }
      expect(questions, ['幾時先再開返？']);
      expect(
        messages.where((text) => text.contains('下方 · 星期三重開')),
        hasLength(1),
      );
      expect(speaker.utterances, isEmpty);
      expect(find.text('重讀原文 · 星期三重開'), findsNothing);
      await tap(find.text('更多選項'));
      await tap(find.text('重聽答案'));
      expect(messages.last, contains('星期三重開'));
      await tap(capture);
      expect(find.text('重聽答案'), findsNothing);
    },
  );
}
