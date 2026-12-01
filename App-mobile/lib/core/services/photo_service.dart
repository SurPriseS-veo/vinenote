import 'package:flutter/foundation.dart';

import '../../models/vine_item.dart';
import '../api/api_client.dart';
import 'items_service.dart';

/// Photos des articles, enregistrées sur le serveur VineNote.
class PhotoService {
  static const maxUploadBytes = 5 * 1024 * 1024;
  static const maxPhotosPerItem = 10;

  static ApiClient get _api => ApiClient.instance;

  /// Adresse d'affichage d'une photo. Le navigateur joint sa session de
  /// lui-même ; l'application installée ajoute [headers] à la requête.
  static String url(String photoId) => _api.uri('/v1/photos/$photoId').toString();

  static Map<String, String> get headers => _api.authHeaders;

  /// Envoie un JPEG déjà compressé et renvoie l'article avec sa nouvelle photo.
  static Future<VineItem> upload({required String asin, required Uint8List bytes}) async {
    if (bytes.isEmpty || bytes.length > maxUploadBytes) {
      throw ArgumentError('Photo JPEG requise, limitée à 5 Mio.');
    }
    final item = VineItem.fromJson(
      await _api.upload('/v1/items/$asin/photos', bytes, 'image/jpeg') as Map<String, dynamic>);
    ItemsService.notify(item);
    return item;
  }

  /// Supprime la photo et renvoie l'article sans elle.
  static Future<VineItem> delete(String photoId) async {
    final item = VineItem.fromJson(await _api.delete('/v1/photos/$photoId') as Map<String, dynamic>);
    ItemsService.notify(item);
    return item;
  }

  /// Adresse qui télécharge la photo comme un fichier.
  ///
  /// Web : la session du navigateur suffit. Application installée : le
  /// téléchargement est confié au système, qui n'a pas la session ; le serveur
  /// fournit un lien valable deux minutes.
  static Future<String> downloadUrl(String photoId) async {
    if (kIsWeb) return _api.uri('/v1/photos/$photoId', {'download': '1'}).toString();
    return temporaryLink(photoId);
  }

  /// Lien de téléchargement utilisable sans session pendant deux minutes.
  static Future<String> temporaryLink(String photoId) async =>
      _api.downloadUri(await _api.post('/v1/photos/$photoId/download')).toString();
}
