import 'dart:typed_data';

const photoAiDetailTrial = bool.fromEnvironment('PHOTO_AI_DETAIL_TRIAL');
const photoAiMaxJpegBytes = photoAiDetailTrial ? 768 * 1024 : 512 * 1024;

MenuPhoto? menuPhotoFromJpeg(
  Uint8List? jpeg,
  int pages, {
  List<MenuLine> lines = const [],
}) =>
    pages == 1 &&
        jpeg != null &&
        jpeg.isNotEmpty &&
        jpeg.length <= photoAiMaxJpegBytes
    ? (jpeg: jpeg, lines: List.unmodifiable(lines))
    : null;

const menuParserVersion = '2026-12-14.layout-pairing.1';

class MenuLine {
  const MenuLine({
    required this.text,
    required this.page,
    required this.left,
    required this.top,
    required this.width,
    required this.height,
    required this.confidence,
  });
  final String text;
  final int page;
  final double left, top, width, height, confidence;
  factory MenuLine.fromMap(Map<dynamic, dynamic> m) => MenuLine(
    text: (m['text'] as String).trim(),
    page: (m['page'] as num).toInt(),
    left: (m['left'] as num).toDouble(),
    top: (m['top'] as num).toDouble(),
    width: (m['width'] as num).toDouble(),
    height: (m['height'] as num).toDouble(),
    confidence: (m['confidence'] as num).toDouble(),
  );
}

class MenuEntry {
  const MenuEntry({
    required this.text,
    required this.section,
    required this.page,
    required this.uncertain,
    this.unpairedPrices = const [],
    this.aiSuggested = false,
  });
  final String text, section;
  final int page;
  final bool uncertain;
  final bool aiSuggested;
  // Available for manual review only. Never put these in searchable dish text
  // or auto-read them as a price for this dish.
  final List<String> unpairedPrices;
  List<String> get prices =>
      pricePattern.allMatches(text).map((m) => m.group(0)!.trim()).toList();
  String get name {
    final m = pricePattern.firstMatch(text);
    return m != null && m.start > 0
        ? text.substring(0, m.start).replaceAll(RegExp(r'[.．…\s]+$'), '').trim()
        : text;
  }

  String get spoken => aiSuggested
      ? 'AI 配對待核對。$text。'
      : prices.isEmpty
      ? '$text。未能確認價錢。'
      : '標示內容：$text。${prices.length > 1 ? "包含多個價格，請核對相應選項。" : ""}${uncertain ? "文字可能有誤，請核對原文或重拍。" : ""}';
}

final pricePattern = RegExp(
  r'(?:HK\s*[\$＄﹩]|港幣\s*|[\$＄﹩])\s*\d+(?:[.,]\d{1,2})?(?:\s*(?:起|元|圓|蚊))?|\d+(?:[.,]\d{1,2})?\s*(?:元|圓|蚊)',
  caseSensitive: false,
);
final _priceSpacing = RegExp(r'[\s.．…]');
bool _priceOnly(String s) =>
    pricePattern.hasMatch(s) &&
    s.replaceAll(pricePattern, '').replaceAll(_priceSpacing, '').isEmpty;

typedef MenuPhoto = ({Uint8List jpeg, List<MenuLine> lines});

class MenuDocument {
  const MenuDocument({
    required this.entries,
    required this.original,
    required this.pages,
    required this.truncated,
    this.warnings = const [],
    this.diagnostics = '',
    this.readingLines = const [],
    this.readingLimited = false,
    this.menuUnavailable = false,
    this.photo,
    this.readingPhoto,
  });
  final MenuPhoto? photo, readingPhoto;
  final List<String> warnings;
  final List<MenuLine> readingLines;
  final bool readingLimited, menuUnavailable;
  final String diagnostics;
  final List<MenuEntry> entries;
  final String original;
  final int pages;
  final bool truncated;
  List<String> get sections => entries.map((e) => e.section).toSet().toList();
  List<MenuEntry> search(String query, {String? section}) {
    final q = normalizeMenuText(query);
    return entries
        .where(
          (e) =>
              (section == null || e.section == section) &&
              (q.isEmpty || normalizeMenuText(e.text).contains(q)),
        )
        .toList();
  }
}

