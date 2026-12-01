import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import '../../models/vine_item.dart';
import '../../core/services/photo_service.dart';
import '../../core/services/image_compress_service.dart';
import '../../core/utils/web_downloader.dart';
import '../../core/services/photo_download.dart';

Future<VineItem> _uploadPhoto(String asin, Uint8List bytes) => PhotoService.upload(asin: asin, bytes: bytes);
Map<String, String> _photoHeaders() => PhotoService.headers;

/// Photos du test d'un article, enregistrées sur le serveur VineNote.
///
/// L'article affiché est mis à jour par son parent : après un envoi ou une
/// suppression, le serveur renvoie l'article et la fiche se redessine.
class PhotoGallery extends StatefulWidget {
  final VineItem item;
  final ImagePicker? imagePicker;

  // Accès au serveur, remplaçables dans les tests.
  final Future<VineItem> Function(String asin, Uint8List bytes) upload;
  final Future<VineItem> Function(String photoId) remove;
  final String Function(String photoId) photoUrl;
  final Map<String, String> Function() photoHeaders;

  const PhotoGallery({
    super.key,
    required this.item,
    this.imagePicker,
    this.upload = _uploadPhoto,
    this.remove = PhotoService.delete,
    this.photoUrl = PhotoService.url,
    this.photoHeaders = _photoHeaders,
  });

  @override
  State<PhotoGallery> createState() => _PhotoGalleryState();
}

class _PhotoGalleryState extends State<PhotoGallery> {
  final ImagePicker _picker = ImagePicker();
  bool _isUploading = false;
  bool _isBatchDownloading = false;
  int _batchProgress = 0;
  String? _uploadStatusText;

  static String _reason(Object error) => error is StateError ? error.message : '$error';

