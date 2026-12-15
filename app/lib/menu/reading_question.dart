import 'menu_document.dart';

/// Legacy replies cite local OCR; photo-only replies provide AI-ordered evidence.
class ReadingAnswer {
  const ReadingAnswer(
    this.kind, {
    this.ids = const [],
    this.lines = const [],
    this.excerpts,
    this.answer,
    this.photoOnly = false,
  });

  final String kind;
  final List<int> ids;
  final List<MenuLine> lines;
  final List<String>? excerpts;
  final String? answer;
  final bool photoOnly;

  String spoken(bool english) {
    if (kind == 'clarify') {
      return english ? 'Which part of the photo do you mean?' : '你想問相入面邊一部分？';
    }
    if (kind == 'unconfirmed') {
      if (photoOnly) {
        return english
            ? 'I couldn’t find clear text. Move closer and retake the photo.'
            : '搵唔到清楚嘅文字，請影近啲再試。';
      }
      return english
          ? 'I could not confirm this from the text. Check the original or retake the photo.'
          : '相中原文未能確認，可以查看原文或重拍。';
    }
    if (excerpts case final text?) {
      return [
        if (answer case final response?) response else ...text,
        if (kind == 'partial')
          english
              ? 'I could only read part of it. Retake the photo to check the rest.'
              : '只讀到呢部分，請重拍睇埋其餘內容。',
      ].join(' ');
    }
    final lead = kind == 'partial'
        ? (english
              ? 'Only part is visible. Retake to check missing text.'
              : '只見到部分內容，請重拍核對缺漏。')
        : (english
              ? 'Relevant visible text. Other details may be missing.'
              : '相關可見原文，可能有遺漏。');
    return [lead, for (final line in lines) _passage(line, english)].join(' ');
  }

  String _passage(MenuLine line, bool english) {
    final centre = line.top + line.height / 2;
    final positions = english
        ? const ['Top', 'Middle', 'Bottom']
        : const ['上方', '中間', '下方'];
    final band = centre < 1 / 3 ? 0 : (centre < 2 / 3 ? 1 : 2);
    return '${positions[band]} · ${line.text}';
  }
}

ReadingAnswer checkedReadingAnswer(
  MenuPhoto photo,
  Object? reply, {
  required bool limited,
}) {
  if (reply is! Map) throw const FormatException();
  final kind = reply['kind'];
  if ((kind == 'clarify' || kind == 'unconfirmed') && reply.length == 1) {
    return ReadingAnswer(kind as String);
  }
  final refs = reply['refs'];
  if ((kind != 'visible' && kind != 'partial') ||
      reply.length != 2 ||
      refs is! List ||
      refs.isEmpty ||
      refs.length > 4) {
    throw const FormatException();
  }
  final seen = <int>{};
  final ids = <int>[];
  for (final id in refs) {
    if (id is! int || id < 0 || id >= photo.lines.length || !seen.add(id)) {
      throw const FormatException();
    }
    final line = photo.lines[id];
    if (line.page != 1 ||
        line.text.trim().isEmpty ||
        !(line.confidence >= 0 && line.confidence <= 1) ||
        !(line.top >= 0 &&
            line.height > 0 &&
            line.top + line.height <= 1.001)) {
      throw const FormatException();
    }
    if (line.confidence < .5) continue;
    ids.add(id);
  }
  if (ids.isEmpty) return const ReadingAnswer('unconfirmed');
  return ReadingAnswer(
    limited || ids.length != refs.length ? 'partial' : kind as String,
    ids: List.unmodifiable(ids),
    lines: List.unmodifiable(ids.map((id) => photo.lines[id])),
  );
}

bool _boundedText(Object? value, int limit) =>
    value is String &&
    value.isNotEmpty &&
    value == value.trim() &&
    value.length <= limit &&
    !RegExp(r'[\p{Cc}\p{Cf}]', unicode: true).hasMatch(value);

ReadingAnswer checkedPhotoReading(
  Object? reply, {
  bool asking = false,
  bool full = false,
}) {
  final longRead = full || asking;
  if (reply is! Map) throw const FormatException();
  final kind = reply['kind'];
  if ((kind == 'clarify' || kind == 'unconfirmed') && reply.length == 1) {
    return ReadingAnswer(kind as String, photoOnly: true);
  }
  final excerpts = reply['excerpts'];
  final answer = reply['answer'];
  if ((kind != 'visible' && kind != 'partial') ||
      reply.length != (asking ? 3 : 2) ||
      (asking && !_boundedText(answer, 1200)) ||
      excerpts is! List ||
      excerpts.isEmpty ||
      excerpts.length > (longRead ? 64 : 6) ||
      excerpts.any((text) => !_boundedText(text, 120))) {
    throw const FormatException();
  }
  final passages = excerpts.cast<String>();
  if (passages.fold(0, (sum, text) => sum + text.length) >
      (longRead ? 3600 : 360)) {
    throw const FormatException();
  }
  return ReadingAnswer(
    kind as String,
    excerpts: List.unmodifiable(passages),
    answer: asking ? answer as String : null,
    photoOnly: true,
  );
}
