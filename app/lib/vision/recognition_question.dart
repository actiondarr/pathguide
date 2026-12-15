import 'detection.dart';
import 'frame_region.dart';
import 'labels.dart';
import 'result_summary.dart';

/// A closed set of local queries. No free-form text reaches speech or feedback.
class RecognitionQuestion {
  const RecognitionQuestion({this.region, this.label});
  final FrameRegion? region;
  final Label? label;

  static RecognitionQuestion? parse(String raw) {
    if (raw.length > 120) return null;
    final en = raw
        .toLowerCase()
        .replaceAll(RegExp(r"[?.!']"), '')
        .trim()
        .replaceAll(RegExp(r'\s+'), ' ');
    final side = RegExp(
      r'^(?:what is|whats)(?: on| in)?(?: the)? (left|right|center|centre)$',
    ).firstMatch(en);
    if (side != null) {
      return RecognitionQuestion(
        region: switch (side[1]) {
          'left' => FrameRegion.left,
          'right' => FrameRegion.right,
          _ => FrameRegion.center,
        },
      );
    }
    final text = raw.replaceAll(RegExp(r'[\s，。！？、,.?!]'), '');
    final location = RegExp(
      r'^(?:畫面|鏡頭|前面|眼前)?(左邊|左面|右邊|右面|中央|中間)?(?:有咩|有乜|有什麼|睇到咩|見到咩)(?:嘢|野|物件)?(?:呀|啊)?$',
    ).firstMatch(text);
    if (location != null) {
      return RecognitionQuestion(
        region: switch (location[1]) {
          '左邊' || '左面' => FrameRegion.left,
          '右邊' || '右面' => FrameRegion.right,
          '中央' || '中間' => FrameRegion.center,
          _ => null,
        },
      );
    }
    for (final label in kLabels.where((v) => v.announced)) {
      final englishName = label.nameEn.replaceAll('_', ' ');
      if (en == englishName ||
          en == 'where is the $englishName' ||
          en == 'where is $englishName') {
        return RecognitionQuestion(label: label);
      }
      final name = label.nameZh;
      if (text == name ||
          text == '有冇$name' ||
          RegExp(
            '^${RegExp.escape(name)}(?:喺|係|在)?(?:邊|邊度|邊邊|邊個位|哪裡|哪裏)(?:呀|啊)?\$',
          ).hasMatch(text)) {
        return RecognitionQuestion(label: label);
      }
    }
    return null;
  }

  String answer(
    List<Detection> detections, {
    required double threshold,
    required bool english,
  }) {
    final found = <String>{};
    final objects =
        frameObjects(
          recognitionEvidence(detections, threshold),
          minScore: threshold,
        )..sort((a, b) {
          final priority = a.label.priority.compareTo(b.label.priority);
          if (priority != 0) return priority;
          return b.score.compareTo(a.score);
        });
    for (final object in objects) {
      final type = object.label;
      if (label != null && label != type) continue;
      final side = object.region;
      if (region != null && region != side) continue;
      final position = side == FrameRegion.unknown
          ? (english ? 'Position unclear, ' : '畫面位置未能確定，')
          : (english ? side.en : side.zh);
      found.add(
        position + (english ? type.nameEn.replaceAll('_', ' ') : type.nameZh),
      );
    }
    if (found.isEmpty) {
      return english
          ? 'No matching object detected. The path may still be obstructed.'
          : '暫未辨識到符合嘅物件，唔代表前面暢通。';
    }
    return found.take(3).join(english ? '. ' : '。');
  }
}

/// Only known, announced classes with valid in-frame boxes count as evidence.
List<Detection> recognitionEvidence(
  List<Detection> detections,
  double threshold,
) => detections.where((d) {
  final rect = d.normalizedRect;
  return labelOf(d.id)?.announced == true &&
      d.score.isFinite &&
      d.score >= threshold &&
      d.score <= 1 &&
      rect.isFinite &&
      !rect.isEmpty &&
      rect.left >= 0 &&
      rect.top >= 0 &&
      rect.right <= 1 &&
      rect.bottom <= 1;
}).toList();

/// Compare local boxes only while an AI interpretation is pending. Keep the
/// initial evidence as the reference so successive small shifts cannot drift.
bool sameRecognitionView(List<Detection> before, List<Detection> after) {
  if (before.length != after.length) return false;
  final unmatched = after.toList();
  for (final original in before) {
    final match = unmatched.indexWhere(
      (candidate) =>
          candidate.id == original.id &&
          FrameRegion.of(candidate) == FrameRegion.of(original) &&
          (candidate.cx - original.cx).abs() <= .08 &&
          (candidate.cy - original.cy).abs() <= .08 &&
          (candidate.w - original.w).abs() <= .08 &&
          (candidate.h - original.h).abs() <= .08,
    );
    if (match < 0) return false;
    unmatched.removeAt(match);
  }
  return true;
}