  Future<void> _pickAndUploadPhoto(ImageSource source) async {
    if (_isUploading) return;
    final upload = widget.upload;
    final asin = widget.item.asin;
    setState(() {
      _isUploading = true;
      _uploadStatusText = 'Préparation de la photo…';
    });
    try {
      if (widget.item.photoIds.length >= PhotoService.maxPhotosPerItem) {
        throw StateError('Maximum de ${PhotoService.maxPhotosPerItem} photos par article.');
      }
      // Resize with the platform codec before Dart ever decodes the image.
      // Keep JPEG conversion below for PNG/HEIC and unsupported picker options.
      final XFile? picked = await (widget.imagePicker ?? _picker).pickImage(
        source: source,
        maxWidth: 1200,
        maxHeight: 1200,
        imageQuality: 100,
        requestFullMetadata: false,
      );
      if (picked == null || !mounted) return;
      if (await picked.length() > 20 * 1024 * 1024) throw StateError('Image source limitée à 20 Mio.');
      if (!mounted) return;

      setState(() {
        _isUploading = true;
        _uploadStatusText = "Compression de la photo (max 1200px)...";
      });

      final rawBytes = await picked.readAsBytes();

      // Compression client native à 75%
      final compressedBytes = await ImageCompressService.compressImageBytes(
        rawBytes,
        maxDimension: 1200,
        quality: 75,
      );

      if (mounted) {
        setState(() {
          _uploadStatusText = "Envoi vers le serveur (~${(compressedBytes.length / 1024).round()} Ko)...";
        });
      }

      // Le serveur enregistre le fichier et le rattache à l'article en une seule opération.
      await upload(asin, compressedBytes);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text("Photo ajoutée avec succès !"),
            backgroundColor: Color(0xFF10B981),
            duration: Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("Photo non enregistrée : ${_reason(e)}"),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isUploading = false;
          _uploadStatusText = null;
        });
      }
    }
  }

  Future<void> _downloadAllPhotosDirectly() async {
    if (widget.item.photoIds.isEmpty) return;

    setState(() {
      _isBatchDownloading = true;
      _batchProgress = 0;
    });

    try {
      final count = await downloadItemPhotos(
        widget.item,
        onProgress: (current, total) {
          if (mounted) setState(() => _batchProgress = current);
        },
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("Ouverture de $count téléchargement(s) demandée."),
            backgroundColor: const Color(0xFF10B981),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("Erreur de téléchargement : ${_reason(e)}"),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isBatchDownloading = false;
        });
      }
    }
  }

  Future<void> _delete(String photoId) async {
    final remove = widget.remove;
    try {
      await remove(photoId);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Photo non supprimée : ${_reason(e)}'), backgroundColor: Colors.redAccent));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final photoIds = widget.item.photoIds;
    final purged = widget.item.photosPurged;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // En-tête avec titre, compte et bouton téléchargement direct
        Wrap(
          spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.photo_library_rounded, size: 20, color: Color(0xFF10B981)),
                const SizedBox(width: 8),
                Text(
                  "Photos du test (${photoIds.length})",
                  style: const TextStyle(fontWeight: FontWeight.w600, color: Colors.white, fontSize: 15),
                ),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Bouton Télécharger les photos (rafale sans ZIP)
                if (photoIds.isNotEmpty)
                  FilledButton.tonalIcon(
                    onPressed: _isBatchDownloading ? null : _downloadAllPhotosDirectly,
                    icon: _isBatchDownloading
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                          )
                        : const Icon(Icons.download_rounded, size: 16),
                    label: Text(
                      _isBatchDownloading
                          ? "Envoi ($_batchProgress/${photoIds.length})..."
                          : "Télécharger les photos",
                      style: const TextStyle(fontSize: 12),
                    ),
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF1E293B),
                      foregroundColor: const Color(0xFF10B981),
                      side: const BorderSide(color: Color(0xFF10B981), width: 1),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                  ),
                const SizedBox(width: 8),

                // Bouton Ajouter Photo
                PopupMenuButton<ImageSource>(
                  tooltip: "Ajouter une photo",
                  icon: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: const Color(0xFF10B981),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Icon(Icons.add_a_photo_rounded, size: 16, color: Colors.white),
                  ),
                  color: const Color(0xFF1E293B),
                  enabled: !_isUploading && photoIds.length < PhotoService.maxPhotosPerItem,
                  onSelected: _pickAndUploadPhoto,
                  itemBuilder: (context) => [
                    const PopupMenuItem(
                      value: ImageSource.gallery,
                      child: Row(
                        children: [
                          Icon(Icons.photo_rounded, size: 18, color: Colors.white70),
                          SizedBox(width: 8),
                          Text("Galerie d'images", style: TextStyle(color: Colors.white)),
                        ],
                      ),
                    ),
                    const PopupMenuItem(
                      value: ImageSource.camera,
                      child: Row(
                        children: [
                          Icon(Icons.camera_alt_rounded, size: 18, color: Colors.white70),
                          SizedBox(width: 8),
                          Text("Prendre une photo", style: TextStyle(color: Colors.white)),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 10),

        // Encart explicatif : où sont les photos, et ce qu'un nettoyage en a fait
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: const Color(0xFF1E293B).withValues(alpha: 0.6),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: const Color(0xFF334155)),
          ),
          child: Row(
            children: [
              const Icon(Icons.info_outline_rounded, size: 16, color: Color(0xFF10B981)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  purged
                      ? "Photos retirées lors d'un nettoyage — fiche et avis conservés."
                      : "Photos conservées sur votre serveur. L'administrateur peut nettoyer celles des articles validés depuis longtemps.",
                  style: TextStyle(
                    fontSize: 11,
                    color: purged ? Colors.amberAccent : Colors.white60,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // État de chargement / progression de l'envoi
        if (_isUploading)
          Container(
            padding: const EdgeInsets.all(12),
            margin: const EdgeInsets.only(bottom: 12),
            decoration: BoxDecoration(
              color: const Color(0xFF0F172A),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFF10B981)),
            ),
            child: Row(
              children: [
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF10B981)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    _uploadStatusText ?? "Traitement en cours...",
                    style: const TextStyle(color: Colors.white, fontSize: 12),
                  ),
                ),
              ],
            ),
          ),

        // Grille de photos
        if (photoIds.isEmpty && !_isUploading)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: const Color(0xFF1E293B),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFF334155), style: BorderStyle.solid),
            ),
            child: Column(
              children: [
                Icon(
                  purged ? Icons.inventory_2_outlined : Icons.add_photo_alternate_outlined,
                  size: 36,
                  color: Colors.white24,
                ),
                const SizedBox(height: 8),
                Text(
                  purged ? "Photos retirées lors d'un nettoyage" : "Aucune photo associée à ce test",
                  style: const TextStyle(color: Colors.white54, fontSize: 13),
                ),
                if (!purged)
                  const Padding(
                    padding: EdgeInsets.only(top: 4),
                    child: Text(
                      "Importez vos clichés pour illustrer votre avis Amazon",
                      style: TextStyle(color: Colors.white30, fontSize: 11),
                    ),
                  ),
              ],
            ),
          )
        else
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              crossAxisSpacing: 10,
              mainAxisSpacing: 10,
              childAspectRatio: 1.0,
            ),
            itemCount: photoIds.length,
            itemBuilder: (context, index) {
              final photoId = photoIds[index];
              return _PhotoThumbnail(
                key: ValueKey(photoId),
                photoId: photoId,
                url: widget.photoUrl(photoId),
                headers: widget.photoHeaders(),
                asin: widget.item.asin,
                index: index,
                onDelete: () => _delete(photoId),
              );
            },
          ),
      ],
    );
  }
}

