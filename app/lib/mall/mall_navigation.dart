import '../route_memory/route_localizer.dart';
import 'mall_map.dart';

enum MallCueKind {
  seeking,
  located,
  checking,
  prepareTurn,
  turn,
  rerouted,
  unmapped,
  lost,
  passageClosed,
  arrived,
  checkingEntrance,
  ended,
}

typedef MallCue = ({
  MallCueKind kind,
  String? landmark,
  MallDirection? direction,
  MallSide? side,
});

class MallObservation {
  const MallObservation({
    required this.sequence,
    required this.capturedAt,
    required this.distances,
    this.walkingSteps,
  });
  final int sequence;
  final Duration capturedAt;
  final Map<String, double> distances;
  final int? walkingSteps;
}

typedef _Approach = ({MallSegment edge, Duration time, int? steps});

/// Shared by live iPhone observations and deterministic replays. Only the
/// recorded start pose and direction-specific sequences can establish position.
class MallNavigation {
  MallNavigation(MallMap map, {required this.startId, required this.shopId})
    : _map = map {
    final floor = map.anchorNode(startId)?.floorId;
    if (!map.starts.containsKey(startId) ||
        floor == null ||
        map.shops[shopId]?.floorId != floor) {
      throw ArgumentError(
        'Mall routing needs a same-floor recorded start and shop',
      );
    }
    referenceIds = List.unmodifiable(map.localizationViews(floor));
    _plan = map.route(startId, shopId);
    _set(_plan == null ? MallCueKind.unmapped : MallCueKind.seeking);
  }

  static const maximumFrameAge = Duration(seconds: 2);
  static const positionValidity = Duration(seconds: 5);
  static const _approachValidity = Duration(seconds: 8);
  static const _minimumSteps = 2;

  MallMap _map;
  final String startId, shopId;
  late final List<String> referenceIds;
  String? _incomingId;
  int _lastSequence = 0;
  Duration? _lastFrameAt, _lastSeenAt, _anchorCandidateAt;
  String? _lastMatchedView;
  int? _anchorSteps;
  bool _requiresAnchor = true, _ended = false;
  _Approach? _approach;
  MallObservation? _doorCandidate;
  bool _atDoor = false, _checkingDoor = false;
  int? _doorSteps;
  List<MallSegment>? _plan;
  late MallCue _cue;
  MallCue get cue => _cue;

  MallNode? get lastConfirmed =>
      _incomingId == null ? null : _map.anchorNode(_incomingId!);
  List<MallSegment>? get plan =>
      _plan == null ? null : List.unmodifiable(_plan!);
  String? get passageToReport {
    if (_ended || _atDoor || _requiresAnchor || _lastSeenAt == null) {
      return null;
    }
    return _approach?.edge.id ?? _plan?.firstOrNull?.id;
  }

  void _set(
    MallCueKind kind, {
    String? landmark,
    MallDirection? direction,
    MallSide? side,
  }) {
    _cue = (kind: kind, landmark: landmark, direction: direction, side: side);
  }

  void tick(Duration now) {
    if (_ended) return;
    if (_approach case final approach?
        when now - approach.time > _approachValidity) {
      _clearApproach();
    }
    final last = _lastSeenAt;
    if (last == null || now - last <= positionValidity) return;
    _lastSeenAt = null;
    _atDoor = _checkingDoor = false;
    if (cue.kind != MallCueKind.unmapped &&
        cue.kind != MallCueKind.passageClosed) {
      _set(MallCueKind.lost, landmark: lastConfirmed?.name);
    }
  }

