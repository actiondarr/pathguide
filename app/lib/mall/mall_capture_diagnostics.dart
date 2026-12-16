/// Local engineering metadata only. No images, OCR text, feature vectors,
/// coordinates, route names or cloud upload.
enum MallCaptureStage { capture, quality, expired, analysis, observed }

class MallCaptureDiagnostic {
  const MallCaptureDiagnostic(this.stage, this.elapsed, {this.status});
  final MallCaptureStage stage;
  final Duration elapsed;
  final String? status;
}

/// A device-motion sample at exposure is necessary for a stationary trial.
/// This is NOT proof that a person is stationary or that a route is safe.
bool mallFrameHasStillness(Map<String, Object?> header) {
  final captured = header['capturedHostSeconds'];
  final still = header['stationaryHostSeconds'];
  return header['walkingStatus'] == 'available' &&
      captured is num && captured.isFinite &&
      still is num && still.isFinite && still >= 0 &&
      captured >= still && captured - still <= .30;
}