String normalizeMenuText(String s) => s
    .toLowerCase()
    .replaceAll('饭', '飯')
    .replaceAll('面', '麵')
    .replaceAll(RegExp(r'[\s\p{P}\p{S}]', unicode: true), '');
String menuQueryFromSpeech(String s) {
  var q = normalizeMenuText(s)
      .replaceAll('请', '請')
      .replaceAll('吗', '嗎')
      .replaceAll('钱', '錢')
      .replaceAll('价', '價')
      .replaceAll('饮', '飲')
      .replaceAll('唔该', '唔該');
  for (final prefix in [
    '唔該',
    '請問',
    '麻煩',
    '幫我搵吓',
    '幫我搵',
    '幫我找',
    '我想食',
    '我想吃',
    '我想飲',
    '我想喝',
    '我想要',
    '我要',
    '有沒有',
    '有冇',
    '想食',
    '想吃',
  ]) {
    if (q.startsWith(prefix)) q = q.substring(prefix.length).trim();
  }
  return q
      .replaceAll(RegExp(r'(?:幾多錢|幾錢|多少錢|價錢|可以食)?[呀啊啦嗎呢喎。？！?!\s]*$'), '')
      .trim();
}

MenuDocument parseMenu(
  List<MenuLine> source, {
  required int pages,
  bool truncated = false,
  List<String> warnings = const [],
  String engineVersion = 'unknown',
  List<MenuLine> readingLines = const [],
  bool readingLimited = false,
  bool menuUnavailable = false,
  Uint8List? menuImage,
  Uint8List? readingImage,
}) {
  final valid = source
      .where(
        (l) =>
            l.text.isNotEmpty &&
            l.left.isFinite &&
            l.top.isFinite &&
            l.width.isFinite &&
            l.height.isFinite &&
            l.confidence.isFinite &&
            l.width > 0 &&
            l.height > 0,
      )
      .toList();
  final canonical = valid
      .map(
        (l) => MenuLine(
          text: _priceCharacters(l.text),
          page: l.page,
          left: l.left,
          top: l.top,
          width: l.width,
          height: l.height,
          confidence: l.confidence,
        ),
      )
      .toList();
  final cleaned = _removeCoveredMenuFragments(canonical);
  final lines = _joinMenuFragments(_joinPriceFragments(cleaned));
  final pricesOnly = lines.where((line) => _priceOnly(line.text)).toSet();
  final priceColumns = _menuPriceColumns(pricesOnly);
  final groups = _menuOptionGroups(lines, pricesOnly, priceColumns);
  final groupsByOption = {
    for (final group in groups)
      for (final option in group.options) option: group,
  };
  final priceCandidates = <MenuLine, List<MenuLine>>{};
  // Pair only a price to its single unambiguous neighbouring text on the left.
  for (final price in pricesOnly) {
    final nearbyGroups = groupsByOption.entries
        .where((entry) => _nearOptionPrice(entry.key, price, priceColumns))
        .map((entry) => entry.value)
        .toSet();
    final candidates = lines
        .where(
          (l) =>
              l.page == price.page &&
              // Tall vertical OCR boxes can span several dish rows.
              l.height <= price.height * 3 &&
              price.height <= l.height * 3 &&
              _samePriceColumn(
                l,
                price,
                priceColumns[price.page] ?? const [],
              ) &&
              !nearbyGroups.any(
                (group) => group.title == l || group.details.contains(l),
              ) &&
              !pricePattern.hasMatch(l.text) &&
              !_menuConflict.hasMatch(l.text.trim()) &&
              !_menuHeadings.contains(_menuHeading(l.text)) &&
              (!_menuCode.hasMatch(l.text.trim()) ||
                  groupsByOption.containsKey(l)) &&
              (price.left - l.left - l.width) >= -0.01 &&
              (price.left - l.left - l.width) <=
                  (l.height >= .025 ? .60 : .20) &&
              _sameMenuRow(l, price),
        )
        .toList();
    // A price printed midway beside a numbered list may apply to the whole
    // bracketed set. Never attach it only to the middle dish.
    final eligible = candidates
        .where(
          (l) =>
              !_numbered(l.text) ||
              !lines.any(
                (n) =>
                    n != l &&
                    n.page == l.page &&
                    _numbered(n.text) &&
                    (n.left - l.left).abs() < .06 &&
                    (n.top - l.top).abs() < l.height * 2.5 &&
                    !pricesOnly.any(
                      (p) =>
                          p.page == n.page &&
                          p.left > n.left + n.width &&
                          (p.top + p.height / 2 - n.top - n.height / 2).abs() <
                              n.height * .6,
                    ),
              ),
        )
        .toList();
    if (eligible.length == 1 &&
        (!groupsByOption.containsKey(eligible.single) ||
            _nearOptionPrice(eligible.single, price, priceColumns))) {
      (priceCandidates[eligible.single] ??= []).add(price);
    }
  }
  // Check the reverse association before consuming anything. Separate amounts
  // beside a dish can be unlabelled size options or competing OCR readings.
  final paired = <MenuLine, String>{};
  final unpaired = <MenuLine, List<String>>{};
  final consumed = <MenuLine>{};
  for (final MapEntry(key: dish, value: prices) in priceCandidates.entries) {
    final amounts = prices
        .expand((price) => pricePattern.allMatches(price.text))
        .map((match) => match.group(0)!.trim())
        .toList();
    if (prices.length != 1 || amounts.length != 1) {
      unpaired[dish] = List.unmodifiable(amounts);
      continue;
    }
    paired[dish] = '${dish.text} ${prices.single.text}';
    consumed.add(prices.single);
  }
  bool uncertain(MenuLine line) =>
      line.confidence < .5 ||
      (priceCandidates[line]?.any((price) => price.confidence < .5) ?? false);

  final grouped = <MenuLine, MenuEntry>{};
  for (final group in groups) {
    final variantPrices = <String, Set<String>>{};
    for (final option in group.options) {
      final label = _optionLabel(option.text);
      final amounts = variantPrices.putIfAbsent(label, () => <String>{});
      for (final match in pricePattern.allMatches(
        paired[option] ?? option.text,
      )) {
        amounts.add(
          match
              .group(0)!
              .replaceAll(RegExp(r'[＄﹩]'), r'$')
              .replaceAll(RegExp(r'\s'), ''),
        );
      }
      amounts.addAll(unpaired[option] ?? const []);
    }
    final description = variantPrices.entries
        .map((entry) {
          final name = entry.key;
          if (entry.value.length == 1 &&
              !group.options.any(
                (option) =>
                    _optionLabel(option.text) == name &&
                    unpaired.containsKey(option),
              )) {
            return '$name ${entry.value.single}';
          }
          final conflict = entry.value.length > 1 ? '，辨識有分歧，請重拍' : '';
          return '$name價錢未能確認$conflict';
        })
        .join('；');
    final title = group.title;
    grouped[title] = MenuEntry(
      text: [
        title.text,
        description,
        ...group.details.map((line) => line.text),
      ].join('。'),
      section: title.text,
      page: title.page,
      unpairedPrices: List.unmodifiable({
        for (final option in group.options)
          ...(unpaired[option] ?? const <String>[]),
      }),
      uncertain: [title, ...group.options, ...group.details].any(uncertain),
    );
    consumed.addAll([...group.options, ...group.details]);
  }
  final result = <MenuEntry>[];
  final sections = <String, String>{};
  final multiColumn =
      lines.any((l) => l.left >= 0.5) &&
      lines.any((l) => l.left < 0.3 && l.width < 0.45);
  lines.sort((a, b) {
    final page = a.page.compareTo(b.page);
    if (page != 0) return page;
    if (multiColumn) {
      final col = (a.left >= 0.5 ? 1 : 0).compareTo(b.left >= 0.5 ? 1 : 0);
      if (col != 0) return col;
    }
    final y = a.top.compareTo(b.top);
    return y != 0 ? y : a.left.compareTo(b.left);
  });
  for (final line in lines) {
    if (consumed.contains(line)) continue;
    if (grouped.containsKey(line)) {
      result.add(grouped[line]!);
      continue;
    }
    final key = '${line.page}:${multiColumn && line.left >= 0.5 ? 1 : 0}';
    final clean = _menuHeading(line.text);
    if (_menuHeadings.contains(clean)) {
      sections[key] = clean;
      continue;
    }
    result.add(
      MenuEntry(
        text: paired[line] ?? line.text,
        unpairedPrices: unpaired[line] ?? const [],
        section: pricesOnly.contains(line) ? '未分類文字' : sections[key] ?? '未分類文字',
        page: line.page,
        uncertain: uncertain(line),
      ),
    );
  }
  return MenuDocument(
    readingPhoto: menuPhotoFromJpeg(readingImage, pages, lines: readingLines),
    photo: !truncated && !menuUnavailable && valid.isNotEmpty
        ? menuPhotoFromJpeg(menuImage, pages, lines: valid)
        : null,
    entries: result,
    original: valid.map((l) => '第 ${l.page} 頁：${l.text}').join('\n'),
    diagnostics:
        'OCR 版本：$engineVersion\n配對版本：$menuParserVersion\n已配對價錢段數：${result.where((e) => e.prices.isNotEmpty && !_priceOnly(e.text)).length}\n原始文字段數：${valid.length}\n完整價錢標記：${lines.fold<int>(0, (n, l) => n + pricePattern.allMatches(l.text).length)}\n未帶貨幣符號的數字段數：${lines.where((l) => RegExp(r"^\d+(?:[.,]\d{1,2})?$").hasMatch(l.text.trim())).length}\n'
        '${valid.map((l) => "第 ${l.page} 頁 x=${l.left.toStringAsFixed(3)} y=${l.top.toStringAsFixed(3)} w=${l.width.toStringAsFixed(3)} h=${l.height.toStringAsFixed(3)}：${l.text}").join("\n")}',
    pages: pages,
    truncated: truncated,
    warnings: warnings,
    readingLines: List.unmodifiable(readingLines),
    readingLimited: readingLimited,
    menuUnavailable: menuUnavailable,
  );
}

