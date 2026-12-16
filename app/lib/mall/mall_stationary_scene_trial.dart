import 'dart:typed_data';

import 'package:flutter/foundation.dart';

/// One explicitly consented snapshot in a stationary engineering session.
/// The UI must suspend direction cues and require new localisation to resume.
/// A snapshot description is historical, never current position or clearance.
class MallStationarySceneTrial extends ChangeNotifier {
  MallStationarySceneTrial({
    required this.capture,
    required this.describe,
    required this.available,
  });

  final Future<Uint8List?> Function() capture;
  final Future<String?> Function(Uint8List, bool Function()) describe;
  final bool Function() available;

  bool active = false, busy = false, attempted = false, failed = false;
  bool _disposed = false;
  int _epoch = 0;
  int get generation => _epoch;
  String? description;

  bool _current(int epoch) =>
      !_disposed && active && available() && epoch == _epoch;

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  bool open() {
    if (_disposed || active || busy || !available()) return false;
    ++_epoch;
    active = true;
    attempted = false;
    failed = false;
    description = null;
    _changed();
    return true;
  }

  Future<void> submitWithConsent() async {
    if (_disposed || !active || busy || attempted || !available()) return;
    final epoch = _epoch;
    busy = true;
    attempted = true;
    _changed();
    try {
      final photo = await capture();
      if (!_current(epoch)) return;
      if (photo == null || photo.isEmpty) {
        failed = true;
        return;
      }
      final text = await describe(photo, () => _current(epoch));
      if (_current(epoch)) {
        failed = text == null || text.trim().isEmpty;
        description = failed ? null : text;
      }
    } catch (_) {
      if (_current(epoch)) failed = true;
    } finally {
      // Even after close, don't open another session until the old work drains.
      busy = false;
      _changed();
    }
  }

  void close() {
    ++_epoch;
    active = false;
    attempted = false;
    failed = false;
    description = null;
    _changed();
  }

  @override
  void dispose() {
    _disposed = true;
    ++_epoch;
    description = null;
    super.dispose();
  }
}
