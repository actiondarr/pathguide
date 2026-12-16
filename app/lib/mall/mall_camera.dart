import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import '../route_memory/route_frame_quality.dart';
import '../route_memory/route_landmark_client.dart';
import '../route_memory/route_observation_source.dart';
import 'mall_navigation.dart';
import 'mall_capture_diagnostics.dart';
import 'mall_entrance_alignment.dart';
import 'mall_recording.dart';

/// Uses the shared route-camera lease. Operations from a stopped session
/// cannot deliver a reference photograph or observation to the Flutter page.
class MallCamera extends ChangeNotifier with WidgetsBindingObserver {
  MallCamera() {
    WidgetsBinding.instance.addObserver(this);
    if (_source.supported) {
      _events = _source.events.listen(
        (status) {
          if (status == RouteCaptureStatus.paused ||
              status == RouteCaptureStatus.stopUnconfirmed) {
            unawaited(stop(reason: status));
          }
        },
        onError: (Object _) =>
            unawaited(stop(reason: RouteCaptureStatus.failed)),
      );
    }
  }

  final _source = RouteObservationSource();
  final _analyzer = RouteLandmarkClient();
  final _entranceLayouts = <String, MallEntranceAlignment>{};
  Duration? _lastTextAt;
  final _clock = Stopwatch()..start();
  StreamSubscription<RouteCaptureStatus>? _events;
  RouteCaptureStatus status = RouteCaptureStatus.idle;
  int _epoch = 0;
  bool _capturing = false, _disposed = false;
  Future<bool>? _stopping;

  bool get running => status == RouteCaptureStatus.running;
  bool get supported => _source.supported;
  Duration get now => _clock.elapsed;
  MallCaptureDiagnostic? lastDiagnostic;
  Duration? _stationaryAt;
  bool get recentlyStationary => _stationaryAt != null &&
      now - _stationaryAt! < const Duration(seconds: 1);

  void _diagnose(MallCaptureStage stage, Duration began, {String? status}) {
    lastDiagnostic = MallCaptureDiagnostic(stage, now - began, status: status);
  }

  void _report(RouteCaptureStatus next) {
    if (_disposed || status == next) return;
    status = next;
    notifyListeners();
  }

  Future<void> start(String id, int version, {bool walking = false}) async {
    if (_disposed ||
        running ||
        _stopping != null ||
        status == RouteCaptureStatus.starting) {
      return;
    }
    final epoch = ++_epoch;
    _lastTextAt = null;
    _stationaryAt = null;
    lastDiagnostic = null;
    _report(RouteCaptureStatus.starting);
    final next = await _source.start(
      routeId: id,
      routeVersion: version,
      trackWalking: walking,
    );
    if (_disposed || epoch != _epoch) return;
    if (next == RouteCaptureStatus.running) {
      _report(next);
    } else {
      await stop(reason: next);
    }
  }

  Future<bool> stop({RouteCaptureStatus reason = RouteCaptureStatus.stopped}) {
    final pending = _stopping;
    if (pending != null) return pending;
    _epoch++;
    _stationaryAt = null;
    lastDiagnostic = null;
    _report(RouteCaptureStatus.stopping);
    final stopping = _stop(reason);
    _stopping = stopping;
    return stopping;
  }

  Future<bool> _stop(RouteCaptureStatus reason) async {
    final cancelled = _analyzer.cancel();
    final result = await _source.stop();
    await cancelled;
    _stopping = null;
    final stopped = result == RouteCaptureStatus.stopped;
    _report(stopped ? reason : RouteCaptureStatus.stopUnconfirmed);
    return stopped;
  }

  // Engineering-only detector borrows this camera's lease. It never updates
  // the localisation observation, starts another camera, or acquires a lease.
  Future<bool> prepareSharedRecognition() async {
    if (_disposed || !running) return false;
    final epoch = _epoch;
    final ready = await _source.prepareSharedRecognition();
    return !_disposed && running && epoch == _epoch && ready;
  }

  Future<SharedRouteRecognitionFrame?> recognizeSharedFrame(double threshold) async {
    if (_disposed || !running || _capturing) return null;
    final epoch = _epoch;
    final result = await _source.recognizeSharedFrame(threshold: threshold);
    return !_disposed && running && epoch == _epoch ? result : null;
  }

  /// Stationary, explicit scene trial only. No landmark analysis or storage.
  Future<Uint8List?> captureTrialScene() async {
    if (_disposed || !running || _capturing) return null;
    final epoch = _epoch;
    _capturing = true;
    try {
      final result = await _source.capture();
      final frame = result.keyframe;
      if (_disposed || !running || epoch != _epoch || frame == null) return null;
      if (!mallFrameHasStillness(frame.observation) ||
          !await RouteFrameQuality.usable(frame)) return null;
      return !_disposed && running && epoch == _epoch ? frame.bytes : null;
    } catch (_) {
      return null;
    } finally {
      _capturing = false;
    }
  }