const _menuHeadings = {
  '早餐',
  '午餐',
  '下午茶',
  '晚餐',
  '飲品',
  '飲料',
  '小食',
  '套餐',
  '飯類',
  '麵類',
  '甜品',
  '主食',
  '飯餐',
  '粉麵',
  '熱飲',
  '凍飲',
};

String _menuHeading(String text) => text.replaceAll(RegExp(r'[\s：:]'), '');

String _optionLabel(String text) => text
    .replaceAll(pricePattern, '')
    .replaceFirst(RegExp(r'[\s.．…:：]+$'), '')
    .trim();

bool _numbered(String text) => RegExp(r'^\s*\d+[.．、，,]').hasMatch(text);
final _menuCode = RegExp(r'^[A-Z]$');
final _menuConflict = RegExp(r'^價錢辨識有分歧');
final _menuCurrency = RegExp(r'^(?:HK\s*)?[$＄﹩]$', caseSensitive: false);
final _menuLetters = RegExp(r'\p{L}', unicode: true);
final _menuNumber = RegExp(r'^\d+(?:[.,]\d{1,2})?$');

bool _menuDetail(MenuLine line, MenuLine title) {
  if (line.height > title.height * .92) return false;
  final text = line.text;
  if (!pricePattern.hasMatch(text)) {
    return RegExp(r'^[（(].+[）)]$|[/／].*[/／]').hasMatch(text);
  }
  return RegExp(
    r'^[（(].*(?:加\s*[$＄﹩]|extra\s*[$＄﹩]|\+\s*[$＄﹩]).*[）)]$',
    caseSensitive: false,
  ).hasMatch(text);
}

