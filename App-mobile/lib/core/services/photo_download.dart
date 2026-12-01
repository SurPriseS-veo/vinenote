import '../../models/vine_item.dart';
import '../utils/web_downloader.dart';
import 'photo_service.dart';

/// Télécharge toutes les photos d'un article, une par une (pas d'archive ZIP).
/// Utilisé par la galerie et par l'éditeur d'avis. Renvoie le nombre de photos.
Future<int> downloadItemPhotos(
  VineItem item, {
  void Function(int current, int total)? onProgress,
}) async {
  final ids = List<String>.from(item.photoIds);
  if (ids.isEmpty) return 0;
  final targets = <DownloadTarget>[];
  for (int i = 0; i < ids.length; i++) {
    targets.add(DownloadTarget(
      url: await PhotoService.downloadUrl(ids[i]),
      filename: '${item.asin}_photo_${i + 1}.jpg',
    ));
  }
  // 150 ms entre chaque fichier pour que le navigateur accepte la rafale.
  await PlatformDownloader.downloadBatch(
    targets,
    delay: const Duration(milliseconds: 150),
    onProgress: onProgress,
  );
  return targets.length;
}