class _PhotoThumbnail extends StatefulWidget {
  final String photoId;
  final String url;
  final Map<String, String> headers;
  final String asin;
  final int index;
  final Future<void> Function() onDelete;

  const _PhotoThumbnail({
    super.key,
    required this.photoId,
    required this.url,
    required this.headers,
    required this.asin,
    required this.index,
    required this.onDelete,
  });

  @override
  State<_PhotoThumbnail> createState() => _PhotoThumbnailState();
}

class _PhotoThumbnailState extends State<_PhotoThumbnail> {
  bool _isHovered = false;

  void _notify(String message, {bool failed = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(message),
      backgroundColor: failed ? Colors.redAccent : const Color(0xFF10B981),
      duration: const Duration(seconds: 2),
    ));
  }

  // La photo n'est lisible qu'avec une session : le lien copié est un lien
  // temporaire, utilisable sans connexion pendant deux minutes.
  Future<void> _copyImageLink() async {
    try {
      final link = await PhotoService.temporaryLink(widget.photoId);
      final copied = await PlatformDownloader.copyImageToClipboard(link);
      _notify(copied ? "Lien valable 2 minutes copié dans le presse-papier" : "Copie impossible. Réessayez.", failed: !copied);
    } catch (_) {
      _notify('Lien indisponible. Réessayez.', failed: true);
    }
  }

  Future<void> _downloadSingle() async {
    try {
      final filename = '${widget.asin}_photo_${widget.index + 1}.jpg';
      await PlatformDownloader.triggerDownload(await PhotoService.downloadUrl(widget.photoId), filename);
    } catch (_) {
      _notify('Téléchargement indisponible. Réessayez.', failed: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _isHovered = true),
      onExit: (_) => setState(() => _isHovered = false),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Photo servie par le serveur VineNote
            Image.network(
              widget.url,
              headers: widget.headers,
              fit: BoxFit.cover,
              loadingBuilder: (context, child, loadingProgress) {
                if (loadingProgress == null) return child;
                return Container(
                  color: const Color(0xFF1E293B),
                  child: const Center(
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF10B981)),
                    ),
                  ),
                );
              },
              errorBuilder: (context, error, stackTrace) => Container(
                color: const Color(0xFF1E293B),
                child: const Center(
                  child: Icon(Icons.broken_image_rounded, color: Colors.white24, size: 28),
                ),
              ),
            ),

            // Boutons d'action au survol (Web / Desktop) ou fixes
            if (_isHovered || Theme.of(context).platform == TargetPlatform.android || Theme.of(context).platform == TargetPlatform.iOS)
              Container(
                color: Colors.black.withValues(alpha: 0.55),
                padding: const EdgeInsets.all(4),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        // Bouton Supprimer
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          icon: const Icon(Icons.delete_outline_rounded, color: Colors.redAccent, size: 20),
                          tooltip: "Supprimer la photo",
                          onPressed: widget.onDelete,
                        ),
                      ],
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        // Bouton Copier un lien temporaire
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          icon: const Icon(Icons.copy_rounded, color: Colors.white, size: 18),
                          tooltip: "Copier un lien temporaire",
                          onPressed: _copyImageLink,
                        ),
                        const SizedBox(width: 8),
                        // Bouton Télécharger unitaire
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          icon: const Icon(Icons.download_rounded, color: Color(0xFF10B981), size: 18),
                          tooltip: "Télécharger l'image",
                          onPressed: _downloadSingle,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
