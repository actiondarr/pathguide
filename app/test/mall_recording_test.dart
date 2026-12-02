import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pathguide/mall/mall_map.dart';
import 'package:pathguide/mall/mall_recording.dart';
import 'package:pathguide/mall/mall_store.dart';

import 'captured_route_store_test.dart' show TestVault;
import 'support/mall_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late TestVault vault;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('pathguide-mall-');
    vault = TestVault();
  });
  tearDown(() => root.delete(recursive: true));

  test(
    'a recorded fork survives reopen and serves two doors in one direction',
    () async {
      final fork = MallFork();
      await (await MallStore.open(
        root: root,
        vault: vault,
      )).saveRecording(fork.recording);

      final reopened = await MallStore.open(root: root, vault: vault);
      final entry = (await reopened.list()).single;
      final saved = await reopened.read(entry);
      final map = saved.map;
      final book = map.search('書局').single;
      final glasses = map.search('眼鏡').single;
      expect(saved.media, hasLength(16));
      expect(map.signs.values.single.name, '書店');
      expect(map.route(fork.start.id, book.id)?.map((edge) => edge.id), [
        fork.corridor.id,
        fork.book.id,
      ]);
      expect(map.route(fork.start.id, glasses.id)?.map((edge) => edge.id), [
        fork.corridor.id,
        fork.glasses.id,
      ]);
      expect(map.route(fork.book.id, glasses.id), isNull);
      expect(map.turn(fork.corridor.id, fork.book.id), MallDirection.right);
      expect(book.entrances[fork.book.id], MallSide.right);
    },
  );

  test(
    'a closure is saved, excludes that direction and keeps the shortest detour',
    () async {
      final fork = MallFork(alternateRoute: true);
      final store = await MallStore.open(root: root, vault: vault);
      final saved = await store.saveRecording(fork.recording);
      expect(saved.map.route(fork.start.id, fork.bookShop.id), [
        fork.corridor,
        fork.book,
      ]);
      await store.setPassageStatus(saved, fork.book.id, blocked: true);
      final reopened = await MallStore.open(root: root, vault: vault);
      final map = (await reopened.read((await reopened.list()).single)).map;
      expect(
        map.route(fork.start.id, fork.bookShop.id)?.map((edge) => edge.id),
        [fork.corridor.id, fork.glasses.id, fork.detour!.id],
      );
      expect(map.segments[fork.glasses.id]!.blocked, isFalse);
    },
  );

  test(
    'adding another floor retains the ground route and finds the upstairs name',
    () async {
      final fork = MallFork();
      final store = await MallStore.open(root: root, vault: vault);
      final ground = await store.saveRecording(fork.recording);
      final upper = MallRecording(
        id: fork.map.id,
        name: fork.map.name,
        floor: const MallFloor('one', '一樓'),
        existing: ground,
      );
      final start = upper.recordStart(
        name: '電梯外',
        facing: '向走廊',
        capture: mallCapture(fork.map.id, 21),
      );
      upper.beginSegment(MallDirection.straight);
      upper.recordApproach(mallCapture(fork.map.id, 22));
      final edge = upper.finishSegment(
        name: '一樓書店門外',
        capture: mallCapture(fork.map.id, 23),
        door: const MallDoorDetails(
          name: '書店',
          detail: '舖 102',
          side: MallSide.ahead,
        ),
      );
      final map = (await store.saveRecording(upper)).map;
      final shops = map.search('書店');
      expect(shops.map((shop) => map.floors[shop.floorId]!.label), [
        '地下',
        '一樓',
      ]);
      expect(map.route(fork.start.id, shops.last.id), isNull);
      expect(map.route(start.id, shops.last.id)?.single.id, edge.id);
      expect(map.route(fork.start.id, shops.first.id)?.last.id, fork.book.id);
    },
  );

  test('an interrupted catalog acknowledgement can be retried without another map version', () async {
    final fork = MallFork();
    var interrupted = false;
    final store = await MallStore.open(
      root: root,
      vault: vault,
      checkpoint: (step) async {
        if (step == 'afterCatalogCommit' && !interrupted) {
          interrupted = true;
          throw const FileSystemException('Interrupted acknowledgment');
        }
      },
    );
    final saved = await store.saveRecording(fork.recording);
    expect(interrupted, isTrue);
    final retried = await store.saveRecording(fork.recording);
    expect(retried.version, saved.version);
    expect((await store.list()).single.versions, [saved.version]);
  });
}
