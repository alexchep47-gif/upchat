import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';

import '../phone_mesh/file_packet.dart';

/// A photo ready to send: a JPEG small enough for the mesh.
class PreparedPhoto {
  const PreparedPhoto(this.jpeg, this.width, this.height);
  final Uint8List jpeg;
  final int width;
  final int height;
}

/// Shrinks [bytes] (any image) to a JPEG of at most [maxBytes], at most
/// [maxSide] pixels on its longer side. Pure Dart, run off the UI thread.
Future<PreparedPhoto?> preparePhoto(Uint8List bytes, {int maxBytes = 45000, int maxSide = 1024, bool square = false}) =>
    compute(_prepare, (bytes, maxBytes, maxSide, square));

PreparedPhoto? _prepare((Uint8List, int, int, bool) a) {
  final (bytes, maxBytes, maxSide, square) = a;
  var image = img.decodeImage(bytes);
  if (image == null) return null;
  image = img.bakeOrientation(image);
  if (square) {
    final side = image.width < image.height ? image.width : image.height;
    image = img.copyCrop(image, x: (image.width - side) ~/ 2, y: (image.height - side) ~/ 2, width: side, height: side);
  }
  var side = maxSide;
  for (var round = 0; round < 8; round++) {
    final scaled = image.width >= image.height
        ? (image.width > side ? img.copyResize(image, width: side, interpolation: img.Interpolation.average) : image)
        : (image.height > side ? img.copyResize(image, height: side, interpolation: img.Interpolation.average) : image);
    for (final q in const [80, 68, 55, 42]) {
      final jpeg = img.encodeJpg(scaled, quality: q);
      if (jpeg.length <= maxBytes) return PreparedPhoto(jpeg, scaled.width, scaled.height);
    }
    side = (side * 0.75).round();
  }
  return null;
}

/// Picks a photo (camera or gallery) and prepares it for the mesh.
Future<PreparedPhoto?> pickPhoto({required bool camera, bool avatar = false}) async {
  final picked = await ImagePicker().pickImage(
    source: camera ? ImageSource.camera : ImageSource.gallery,
    maxWidth: avatar ? 600 : 1600,
    maxHeight: avatar ? 600 : 1600,
    imageQuality: 90,
  );
  if (picked == null) return null;
  final bytes = await picked.readAsBytes();
  return avatar
      ? preparePhoto(bytes, maxBytes: 12000, maxSide: 160, square: true)
      : preparePhoto(bytes, maxBytes: FilePacket.maxContent - 3000);
}

/// A picture from the gallery for the chat background (larger, kept on
/// this phone only).
Future<Uint8List?> pickWallpaper() async {
  final picked = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 2000, maxHeight: 2000, imageQuality: 90);
  if (picked == null) return null;
  final p = await preparePhoto(await picked.readAsBytes(), maxBytes: 450000, maxSide: 1600);
  return p?.jpeg;
}
