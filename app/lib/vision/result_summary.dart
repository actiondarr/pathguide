import 'detection.dart';
import 'labels.dart';
import 'frame_region.dart';

/// Describe only supported, sufficiently confident classes. No distance,
/// escalator direction, safety or instance-count inference comes from boxes.
String resultSummary(
  List<Detection> detections, {
  required double minScore,
  bool simulated = false,
}) {
  final labels = <(int, FrameRegion), Label>{};
  for (final detection in detections) {
    final label = labelOf(detection.id);
    if (label != null &&
        label.announced &&
        detection.score.isFinite &&
        detection.score <= 1 &&
        detection.score >= minScore) {
      labels[(label.id, FrameRegion.of(detection))] = label;
    }
  }
  final sorted = labels.entries.toList()
    ..sort((a, b) {
      final priority = a.value.priority.compareTo(b.value.priority);
      if (priority != 0) return priority;
      final id = a.key.$1.compareTo(b.key.$1);
      return id != 0 ? id : a.key.$2.index.compareTo(b.key.$2.index);
    });
  final prefix = simulated ? '模擬結果：' : '';
  if (sorted.isEmpty) return '$prefix暫未辨識到支援的物件';
  return '$prefix辨識到：${sorted.map((entry) => entry.key.$2.zh + entry.value.nameZh).join('、')}';
}
