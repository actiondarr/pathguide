import 'dart:async';

import 'package:flutter/foundation.dart';

import '../route_memory/route_observation_source.dart';

/// Debug engineering controller, isolated from MallNavigation. A successful
/// detector frame is never location evidence, an obstacle alert, or a safe path.
class MallEnvironmentTrial extends ChangeNotifier {
  MallEnvironmentTrial({
    required this.prepare,
    required this.recognize,
    required this.now,
    required this.available,
    required this.threshold,
  });

  final Future<bool> Function() prepare;
  final Future<SharedRouteRecognitionFrame?> Function(double) recognize;
  final Duration Function() now;
  final bool Function() available;
  final double Function() threshold;

  static const lifetime = Duration(seconds: 1);
  static const minimumInterval = Duration(milliseconds: 1500);
  bool requested = false, ready = false, busy = false, failed = false;
  bool _disposed = false;
  int _epoch = 0;
  Duration? _expires, _lastStart;
  double? _frameThreshold;
  SharedRouteRecognitionFrame? _frame;
  Timer? _expiry;

  SharedRouteRecognitionFrame? get currentFrame =>
      !_disposed && requested && ready && available() &&
          _frameThreshold == threshold() &&
          _expires != null && now() < _expires!
      ? _frame
      : null;

  bool _current(int epoch) =>
      !_disposed && requested && available() && epoch == _epoch;

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  void _clearFrame() {
    _expiry?.cancel();
    _expires = null;
    _frame = null;
    _frameThreshold = null;
  }

  Future<void> enable() async {
    if (_disposed || requested || busy || !available()) return;
    final epoch = ++_epoch;
    requested = true;
    ready = false;
    failed = false;
    busy = true;
    _lastStart = null;
    _changed();
    try {
      final loaded = await prepare();
      if (_current(epoch)) {
        ready = loaded;
        failed = !loaded;
      }
    } catch (_) {
      if (_current(epoch)) failed = true;
    } finally {
      busy = false;
      _changed();
    }
  }

  void disable() {
    ++_epoch;
    requested = false;
    ready = false;
    failed = false;
    _lastStart = null;
    _clearFrame();
    _changed();
  }

  /// Called opportunistically after a localisation poll. No waiting queue;
  /// navigation does not await this method or use its result.
  Future<void> poll() async {
    if (_disposed || !requested || !ready || busy || !available()) return;
    final start = now();
    if (_lastStart != null && start - _lastStart! < minimumInterval) return;
    final epoch = _epoch;
    final score = threshold();
    busy = true;
    _lastStart = start;
    try {
      final result = await recognize(score);
      if (!_current(epoch) || score != threshold() || result == null ||
          result.age.isNegative || result.age >= lifetime) return;
      if (_frame != null &&
          (_frame!.clockEpoch != result.clockEpoch ||
           result.sequence <= _frame!.sequence)) return;
      _clearFrame();
      _frame = result;
      _frameThreshold = score;
      final remaining = lifetime - result.age;
      _expires = now() + remaining;
      _expiry = Timer(remaining, () {
        if (!_current(epoch)) return;
        _clearFrame();
        _changed();
      });
    } catch (_) {
      // No result is not evidence that the environment is clear.
    } finally {
      busy = false;
      _changed();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    ++_epoch;
    _clearFrame();
    super.dispose();
  }
}
