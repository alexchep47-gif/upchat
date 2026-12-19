import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';

/// Takes one photo with the back camera, without showing a preview (the
/// SOS). Null when there is no camera or it is refused.
Future<Uint8List?> takeSosPhoto() async {
  if (kIsWeb) return null;
  CameraController? c;
  try {
    final cams = await availableCameras();
    if (cams.isEmpty) return null;
    final cam = cams.firstWhere((x) => x.lensDirection == CameraLensDirection.back, orElse: () => cams.first);
    c = CameraController(cam, ResolutionPreset.high, enableAudio: false, imageFormatGroup: ImageFormatGroup.jpeg);
    await c.initialize();
    // A moment for the exposure.
    await Future<void>.delayed(const Duration(milliseconds: 700));
    final shot = await c.takePicture();
    return await shot.readAsBytes();
  } catch (_) {
    return null;
  } finally {
    await c?.dispose();
  }
}
