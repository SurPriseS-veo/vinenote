import 'dart:async';
import 'package:flutter/services.dart';
import 'package:web/web.dart' as web;

class DownloadTarget {
  final String url;
  final String filename;

  DownloadTarget({required this.url, required this.filename});
}

class PlatformDownloader {
  /// Téléchargement direct d'une ressource via création d'un élément HTML <a>
  static Future<void> triggerDownload(String url, String filename) async {
    final anchor = web.document.createElement('a') as web.HTMLAnchorElement;
    anchor.href = url;
    anchor.download = filename;
    anchor.target = '_blank';
    anchor.style.display = 'none';

    web.document.body?.appendChild(anchor);
    anchor.click();
    anchor.remove();
  }

  /// Téléchargement séquentiel en rafale dans le navigateur sans archive ZIP
  /// Respecte l'intervalle de 150 ms entre chaque fichier pour le dossier Téléchargements
  static Future<void> downloadBatch(
    List<DownloadTarget> targets, {
    Duration delay = const Duration(milliseconds: 150),
    void Function(int current, int total)? onProgress,
  }) async {
    for (int i = 0; i < targets.length; i++) {
      final target = targets[i];
      await triggerDownload(target.url, target.filename);
      onProgress?.call(i + 1, targets.length);

      if (i < targets.length - 1) {
        await Future.delayed(delay);
      }
    }
  }

  /// Copie de l'URL ou du média dans le presse-papier du navigateur
  static Future<bool> copyImageToClipboard(String imageUrl) async {
    try {
      await Clipboard.setData(ClipboardData(text: imageUrl));
      return true;
    } catch (_) {
      return false;
    }
  }
}
