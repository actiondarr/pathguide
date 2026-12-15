import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';

import 'menu_ai.dart';
import 'menu_document.dart';

const _enabled =
    bool.fromEnvironment('MENU_AI_ENABLED') &&
    bool.fromEnvironment('MENU_QUESTION_AI_ENABLED');

const readingAiEnabled = bool.fromEnvironment('READING_AI_ENABLED');
String? get photoQuestionUid =>
    Firebase.apps.isEmpty ? null : FirebaseAuth.instance.currentUser?.uid;
bool get canUseReadingQuestions => readingAiEnabled && photoQuestionUid != null;

bool get canUseMenuQuestions => _enabled && photoQuestionUid != null;

typedef MenuQuestionAnalyzer = Future<Object?> Function(
  MenuPhoto photo,
  String question,
  List<Object?>? previous,
  bool Function() current,
);

enum MenuQuestionKind { quote, sum, clarify, unconfirmed }

class MenuQuestionAnswer {
  const MenuQuestionAnswer(
    this.kind, {
    this.text = '',
    this.previous,
    this.totalCents,
  });

  final MenuQuestionKind kind;
  final String text;
  final List<Object?>? previous;
  final int? totalCents;

  String spoken(bool english) => switch (kind) {
    MenuQuestionKind.quote =>
      english
          ? 'Check this price match against the original. $text.'
          : '價錢配對待核對原文。$text。',
    MenuQuestionKind.sum =>
      english
          ? 'Check these two menu entries. $text. You can read their listed subtotal for one of each.'
          : '請核對以下兩項。$text。可讀出各一份嘅標價小計。',
    MenuQuestionKind.clarify =>
      english ? 'Which dish or option do you mean?' : '你想問邊款菜式或者邊個選項？',
    MenuQuestionKind.unconfirmed =>
      english
          ? 'I could not confirm the price from this menu. Check the original or retake the photo.'
          : '呢張餐牌未能確認價錢。可以查看原文或者重拍。',
  };

  String totalReadout(bool english) {
    final cents = totalCents!;
    final digits = (cents % 100).toString().padLeft(2, '0');
    final total = 'HK\$${cents ~/ 100}.$digits';
    return english
        ? 'The listed subtotal for one of each of these two items is $total.'
        : '按畫面所列價錢，以上兩項各一份小計 $total。';
  }
}

const _unconfirmed = MenuQuestionAnswer(MenuQuestionKind.unconfirmed);
final _fixedPrice = RegExp(
  r'^(?:HK\s*[$＄﹩]|港幣)\s*([0-9]{1,5})(?:\.([0-9]{1,2}))?$',
  caseSensitive: false,
);
final _conditional = RegExp(
  r'[+＋]|另(?:加|收|計|換)|每[位人份件]|加價|加配|附加費|會員|套餐|限定|優惠|折扣|以上|起(?:\s|$)|\b(?:from|starting|each|per|extra|add|up|minimum|members?|promotion|set menu|combo|discount|only|USD|CAD|AUD|SGD|EUR|JPY|CNY)\b',
  caseSensitive: false,
);

MenuQuestionAnswer checkedMenuQuestion(MenuPhoto photo, Object? data) {
  if (data is! Map) throw const FormatException('Invalid menu answer');
  final kind = data['kind'];
  if (data.length == 1 && kind == 'clarify') {
    return const MenuQuestionAnswer(MenuQuestionKind.clarify);
  }
  if (data.length == 1 && kind == 'unconfirmed') return _unconfirmed;
  final items = data['items'];
  if (data.length != 2 ||
      items is! List ||
      (kind == 'quote' && items.length != 1) ||
      (kind == 'sum' && items.length != 2) ||
      (kind != 'quote' && kind != 'sum')) {
    throw const FormatException('Invalid menu answer');
  }
  final entries = checkedMenuItems(photo, items);
  if (entries.length != items.length) return _unconfirmed;
  if (kind == 'quote') {
    return MenuQuestionAnswer(
      MenuQuestionKind.quote,
      text: entries.single.text,
      previous: List<Object?>.unmodifiable(items.single as List),
    );
  }

  if (photo.lines.any((line) => _conditional.hasMatch(line.text))) {
    return _unconfirmed;
  }
  var total = 0;
  final names = <String>{};
  for (final item in items.cast<List>()) {
    final dish = item[0] as int;
    final line = photo.lines[dish];
    final price = item[3] as String;
    final amount = _fixedPrice.firstMatch(price);
    // Only sum two distinct, complete names with an explicit fixed amount on
    // each same OCR line. Do not sum inferred option or surcharge rows.
    if (item[1] != null ||
        dish != item[2] ||
        line.confidence < .8 ||
        amount == null ||
        !line.text.trimRight().endsWith(price)) {
      return _unconfirmed;
    }
    final name = line.text.substring(0, line.text.lastIndexOf(price)).trim();
    if (name.isEmpty ||
        RegExp(r'[-−–]$').hasMatch(name) ||
        !RegExp(r'\p{L}', unicode: true).hasMatch(name) ||
        !names.add(normalizeMenuText(name))) {
      return _unconfirmed;
    }
    total +=
        int.parse(amount[1]!) * 100 +
        int.parse((amount[2] ?? '').padRight(2, '0'));
  }
  return MenuQuestionAnswer(
    MenuQuestionKind.sum,
    text: entries.map((entry) => entry.text).join('。'),
    totalCents: total,
  );
}

Future<Object?> askPhoto(
  MenuPhoto photo,
  String question,
  List<Object?>? previous,
  bool Function() current, {
  bool reading = false,
}) async {
  if (!fitsMenuAnalysis(photo) ||
      question.trim().isEmpty ||
      question.length > 120) {
    throw const FormatException('Invalid photo question');
  }
  final data = await sendMenuPhoto(
    photo,
    current,
    enabled: reading ? readingAiEnabled : _enabled,
    schemaVersion: reading ? 3 : 2,
    question: question.trim(),
    previous: previous,
  );
  return data['answer'];
}

const photoOnlyReadingTrial = bool.fromEnvironment('PHOTO_ONLY_READING_TRIAL');
const fullPhotoReadingTrial = bool.fromEnvironment('PHOTO_FULL_READING_TRIAL');

Future<Object?> readPhotoWithAi(
  MenuPhoto photo,
  String question,
  List<Object?>? previous,
  bool Function() current,
) async {
  if (!fitsPhotoReading(photo) || question.length > 120) {
    throw const FormatException('Invalid photo reading request');
  }
  final asking = question.isNotEmpty;
  final data = await sendMenuPhoto(
    photo,
    current,
    enabled: readingAiEnabled && photoOnlyReadingTrial,
    schemaVersion: !asking && fullPhotoReadingTrial ? 5 : 4,
    question: asking ? question.trim() : null,
  );
  return data['answer'];
}