  Future<MallCapture?> photograph({bool includeText = false}) =>
      _capture((capture, _) async => capture, includeText: includeText);

  Future<({MallObservation observation, String? walkingStatus})?> observe(
    Map<String, Uint8List> references, {
    required Map<String, Uint8List> entranceImages,
    required bool hasSigns,
  }) {
    return _capture(
      (capture, at) async {
        if (now - at > MallNavigation.maximumFrameAge) return null;
        final distances = await _analyzer.compare(
          capture.analysis.feature,
          references.values.toList(growable: false),
        );
        final fields = capture.frame.observation;
        final byView = Map<String, double>.fromIterables(
          references.keys,
          distances,
        );
        final motion = fields['stationaryHostSeconds'],
            captured = fields['capturedHostSeconds'];
        final still =
            motion is num &&
                motion.isFinite &&
                captured is num &&
                motion >= 0 &&
                captured >= motion &&
                captured - motion <= 0.30
            ? motion.toDouble()
            : null;
        String? aligned;
        if (still != null) {
          final (id, _) = MallNavigation.matchViews(
            byView,
            entranceImages.keys,
          );
          if (id != null) {
            final layout = _entranceLayouts[id] ??=
                await MallEntranceAlignment.decode(entranceImages[id]!);
            final live = await MallEntranceAlignment.decode(
              capture.frame.bytes,
            );
            if (layout.matches(live)) aligned = id;
          }
        }
        return (
          observation: MallObservation(
            sequence: fields['sequence'] as int,
            capturedAt: at,
            distances: byView,
            stationarySample: still,
            alignedEntranceView: aligned,
            text: capture.analysis.text,
            walkingSteps: fields['walkingSteps'] is int
                ? fields['walkingSteps'] as int
                : null,
          ),
          walkingStatus: fields['walkingStatus'] as String?,
        );
      },
      includeText: hasSigns,
      navigation: true,
    );
  }

  Future<T?> _capture<T>(
    Future<T?> Function(MallCapture capture, Duration capturedAt) use, {
    bool includeText = false,
    bool navigation = false,
  }) async {
    if (_disposed || !running || _capturing) return null;
    final epoch = _epoch;
    _capturing = true;
    final requestedAt = now;
    try {
      final result = await _source.capture();
      final frame = result.keyframe;
      if (_epoch != epoch) return null;
      if (frame == null) {
        if (navigation) {
          _stationaryAt = null;
          _diagnose(MallCaptureStage.capture, requestedAt, status: result.status.name);
        }
        return null;
      }
      final age = (frame.observation['ageMs'] as num).toDouble();
      // The request duration is a conservative upper bound on delivery time.
      final capturedAt =
          requestedAt - Duration(microseconds: (age * 1000).ceil());
      if (!await RouteFrameQuality.usable(frame) || _epoch != epoch) {
        if (navigation && _epoch == epoch) {
          _stationaryAt = null;
          _diagnose(MallCaptureStage.quality, requestedAt);
        }
        return null;
      }
      final readyAt = now;
      if (navigation && readyAt - capturedAt > MallNavigation.maximumFrameAge) {
        _stationaryAt = null;
        _diagnose(MallCaptureStage.expired, requestedAt);
        return null;
      }
      if (navigation) {
        _stationaryAt = mallFrameHasStillness(frame.observation) ? capturedAt : null;
      }
      var readText = includeText;
      if (navigation && readText) {
        // Only a usable frame sent for OCR consumes a scanning interval.
        final lastTextAt = _lastTextAt;
        readText =
            lastTextAt == null ||
            readyAt - lastTextAt >= const Duration(seconds: 2);
        if (readText) _lastTextAt = readyAt;
      }
      final analysis = await _analyzer.analyze(frame, includeText: readText);
      if (_epoch != epoch) return null;
      final value = await use(MallCapture(frame, analysis), capturedAt);
      if (_epoch != epoch || _disposed) return null;
      if (navigation) {
        final expired = now - capturedAt > MallNavigation.maximumFrameAge;
        if (expired || value == null) {
          _stationaryAt = null;
          _diagnose(expired ? MallCaptureStage.expired : MallCaptureStage.analysis,
              requestedAt);
          return null;
        }
        _diagnose(MallCaptureStage.observed, requestedAt);
      }
      return value;
    } catch (_) {
      if (navigation && _epoch == epoch) {
        _stationaryAt = null;
        _diagnose(MallCaptureStage.analysis, requestedAt);
      }
      return null;
    } finally {
      _capturing = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      if (running || status == RouteCaptureStatus.starting) {
        unawaited(stop(reason: RouteCaptureStatus.paused));
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    unawaited(stop());
    unawaited(_events?.cancel());
    _analyzer.dispose();
    super.dispose();
  }
}
