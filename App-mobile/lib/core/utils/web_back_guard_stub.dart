import 'package:flutter/widgets.dart';

/// Hors web, le bouton retour est géré nativement par Flutter.
class WebBackGuard {
  static final NavigatorObserver navigatorObserver = NavigatorObserver();
  static void install() {}
  static void holdForExit(Duration window) {}
  static bool get isActive => false;
}