  void observe(MallObservation frame, {required Duration now}) {
    tick(now);
    final lastFrame = _lastFrameAt;
    if (_ended ||
        frame.sequence <= _lastSequence ||
        frame.capturedAt.isNegative ||
        frame.capturedAt > now ||
        now - frame.capturedAt > maximumFrameAge ||
        (lastFrame != null && frame.capturedAt <= lastFrame)) {
      return;
    }
    _lastSequence = frame.sequence;
    _lastFrameAt = frame.capturedAt;
    final (match, ambiguous) = _match(frame.distances);
    final differentView = match != _lastMatchedView;
    if (match != null) _lastMatchedView = match;
    final anchor = _incomingId ?? startId;
    final anchorView = _map.anchorView(anchor);

    if (_requiresAnchor) {
      if (match != anchorView) {
        _anchorCandidateAt = null;
      } else {
        _confirmAnchor(anchor, frame);
      }
      return;
    }
    if (ambiguous) {
      _clearApproach();
      if (cue.direction != null || _atDoor) {
        _lastSeenAt = null;
        _atDoor = _checkingDoor = false;
        _set(MallCueKind.lost, landmark: lastConfirmed?.name);
      }
      return;
    }
    if (_atDoor) {
      _observeDoor(match, anchorView!, frame);
      return;
    }
    if (match == null) {
      _doorCandidate = null;
      return;
    }
    if (match == anchorView) {
      _clearApproach();
      // A stale position needs another pair at the anchor before any turn.
      if (_lastSeenAt == null) {
        _requiresAnchor = true;
        _confirmAnchor(anchor, frame);
      } else {
        _lastSeenAt = frame.capturedAt;
        _anchorSteps ??= frame.walkingSteps;
        if (cue.kind == MallCueKind.checking || cue.kind == MallCueKind.lost) {
          _atAnchor();
        }
      }
      return;
    }

    for (final edge in _map.outgoing(anchor, includeBlocked: true)) {
      if (match == edge.approachViewId) {
        _seeApproach(edge, frame, differentView: differentView);
        return;
      }
      if (match == edge.endViewId) {
        _seeEnd(edge, frame);
        return;
      }
    }

    // A clear match out of sequence revokes the old spoken direction. The
    // last position stays available while a fresh sequence is sought.
    _requireNewAnchor();
    _set(MallCueKind.lost, landmark: lastConfirmed?.name);
  }

  void _confirmAnchor(String anchor, MallObservation frame) {
    final prior = _anchorCandidateAt;
    if (prior == null || frame.capturedAt - prior > positionValidity) {
      _anchorCandidateAt = frame.capturedAt;
      return;
    }
    final first = _incomingId == null;
    _incomingId = anchor;
    _anchorSteps = frame.walkingSteps;
    _lastSeenAt = frame.capturedAt;
    _requiresAnchor = false;
    _anchorCandidateAt = null;
    _plan = _map.route(anchor, shopId);
    _atAnchor(first: first);
  }

  void _atAnchor({bool first = false, bool rerouted = false}) {
    final next = _plan?.firstOrNull;
    final direction = next == null ? null : _map.turn(_incomingId!, next.id);
    final turn = direction != MallDirection.straight ? direction : null;
    final node = lastConfirmed?.name;
    if (next == null) {
      final blocked =
          _plan == null &&
          _map.route(_incomingId!, shopId, includeBlocked: true) != null;
      _set(
        blocked ? MallCueKind.passageClosed : MallCueKind.unmapped,
        landmark: node,
      );
    } else if (rerouted) {
      _set(MallCueKind.rerouted, landmark: node, direction: direction);
    } else if (turn != null) {
      _set(MallCueKind.turn, landmark: node, direction: turn);
    } else {
      _set(first ? MallCueKind.located : MallCueKind.checking, landmark: node);
    }
  }

  void _seeApproach(
    MallSegment edge,
    MallObservation frame, {
    required bool differentView,
  }) {
    if (_doorCandidate != null) _clearApproach();
    if (edge.blocked) {
      _clearApproach();
      _lastSeenAt = null;
      _requiresAnchor = true;
      _set(MallCueKind.passageClosed, landmark: lastConfirmed?.name);
      return;
    }
    final previous = _approach;
    if (!differentView && previous == null) return;
    if (previous?.edge.id != edge.id ||
        (previous?.steps == null && frame.walkingSteps != null)) {
      _approach = (
        edge: edge,
        time: frame.capturedAt,
        steps: frame.walkingSteps,
      );
    }
    // Repeated matches at the same view cannot create or extend a preview
    // just because the step count has changed.
    if (!differentView) return;
    final approachesPlanned = _plan?.firstOrNull?.id == edge.id;
    final moved = _motionSince(_anchorSteps, frame.walkingSteps);
    final upcoming = (_plan?.length ?? 0) > 1 ? _plan![1] : null;
    final direction = upcoming == null ? null : _map.turn(edge.id, upcoming.id);
    if (moved) _lastSeenAt = frame.capturedAt;
    if (approachesPlanned &&
        moved &&
        direction != null &&
        direction != MallDirection.straight) {
      _set(
        MallCueKind.prepareTurn,
        landmark: _map.nodes[edge.toId]!.name,
        direction: direction,
      );
    } else if (cue.kind != MallCueKind.unmapped) {
      _set(MallCueKind.checking, landmark: lastConfirmed?.name);
    }
  }

