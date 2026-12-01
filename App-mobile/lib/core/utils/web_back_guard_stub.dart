/// Hors web, le bouton retour est géré nativement par Flutter.
class WebBackGuard {
  static void install() {}
  static void holdForExit(Duration window) {}
  static bool get isActive => false;
}