double _menuMidY(MenuLine line) => line.top + line.height / 2;

bool _sameMenuRow(MenuLine a, MenuLine b) =>
    (_menuMidY(a) - _menuMidY(b)).abs() <=
    (a.height > b.height ? a.height : b.height) * .6;

bool _nearOptionPrice(
  MenuLine option,
  MenuLine price,
  Map<int, List<List<MenuLine>>> columns,
) {
  final gap = price.left - option.left - option.width;
  return option.page == price.page &&
      option.height <= price.height * 3 &&
      price.height <= option.height * 3 &&
      gap >= -.01 &&
      gap <= option.height * 2.6 &&
      _sameMenuRow(option, price) &&
      _samePriceColumn(option, price, columns[option.page] ?? const []);
}

List<({MenuLine title, List<MenuLine> options, List<MenuLine> details})>
_menuOptionGroups(
  List<MenuLine> lines,
  Set<MenuLine> pricesOnly,
  Map<int, List<List<MenuLine>>> priceColumns,
) {
  final textLines =
      lines
          .where(
            (line) =>
                !pricesOnly.contains(line) &&
                !_menuConflict.hasMatch(line.text.trim()) &&
                !_menuNumber.hasMatch(line.text.trim()) &&
                !_menuCurrency.hasMatch(line.text.trim()),
          )
          .toList()
        ..sort((a, b) => a.top.compareTo(b.top));
  final groups =
      <({MenuLine title, List<MenuLine> options, List<MenuLine> details})>[];
  final used = <MenuLine>{};
  for (final title in textLines) {
    if (used.contains(title) ||
        pricePattern.hasMatch(title.text) ||
        _numbered(title.text) ||
        _menuCode.hasMatch(title.text.trim()) ||
        !_menuLetters.hasMatch(title.text) ||
        _menuHeadings.contains(_menuHeading(title.text))) {
      continue;
    }
    final pageLines = textLines.where((line) => line.page == title.page);
    final right = title.left + title.width;
    // A new text row on the left ends the block. Only explicit continuations
    // (lists and parenthesized notes) may sit inside the block.
    final next = pageLines
        .where(
          (line) =>
              line.top >= title.top + title.height * .65 &&
              line.left < right + .09 &&
              !_menuCode.hasMatch(line.text.trim()) &&
              !_menuDetail(line, title),
        )
        .firstOrNull;
    final bottom = next?.top ?? 1.0;
    final limit = title.top + title.height * 6;
    final options = pageLines.where((line) {
      final label = _optionLabel(line.text);
      return !used.contains(line) &&
          line.left >= right + .09 &&
          (next == null ||
              _menuMidY(line) < _menuMidY(next) - next.height * .5) &&
          line.top <= limit &&
          line.top >= title.top - title.height * .5 &&
          line.height <= title.height * 1.2 &&
          !_menuDetail(line, title) &&
          !_menuHeadings.contains(_menuHeading(line.text)) &&
          !_numbered(line.text) &&
          _menuLetters.hasMatch(label) &&
          label.length <= 16;
    }).toList();
    if (options.isEmpty ||
        options.any((line) => (line.left - options.first.left).abs() > .035)) {
      continue;
    }
    final first = options.first;
    if ((_menuMidY(first) - _menuMidY(title)).abs() > title.height * 1.5 ||
        pricesOnly.any(
          (price) =>
              price.page == title.page &&
              price.left >= right - .01 &&
              price.left + price.width <= first.left + .01 &&
              (_menuMidY(price) - _menuMidY(title)).abs() <= title.height * .6,
        )) {
      continue;
    }
    final nearbyReadings = options.every((line) => _sameMenuRow(line, first));
    final overlappingReadings =
        nearbyReadings &&
        options.every(
          (line) => _optionLabel(line.text) == _optionLabel(first.text),
        ) &&
        options
                .expand((line) => pricePattern.allMatches(line.text))
                .map((match) => match.group(0))
                .toSet()
                .length >
            1;
    // A column of full-size dishes can share the same alignment. Require
    // subordinate type for price attribution, except to surface OCR conflicts.
    final smaller = options.every((line) => line.height <= title.height * .88);
    if (!overlappingReadings && (!smaller || !_sameMenuRow(title, first))) {
      continue;
    }
    if (pageLines.any(
      (line) =>
          line != title &&
          line.left < first.left &&
          line.left + line.width <= first.left &&
          !_menuCode.hasMatch(line.text.trim()) &&
          !_menuDetail(line, title) &&
          (_menuMidY(line) - _menuMidY(title)).abs() < title.height * .6,
    )) {
      continue;
    }
    if (!options.any(
      (line) =>
          pricePattern.hasMatch(line.text) ||
          pricesOnly.any(
            (price) => _nearOptionPrice(line, price, priceColumns),
          ),
    )) {
      continue;
    }
    final details = pageLines
        .where(
          (line) =>
              line.top > title.top + title.height * .65 &&
              line.top < bottom &&
              _menuMidY(line) <= _menuMidY(options.last) + title.height &&
              (line.left - title.left).abs() <= .08 &&
              line.left + line.width < first.left &&
              _menuDetail(line, title),
        )
        .toList();
    // A wide gutter can separate two independent columns. Require a
    // continuation on the title's side before grouping across that gutter.
    if (details.isEmpty && first.left - right > title.height * 4) continue;
    groups.add((title: title, options: options, details: details));
    used.addAll([...options, ...details]);
  }
  return groups;
}

