/// Utilitaires de manipulation et d'optimisation d'images.
String getOptimizedAmazonImageUrl(String url, {int size = 160}) {
  if (url.isEmpty) return url;
  final uri = Uri.tryParse(url);
  if (uri == null) return url;
  final host = uri.host.toLowerCase();
  if (!host.contains('media-amazon.com') &&
      !host.contains('images-amazon.com') &&
      !host.contains('ssl-images-amazon.com')) {
    return url;
  }

  // Si l'URL contient déjà un modificateur de taille Amazon (ex: ._AC_SY200_.jpg ou ._SL1500_.jpg)
  final modifierRegex = RegExp(r'\._[^/]+_\.');
  if (modifierRegex.hasMatch(url)) {
    return url.replaceFirst(modifierRegex, '._SL${size}_.');
  }

  // Sinon insérer le modificateur de redimensionnement avant l'extension finale
  final extRegex = RegExp(r'\.(jpe?g|png|webp)$', caseSensitive: false);
  if (extRegex.hasMatch(url)) {
    return url.replaceFirstMapped(extRegex, (m) => '._SL${size}_.${m.group(1)}');
  }

  return url;
}
