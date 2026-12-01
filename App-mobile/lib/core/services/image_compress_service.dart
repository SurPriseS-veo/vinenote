import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

class ImageCompressService {
  /// Compresse et redimensionne une image binaire côté client
  /// - Dimension max : 1200 px (maintien du ratio d'aspect)
  /// - Qualité JPEG : 75%
  /// - Poids moyen obtenu : ~100-140 Ko
  /// Fonctionne sur Web, Android, iOS et Desktop sans dépendance native.
  static Future<Uint8List> compressImageBytes(
    Uint8List rawBytes, {
    int maxDimension = 1200,
    int quality = 75,
  }) async {
    return compute(_compress, (rawBytes, maxDimension, quality));
  }
  static Uint8List _compress((Uint8List, int, int) args) {
    final (rawBytes, maxDimension, quality) = args;
    // Décodage de l'image source
    final image = img.decodeImage(rawBytes);
    if (image == null) {
      throw Exception("Format d'image non reconnu ou corrompu.");
    }

    img.Image processed = image;

    // Redimensionnement si les dimensions excèdent le seuil maximum
    if (image.width > maxDimension || image.height > maxDimension) {
      if (image.width >= image.height) {
        processed = img.copyResize(
          image,
          width: maxDimension,
          interpolation: img.Interpolation.linear,
        );
      } else {
        processed = img.copyResize(
          image,
          height: maxDimension,
          interpolation: img.Interpolation.linear,
        );
      }
    }

    // Encodage JPEG optimisé à 75%
    final compressedBytes = img.encodeJpg(processed, quality: quality);
    return Uint8List.fromList(compressedBytes);
  }
}