// Some spaced Chinese rows arrive as individual glyphs. Only join short glyph
// fragments on one baseline; full dish names remain separate to avoid guessing.
List<MenuLine> _joinMenuFragments(List<MenuLine> source) {
  final remaining = source.toList()..sort((a, b) => a.left.compareTo(b.left));
  final result = <MenuLine>[];
  while (remaining.isNotEmpty) {
    var current = remaining.removeAt(0);
    if (RegExp(r'^[\u3400-\u9fff]+$').hasMatch(current.text)) {
      final fragments = <MenuLine>[current];
      while (true) {
        final matches = remaining
            .where(
              (n) =>
                  n.page == current.page &&
                  RegExp(r'^[\u3400-\u9fff]+$').hasMatch(n.text) &&
                  (n.text.length <= 2 || current.text.length <= 2) &&
                  (n.top + n.height / 2 - current.top - current.height / 2)
                          .abs() <
                      current.height * .4 &&
                  n.left >= current.left + current.width - .005 &&
                  n.left - current.left - current.width < .025,
            )
            .toList();
        if (matches.isEmpty) break;
        final next = matches.first;
        fragments.add(next);
        remaining.remove(next);
        current = next;
      }
      if (fragments.length > 1) {
        final first = fragments.first;
        current = MenuLine(
          text: fragments.map((l) => l.text).join(),
          page: first.page,
          left: first.left,
          top: first.top,
          width: current.left + current.width - first.left,
          height: first.height,
          confidence: fragments
              .map((l) => l.confidence)
              .reduce((a, b) => a < b ? a : b),
        );
      }
    }
    result.add(current);
  }
  return result;
}

