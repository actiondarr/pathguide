import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pathguide/menu/menu_ai.dart';
import 'package:pathguide/menu/menu_controller.dart';
import 'package:pathguide/menu/menu_document.dart';
import 'package:pathguide/menu/menu_page.dart';
import 'package:pathguide/menu/menu_reader.dart';
import 'package:pathguide/settings/app_settings.dart';

import 'support/fake_menu.dart';

MenuDocument sample({
  String title = '金菇卷',
  String price = r'$53',
  double confidence = .9,
  int pages = 1,
  bool truncated = false,
}) {
  final rows = [title, '小份', price];
  return parseMenu(
    [
      for (var i = 0; i < rows.length; i++)
        MenuLine(
          text: rows[i],
          page: 1,
          left: .1,
          top: .1 + i * .1,
          width: .3,
          height: .03,
          confidence: confidence,
        ),
    ],
    pages: pages,
    truncated: truncated,
    menuImage: Uint8List.fromList([1]),
  );
}

const matches = [
  [0, 1, 2, r'$53'],
];

void main() {
  test('only speak original grounded rows, regardless of dish name', () {
    for (final title in ['金菇卷', 'Aubergine', '新菜式42']) {
      final photo = sample(title: title).photo!;
      final entry = checkedMenuItems(photo, matches).single;
      expect(entry.uncertain, isTrue);
      expect(entry.text, '$title · 小份 · \$53');
      expect(entry.spoken, startsWith('AI 配對待核對'));
    }
    expect(sample(pages: 2).photo, isNull);
    expect(sample(truncated: true).photo, isNull);
    final photo = sample().photo!;
    expect(fitsMenuAnalysis(photo), isTrue);
    expect(
      fitsMenuAnalysis((
        jpeg: photo.jpeg,
        lines: List.filled(121, photo.lines.first),
      ), detail: false),
      isFalse,
    );
  });

  test('detail opt-in allows dense one-page Chinese menus without opening unlimited input', () {
    final photo = sample(title: '每日精選時令海鮮餐牌標示價格').photo!;
    final dense = (
      jpeg: photo.jpeg,
      lines: List.filled(153, photo.lines.first),
    );
    expect(fitsMenuAnalysis(dense, detail: false), isFalse);
    expect(fitsMenuAnalysis(dense, detail: true), isTrue);
    expect(
      fitsMenuAnalysis((
        jpeg: photo.jpeg,
        lines: List.filled(181, photo.lines.first),
      ), detail: true),
      isFalse,
    );
    expect(
      fitsMenuAnalysis((
        jpeg: Uint8List(786433),
        lines: dense.lines,
      ), detail: true),
      isFalse,
    );
  });

  test('reject ambiguous, fabricated and conflicting references', () {
    final photo = sample().photo!;
    for (final price in [r'$5', r'$53/$69', r'另一款 $53']) {
      expect(checkedMenuItems(sample(price: price).photo!, matches), isEmpty);
    }
    expect(
      checkedMenuItems(photo, [
        [0, null, 2, r'$5'],
      ]),
      isEmpty,
    );
    expect(checkedMenuItems(sample(confidence: .2).photo!, matches), isEmpty);
    for (final bad in [
      [
        [-1, null, 2, r'$53'],
      ],
      [
        [0, 1, 99, r'$53'],
      ],
      [...matches, ...matches],
      [
        ...matches,
        [1, null, 2, r'$53'],
      ],
      ['free text'],
    ]) {
      expect(() => checkedMenuItems(photo, bad), throwsFormatException);
    }
  });
  test('use one partial analysis for spoken and typed searches then forget on recapture', () async {
    final reader = FakeMenuReader()
      ..document = sample()
      ..phrase = '我想食金菇卷';
    final controller = MenuReadingController(reader);
    addTearDown(controller.dispose);
    await controller.read(MenuImageSource.camera);
    var count = 0;
    Future<List<MenuEntry>> analyze(
      MenuPhoto p,
      bool Function() current,
    ) async {
      count++;
      return checkedMenuItems(p, matches);
    }

    await controller.requestAnalysis(analyze);
    controller.search('小份');
    expect(controller.results.single.text, contains('金菇卷'));
    expect(await controller.listen(), '金菇卷');
    expect(controller.voiceReadout, contains(r'$53'));
    controller.showSuggestions(false);
    expect(controller.activeMenu, same(reader.document));
    controller.showSuggestions(true);
    await controller.requestAnalysis(analyze);
    expect(count, 1);
    await controller.read(MenuImageSource.camera);
    expect(controller.hasSuggestions, isFalse);
    expect(controller.showingAi, isFalse);
  });

  test(
    'cancel, late reply and offline errors keep the current local menu',
    () async {
      final reader = FakeMenuReader()..document = sample();
      final controller = MenuReadingController(reader);
      addTearDown(controller.dispose);
      await controller.read(MenuImageSource.camera);
      final original = reader.document!;
      final result = Completer<List<MenuEntry>>();
      late bool Function() current;
      final pending = controller.requestAnalysis((photo, check) {
        current = check;
        return result.future;
      });
      await controller.cancel();
      expect(current(), isFalse);
      reader.document = sample(title: '第二張');
      await controller.read(MenuImageSource.camera);
      result.complete(checkedMenuItems(original.photo!, matches));
      await pending;
      await controller.requestAnalysis(
        (p, c) async => throw StateError('offline'),
      );
      expect(controller.activeMenu, same(reader.document));
      expect(controller.canSearch, isTrue);
      expect(controller.hasSuggestions, isFalse);
      expect(controller.message, contains('保留本機'));
    },
  );

  testWidgets(
    'general reading stays local until per-photo consent, switching does not resend',
    (tester) async {
      tester.view.physicalSize = const Size(1150, 2200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var calls = 0;
      final fake = FakeMenuReader()..document = sample();
      await tester.pumpWidget(
        MaterialApp(
          home: MenuPage(
            settings: AppSettings.memory(),
            onBack: () {},
            generalReading: true,
            photoOnly: false,
            reader: fake,
            speaker: MenuTestSpeaker(),
            analyzer: (p, c) async {
              calls++;
              return checkedMenuItems(p, matches);
            },
          ),
        ),
      );
      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      final ai = find.byKey(const ValueKey('menu-ai'));
      await tap(find.byKey(const ValueKey('capture-menu')));
      expect(ai, findsNothing);
      await tap(find.text('更多選項'));
      await tap(find.text('菜單查價'));
      await tap(ai);
      await tap(find.text('保留本機結果'));
      expect(calls, 0);
      await tap(ai);
      await tap(find.text('同意傳送今次餐牌'));
      expect(find.text('返回本機菜單'), findsOneWidget);
      await tap(ai);
      await tap(ai);
      expect(calls, 1);
    },
  );
}
