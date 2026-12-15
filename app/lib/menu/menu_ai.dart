import 'dart:convert';

import '../platform/ai_callable.dart';
import '../secure_id.dart';
import 'menu_document.dart';

typedef MenuAnalyzer = Future<List<MenuEntry>> Function(
  MenuPhoto photo,
  bool Function() current,
);

/// The model decides which rows belong together. Never speak free-form
/// provider text or a price missing from the referenced local observation.
List<MenuEntry> checkedMenuItems(MenuPhoto photo, Object? items) {
  if (items is! List || items.length > 20) throw const FormatException();
  final seen = <(int, int?)>{};
  final prices = <int>{};
  final entries = <MenuEntry>[];
  for (final item in items) {
    if (item is! List || item.length != 4 || item[3] is! String) {
      throw const FormatException();
    }
    final dish = item[0] as int;
    final variant = item[1] as int?;
    final price = item[2] as int;
    if (dish == variant || !seen.add((dish, variant)) || !prices.add(price)) {
      throw const FormatException();
    }
    final ids = {dish, ?variant, price};
    if (ids.any((id) => id < 0 || id >= photo.lines.length)) {
      throw const FormatException();
    }
    final rows = ids.map((id) => photo.lines[id]);
    if (rows.any(
      (row) => row.page != 1 || !(row.confidence >= .5 && row.confidence <= 1),
    )) {
      continue;
    }
    final amount = item[3] as String;
    final printed = pricePattern.allMatches(photo.lines[price].text);
    if (printed.length != 1 || printed.single.group(0) != amount) continue;
    if (price != dish &&
        price != variant &&
        photo.lines[price].text.trim() != amount) {
      continue;
    }
    final title = photo.lines[dish].text.replaceAll(pricePattern, '').trim();
    if (title.isEmpty) continue;
    final text = rows.map((row) => row.text).join(' · ');
    if (pricePattern.allMatches(text).length != 1) continue;
    entries.add(
      MenuEntry(
        text: text,
        section: 'AI',
        page: 1,
        uncertain: true,
        aiSuggested: true,
      ),
    );
  }
  return List.unmodifiable(entries);
}

bool fitsPhotoReading(MenuPhoto photo, {bool detail = photoAiDetailTrial}) =>
    photo.jpeg.isNotEmpty &&
    photo.jpeg.length <= (detail ? 768 * 1024 : 512 * 1024);

bool fitsMenuAnalysis(MenuPhoto photo, {bool detail = photoAiDetailTrial}) =>
    fitsPhotoReading(photo, detail: detail) &&
    photo.lines.isNotEmpty &&
    photo.lines.length <= (detail ? 180 : 120) &&
    photo.lines.every((l) => l.page == 1 && l.text.length <= 200) &&
    utf8.encode(jsonEncode(photo.lines.map((l) => l.text).toList())).length <=
        (detail ? 9600 : 4800);

Future<List<MenuEntry>> analyzeMenu(
  MenuPhoto photo,
  bool Function() current,
) async {
  if (!fitsMenuAnalysis(photo)) throw StateError('unavailable');
  final data = await sendMenuPhoto(
    photo,
    current,
    enabled: const bool.fromEnvironment('MENU_AI_ENABLED'),
  );
  return checkedMenuItems(photo, data['items']);
}

Future<Map> sendMenuPhoto(
  MenuPhoto photo,
  bool Function() current, {
  required bool enabled,
  int schemaVersion = 1,
  String? question,
  List<Object?>? previous,
}) => callFirebaseAi(
  enabled: enabled,
  name: 'analyzeMenu',
  // Allow overhead beyond the 60-second model deadline for photo questions.
  timeout: Duration(seconds: schemaVersion >= 4 && question != null ? 85 : 40),
  isCurrent: current,
  requestId: newSecureId(),
  payload: () => {
    'schemaVersion': schemaVersion,
    if (schemaVersion == 3) 'purpose': 'reading',
    if (schemaVersion >= 4) 'purpose': question == null ? 'read' : 'ask',
    if (schemaVersion < 4) 'lines': [for (final line in photo.lines) line.text],
    if (schemaVersion != 1) 'question': question,
    if (schemaVersion == 2 || schemaVersion == 3) 'previous': previous,
    'consent': true,
    'mimeType': 'image/jpeg',
    'jpegBase64': base64Encode(photo.jpeg),
  },
);