// Normalise numeric glyphs without changing OCR letters such as S/O into money.
String _priceCharacters(String text) => String.fromCharCodes(
  text.runes.map(
    (c) => c >= 0xff10 && c <= 0xff19
        ? c - 0xfee0
        : c == 0xff0e
        ? 0x2e
        : c,
  ),
);

List<MenuLine> _joinPriceFragments(List<MenuLine> lines) {
  final consumed = <MenuLine>{};
  final joined = <MenuLine>[];
  final number = RegExp(r'^\d{1,4}(?:[.,]\d{1,2})?$');
  bool adjacent(MenuLine symbol, MenuLine value) =>
      symbol.page == value.page &&
      value.left >= symbol.left + symbol.width - .005 &&
      value.left - symbol.left - symbol.width <= .035 &&
      (value.top + value.height / 2 - symbol.top - symbol.height / 2).abs() <=
          (value.height > symbol.height ? value.height : symbol.height) * .6;
  for (final symbol in lines.where(
    (l) => _menuCurrency.hasMatch(l.text.trim()),
  )) {
    final candidates = lines
        .where(
          (l) =>
              !consumed.contains(l) &&
              number.hasMatch(l.text.trim()) &&
              adjacent(symbol, l),
        )
        .toList();
    if (candidates.length != 1) continue;
    final value = candidates.single;
    // Two possible symbols for one amount are also ambiguous.
    if (lines
            .where(
              (s) =>
                  _menuCurrency.hasMatch(s.text.trim()) && adjacent(s, value),
            )
            .length !=
        1) {
      continue;
    }
    consumed.addAll([symbol, value]);
    final top = symbol.top < value.top ? symbol.top : value.top;
    final bottom = symbol.top + symbol.height > value.top + value.height
        ? symbol.top + symbol.height
        : value.top + value.height;
    joined.add(
      MenuLine(
        text: '${symbol.text.trim()}${value.text.trim()}',
        page: symbol.page,
        left: symbol.left,
        top: top,
        width: value.left + value.width - symbol.left,
        height: bottom - top,
        confidence: symbol.confidence < value.confidence
            ? symbol.confidence
            : value.confidence,
      ),
    );
  }
  return [...lines.where((l) => !consumed.contains(l)), ...joined];
}

