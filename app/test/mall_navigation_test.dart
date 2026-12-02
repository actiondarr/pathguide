import 'package:flutter_test/flutter_test.dart';
import 'package:pathguide/mall/mall_navigation.dart';
import 'package:pathguide/mall/mall_map.dart';

import 'support/mall_fixture.dart';

class Replay {
  Replay(this.fork)
    : navigation = MallNavigation(
        fork.map,
        startId: fork.start.id,
        shopId: fork.bookShop.id,
      );

  final MallFork fork;
  final MallNavigation navigation;
  int _sequence = 0;
  Duration now = Duration.zero;

  void see(
    String? view,
    int? steps, {
    String? competesWith,
    Duration age = Duration.zero,
    int? sequence,
  }) {
    now += const Duration(seconds: 1);
    navigation.observe(
      MallObservation(
        sequence: sequence ?? ++_sequence,
        capturedAt: now - age,
        walkingSteps: steps,
        distances: {
          for (final reference in navigation.referenceIds)
            reference: reference == view
                ? 2
                : reference == competesWith
                ? 3
                : 20,
        },
      ),
      now: now,
    );
  }

  void toFork() {
    see(fork.start.viewId, 0);
    see(fork.start.viewId, 0);
    see(fork.corridor.approachViewId, 3);
    expect(navigation.cue.kind, MallCueKind.prepareTurn);
    expect(navigation.cue.direction, MallDirection.right);
    see(fork.corridor.endViewId, 6);
    expect(navigation.cue.kind, MallCueKind.turn);
    expect(navigation.cue.direction, MallDirection.right);
  }
}

void main() {
  test(
    'looking into a branch preserves position, but walking in can reroute',
    () {
      final fork = MallFork(alternateRoute: true);
      final replay = Replay(fork)..toFork();
      final navigation = replay.navigation;
      replay.see(fork.glasses.approachViewId, 6);
      replay.see(fork.glasses.endViewId, 6);
      replay.see(fork.glasses.endViewId, 10);
      expect(navigation.lastConfirmed?.name, 'KFC 分叉');
      replay.see(fork.glasses.approachViewId, 10);
      replay.see(fork.glasses.endViewId, 13);
      expect(navigation.lastConfirmed?.name, '眼鏡舖走廊');
      expect(navigation.cue.kind, MallCueKind.rerouted);
      expect(navigation.cue.direction, MallDirection.left);
      expect(navigation.plan?.map((edge) => edge.id), [fork.detour!.id]);
    },
  );

  test('an unconnected branch pauses with the confirmed branch position', () {
    final fork = MallFork();
    final replay = Replay(fork)..toFork();
    replay.see(fork.glasses.approachViewId, 8);
    replay.see(fork.glasses.endViewId, 11);
    expect(replay.navigation.cue.kind, MallCueKind.unmapped);
    expect(replay.navigation.cue.landmark, '眼鏡舖走廊');
    expect(replay.navigation.cue.direction, isNull);
    expect(replay.navigation.plan, isNull);
  });

  test('step counts and ambiguous competing corridors cannot advance', () {
    final fork = MallFork();
    final replay = Replay(fork)..toFork();
    replay.see(null, 9);
    replay.see(
      fork.glasses.approachViewId,
      12,
      competesWith: fork.book.approachViewId,
    );
    replay.see(fork.glasses.endViewId, 15);
    expect(replay.navigation.lastConfirmed?.name, 'KFC 分叉');
    expect(replay.navigation.cue.kind, isNot(MallCueKind.unmapped));
  });

  test(
    'a closure clears the old turn and replans after refreshing position',
    () {
      final fork = MallFork(alternateRoute: true);
      final replay = Replay(fork)..toFork();
      final nav = replay.navigation;
      nav.blockPassage(fork.book.id);
      expect(nav.cue.kind, MallCueKind.passageClosed);
      expect(nav.cue.direction, isNull);
      expect(nav.plan?.map((edge) => edge.id), [
        fork.glasses.id,
        fork.detour!.id,
      ]);
      replay.see(fork.book.approachViewId, 8);
      replay.see(fork.book.endViewId, 11);
      expect(nav.lastConfirmed?.name, 'KFC 分叉');
      replay.see(fork.corridor.endViewId, 11);
      replay.see(fork.corridor.endViewId, 11);
      replay.see(fork.glasses.approachViewId, 14);
      expect(nav.cue.kind, MallCueKind.prepareTurn);
      expect(nav.cue.direction, MallDirection.left);
    },
  );

  test('a turn expires even while no camera observations arrive', () {
    final fork = MallFork();
    final replay = Replay(fork)..toFork();
    replay.now += const Duration(seconds: 6);
    replay.navigation.tick(replay.now);
    expect(replay.navigation.cue.kind, MallCueKind.lost);
    expect(replay.navigation.cue.direction, isNull);
    expect(replay.navigation.lastConfirmed?.name, 'KFC 分叉');
    replay.see(fork.corridor.endViewId, 6, age: const Duration(seconds: 3));
    replay.see(fork.corridor.endViewId, 6, sequence: 4);
    expect(replay.navigation.cue.kind, MallCueKind.lost);
  });

  test(
    'repeated approach views and more steps cannot keep a preview fresh',
    () {
      final fork = MallFork();
      final replay = Replay(fork);
      replay.see(fork.start.viewId, 0);
      replay.see(fork.start.viewId, 0);
      replay.see(fork.corridor.approachViewId, 3);
      expect(replay.navigation.cue.kind, MallCueKind.prepareTurn);
      for (var step = 4; step < 15; step++) {
        replay.see(fork.corridor.approachViewId, step);
      }
      expect(replay.navigation.cue.kind, MallCueKind.lost);
      expect(replay.navigation.lastConfirmed?.name, '萬寧');
    },
  );

  test(
    'the distant sign does not arrive; walking to the verified door does',
    () {
      final fork = MallFork();
      final replay = Replay(fork)..toFork();
      final nav = replay.navigation;
      final sign = fork.map.signs.values.single;
      expect(sign.shopId, fork.bookShop.id);
      expect(nav.referenceIds, isNot(contains(sign.viewId)));
      replay.see(sign.viewId, 6);
      replay.see(fork.book.endViewId, 8);
      replay.see(fork.book.endViewId, 10);
      expect(nav.lastConfirmed?.name, 'KFC 分叉');
      expect(nav.cue.kind, isNot(MallCueKind.arrived));

      replay.see(fork.book.approachViewId, 11);
      replay.see(fork.book.endViewId, 14);
      expect(nav.cue.kind, isNot(MallCueKind.arrived));
      replay.see(fork.book.endViewId, 14);
      expect(nav.cue.kind, MallCueKind.arrived);
      expect(nav.cue.side, MallSide.right);
      nav.recheckEntrance(replay.now);
      expect(nav.cue.kind, MallCueKind.checkingEntrance);
      replay.see(fork.book.endViewId, 14, sequence: 4);
      expect(nav.cue.kind, MallCueKind.checkingEntrance);
      replay.see(fork.book.endViewId, 14);
      expect(nav.cue.kind, MallCueKind.arrived);
      nav.end();
      expect(nav.cue.kind, MallCueKind.ended);
    },
  );
}