  void _seeEnd(MallSegment edge, MallObservation frame) {
    final approach = _approach;
    if (edge.blocked ||
        approach?.edge.id != edge.id ||
        !_motionSince(approach?.steps, frame.walkingSteps)) {
      // If the end was already visible while stationary, further counts
      // against that same view cannot make the observed sequence a walk.
      _clearApproach();
      if (cue.kind != MallCueKind.unmapped) {
        _set(MallCueKind.checking, landmark: lastConfirmed?.name);
      }
      return;
    }

    final side = _map.shops[shopId]!.entrances[edge.id];
    if (side != null) {
      final pending = _doorCandidate;
      if (pending == null) {
        _doorCandidate = frame;
        _set(MallCueKind.checking, landmark: lastConfirmed?.name);
        return;
      }
      if (frame.capturedAt - pending.capturedAt > maximumFrameAge ||
          !_stationarySince(pending.walkingSteps, frame.walkingSteps)) {
        _clearApproach();
        return;
      }
    }
    final rerouted = edge.id != _plan?.firstOrNull?.id;
    _clearApproach();
    _incomingId = edge.id;
    _anchorSteps = frame.walkingSteps;
    _lastSeenAt = frame.capturedAt;
    _plan = _map.route(edge.id, shopId);
    if (side != null) {
      _atDoor = true;
      _doorSteps = frame.walkingSteps;
      _set(MallCueKind.arrived, landmark: lastConfirmed?.name, side: side);
    } else {
      _atAnchor(rerouted: rerouted);
    }
  }

  void _observeDoor(String? match, String anchorView, MallObservation frame) {
    if (match == null) return;
    if (match != anchorView ||
        (frame.walkingSteps != null &&
            !_stationarySince(_doorSteps, frame.walkingSteps))) {
      _atDoor = _checkingDoor = false;
      _lastSeenAt = null;
      _requiresAnchor = true;
      _set(MallCueKind.lost, landmark: lastConfirmed?.name);
      return;
    }
    _lastSeenAt = frame.capturedAt;
    _atDoor = true;
    if (_checkingDoor) {
      _checkingDoor = false;
      _set(
        MallCueKind.arrived,
        landmark: lastConfirmed?.name,
        side: _map.shops[shopId]!.entrances[_incomingId],
      );
    }
  }

  void recheckEntrance(Duration now) {
    tick(now);
    if (!_atDoor) return;
    _checkingDoor = true;
    _set(MallCueKind.checkingEntrance, landmark: lastConfirmed?.name);
  }

  void blockPassage(String segmentId) {
    _map = _map.withPassageStatus(segmentId, blocked: true);
    _plan = _map.route(_incomingId ?? startId, shopId);
    _requireNewAnchor();
    _set(MallCueKind.passageClosed, landmark: lastConfirmed?.name);
  }

  void seekPosition({bool restartCamera = false}) {
    _requireNewAnchor();
    if (restartCamera) {
      _lastFrameAt = null;
      _lastSequence = 0;
    }
    _set(MallCueKind.seeking, landmark: lastConfirmed?.name);
  }

  void end() {
    _ended = true;
    _requireNewAnchor();
    _set(MallCueKind.ended);
  }

  void _requireNewAnchor() {
    _lastSeenAt = _anchorCandidateAt = null;
    _lastMatchedView = null;
    _anchorSteps = null;
    _requiresAnchor = true;
    _atDoor = _checkingDoor = false;
    _clearApproach();
  }

  void _clearApproach() {
    _approach = null;
    _doorCandidate = null;
  }

  static bool _motionSince(int? earlier, int? now) =>
      earlier != null &&
      earlier >= 0 &&
      now != null &&
      now - earlier >= _minimumSteps;

  static bool _stationarySince(int? earlier, int? now) =>
      earlier != null &&
      now != null &&
      now >= earlier &&
      now - earlier < _minimumSteps;

  (String?, bool) _match(Map<String, double> distances) {
    String? best;
    var lowest = double.infinity, second = double.infinity;
    for (final ref in referenceIds) {
      final distance = distances[ref];
      if (distance == null || !distance.isFinite || distance < 0) {
        return (null, false);
      }
      if (distance < lowest) {
        second = lowest;
        lowest = distance;
        best = ref;
      } else if (distance < second) {
        second = distance;
      }
    }
    if (lowest > RouteLocalizer.maxDistance) return (null, false);
    if (second - lowest < RouteLocalizer.minGap) return (null, true);
    return (best, false);
  }
}