// Multi-pass OCR can return both a complete line and the glyphs inside it.
// Remove only geometry-covered readings whose text is actually contained;
// conflicting text remains available for ambiguity handling and raw diagnostics.
List<MenuLine> _removeCoveredMenuFragments(List<MenuLine> lines) {
  double area(MenuLine l) => l.width * l.height;
  double overlap(MenuLine a, MenuLine b) {
    final left = a.left > b.left ? a.left : b.left;
    final top = a.top > b.top ? a.top : b.top;
    final right = a.left + a.width < b.left + b.width
        ? a.left + a.width
        : b.left + b.width;
    final bottom = a.top + a.height < b.top + b.height
        ? a.top + a.height
        : b.top + b.height;
    return right > left && bottom > top ? (right - left) * (bottom - top) : 0;
  }

  return lines
      .where(
        (small) => !lines.any((large) {
          if (identical(small, large) ||
              small.page != large.page ||
              large.height > small.height * 2 ||
              small.height > large.height * 2) {
            return false;
          }
          final a = normalizeMenuText(small.text),
              b = normalizeMenuText(large.text);
          final smallPrices = pricePattern
              .allMatches(small.text)
              .map((m) => normalizeMenuText(m.group(0)!))
              .toSet();
          final largePrices = pricePattern
              .allMatches(large.text)
              .map((m) => normalizeMenuText(m.group(0)!))
              .toSet();
          if (!largePrices.containsAll(smallPrices)) {
            return false;
          }
          if (a.isEmpty ||
              !b.contains(a) ||
              overlap(small, large) / area(small) < .65) {
            return false;
          }
          if (a == b) {
            // Stable tie breaking retains one duplicate, not zero.
            return area(large) > area(small) * 1.01 ||
                ((area(large) - area(small)).abs() <= area(small) * .01 &&
                    lines.indexOf(large) < lines.indexOf(small));
          }
          return large.width > small.width * 1.25;
        }),
      )
      .toList();
}

// Infer repeated price columns, instead of assuming every menu has two columns.
// At least three distinct rows establish a column; a single shared/bracketed
// price cannot create a boundary. The raw OCR remains unchanged.
Map<int, List<List<MenuLine>>> _menuPriceColumns(Iterable<MenuLine> lines) {
  final result = <int, List<List<MenuLine>>>{};
  for (final page in lines.map((l) => l.page).toSet()) {
    final amounts = lines.where((l) => l.page == page).toList()
      ..sort((a, b) => (a.left + a.width / 2).compareTo(b.left + b.width / 2));
    final groups = <List<MenuLine>>[];
    for (final value in amounts) {
      final centre = value.left + value.width / 2;
      if (groups.isEmpty ||
          (centre - groups.last.first.left - groups.last.first.width / 2)
                  .abs() >
              .085) {
        groups.add([value]);
      } else {
        groups.last.add(value);
      }
    }
    result[page] = groups
        .where((g) => g.map((l) => (l.top * 500).round()).toSet().length >= 3)
        .toList();
  }
  return result;
}

bool _samePriceColumn(
  MenuLine text,
  MenuLine price,
  List<List<MenuLine>> columns,
) {
  if (columns.length < 2) return true;
  for (final prior in columns) {
    final centre =
        prior.map((l) => l.left + l.width / 2).reduce((a, b) => a + b) /
        prior.length;
    if (price.left - centre > .10) {
      final boundary = prior
          .map((l) => l.left + l.width)
          .reduce((a, b) => a > b ? a : b);
      if (text.left < boundary - .01) return false;
    }
  }
  return true;
}
