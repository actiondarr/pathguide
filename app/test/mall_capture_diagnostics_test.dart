import 'package:flutter_test/flutter_test.dart';
import 'package:pathguide/mall/mall_capture_diagnostics.dart';

void main() {
  test('stationary trial requires finite, fresh motion evidence at exposure', () {
    final header = <String, Object?>{
      'walkingStatus': 'available',
      'capturedHostSeconds': 100.0,
      'stationaryHostSeconds': 99.8,
    };
    expect(mallFrameHasStillness(header), isTrue);
    for (final bad in <Object?>[null, double.nan, 100.1, 99.6, -1]) {
      expect(mallFrameHasStillness({...header, 'stationaryHostSeconds': bad}), isFalse);
    }
    expect(mallFrameHasStillness({...header, 'walkingStatus': 'denied'}), isFalse);
    expect(mallFrameHasStillness({...header, 'capturedHostSeconds': double.infinity}), isFalse);
  });
}
