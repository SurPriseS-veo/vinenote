import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

class DownloadTarget {
  final String url;
  final String filename;

  DownloadTarget({required this.url, required this.filename});
}

class PlatformDownloader {
  /// Téléchargement direct d'une URL
  static Future<void> triggerDownload(String url, String filename) async {
    final uri = Uri.tryParse(url);
    // HTTP n'est admis qu'en développement, comme pour l'adresse du serveur.
    final secure = uri != null && (uri.scheme == 'https' || (kDebugMode && uri.scheme == 'http'));
    if (!secure || !await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      throw StateError('Impossible d’ouvrir le téléchargement sur cet appareil.');
    }
  }

  /// Téléchargement séquentiel en rafale (espacement 150 ms sans archive ZIP)
  static Future<void> downloadBatch(
    List<DownloadTarget> targets, {
    Duration delay = const Duration(milliseconds: 150),
    void Function(int current, int total)? onProgress,
  }) async {
    for (int i = 0; i < targets.length; i++) {
      await triggerDownload(targets[i].url, targets[i].filename);
      onProgress?.call(i + 1, targets.length);
      if (i < targets.length - 1) {
        await Future.delayed(delay);
      }
    }
  }

  /// Copie d'une image dans le presse-papier
  static Future<bool> copyImageToClipboard(String imageUrl) async {
    try {
      await Clipboard.setData(ClipboardData(text: imageUrl));
      return true;
    } catch (_) { return false; }
  }
}
