import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:web/web.dart' as web;

/// Gestion fiable du bouton retour du navigateur (PC, mobile et PWA).
///
/// Chrome et Firefox appliquent la « History Manipulation Intervention » :
/// tout appel à `history.pushState` effectué sans geste utilisateur actif
/// (comme `pointerdown` sur écran tactile, ou un rappel `popstate` / `Timer`)
/// marque l'entrée précédente comme « à sauter » au prochain retour arrière,
/// ce qui éjecte l'utilisateur hors de l'application.
///
/// Règles appliquées ici :
/// 1. Ne jamais appeler `pushState` sans activation utilisateur réelle
///    (`navigator.userActivation.isActive`, sur `pointerup` / `click` / `keydown`).
/// 2. Ne jamais appeler `pushState` dans `popstate` ni dans un `Timer`, et au
///    plus une fois par geste utilisateur.
/// 3. Synchroniser chaque route Flutter empilée (fiche mobile, Paramètres,
///    Filtres, boîtes de dialogue) via [navigatorObserver] afin que plusieurs
///    retours arrière consécutifs ferment chaque niveau sans quitter l'appli.
class WebBackGuard {
  static const String _prefix = 'vinenote-back:';
  static bool _installed = false;
  static int _currentDepth = 0;
  static int _silentPops = 0;
  static bool _poppingFromBrowser = false;
  static bool _pushedInGesture = false;

  static final NavigatorObserver navigatorObserver = _WebBackNavigatorObserver();

  /// À appeler tout au début de main(), avant runApp.
  static void install() {
    if (_installed) return;
    _installed = true;
    // Désactive la gestion d'historique du moteur Flutter : on la fait ici.
    setUrlStrategy(null);
    _currentDepth = _readDepth();
    web.window.addEventListener('popstate', _onPopState.toJS);
    // Phase de bouillonnement (capture = false) : laisse d'abord Flutter
    // empiler une éventuelle route (Navigator.push), puis pose la garde de
    // base si aucun pushState n'a déjà eu lieu pendant ce geste.
    for (final type in const ['pointerup', 'click', 'keydown']) {
      web.window.addEventListener(type, _onUserActivation.toJS);
    }
  }

  static int _readDepth() {
    final state = web.window.history.state;
    if (state == null || !state.isA<JSString>()) return 0;
    final raw = (state as JSString).toDart;
    if (!raw.startsWith(_prefix)) return 0;
    return int.tryParse(raw.substring(_prefix.length)) ?? 0;
  }

  static bool get _hasUserActivation {
    try {
      return web.window.navigator.userActivation.isActive;
    } catch (_) {
      // Navigateur ancien sans UserActivation API : on s'appuie sur l'événement.
      return true;
    }
  }

  static bool _pushNextEntry() {
    if (!_installed || !_hasUserActivation || _pushedInGesture || _silentPops > 0) {
      return false;
    }
    final nextDepth = _currentDepth + 1;
    web.window.history.pushState('$_prefix$nextDepth'.toJS, '');
    _currentDepth = nextDepth;
    _pushedInGesture = true;
    // Autorise le prochain geste utilisateur à pousser une nouvelle entrée.
    scheduleMicrotask(() => _pushedInGesture = false);
    return true;
  }

  static void _onUserActivation(web.Event _) {
    // Sur l'entrée de base (profondeur 0), le premier geste réel pose une
    // garde unique afin que le bouton retour reste dans l'application.
    if (_currentDepth == 0) {
      _pushNextEntry();
    }
  }

  /// Appelé par [navigatorObserver] quand une route (fiche, réglages, modale)
  /// est empilée au-dessus de l'écran principal.
  static bool _onRoutePushed() {
    if (!_installed) return false;
    return _pushNextEntry();
  }

  /// Appelé par [navigatorObserver] quand une route suivie se ferme.
  /// Si la fermeture vient d'un bouton interne (pas du bouton retour du
  /// navigateur), on recule silencieusement d'un cran dans l'historique.
  static void _onRoutePopped() {
    if (!_installed || _poppingFromBrowser) return;
    if (_currentDepth <= 0) return;
    _silentPops++;
    web.window.history.back();
  }

  static void _onPopState(web.PopStateEvent event) {
    final newDepth = _readDepth();
    if (_silentPops > 0) {
      _silentPops--;
      _currentDepth = newDepth;
      return;
    }
    if (newDepth >= _currentDepth) {
      // Navigation « suivant » : on synchronise simplement la profondeur.
      _currentDepth = newDepth;
      return;
    }

    // Retour arrière réel : on transmet à Flutter sans rappeler pushState ici.
    _currentDepth = newDepth;
    _poppingFromBrowser = true;
    final message = const JSONMethodCodec().encodeMethodCall(
      const MethodCall('popRoute'),
    );
    ServicesBinding.instance.channelBuffers.push(
      SystemChannels.navigation.name,
      message,
      (_) {
        _poppingFromBrowser = false;
      },
    );
  }

  /// Conservé pour compatibilité avec l'écran principal : comme aucun pushState
  /// n'est fait sans geste utilisateur, on reste déjà sur l'entrée de base
  /// jusqu'au prochain clic/appui de l'utilisateur (un second retour immédiat
  /// quitte donc l'application).
  static void holdForExit(Duration window) {}

  static bool get isActive => _installed;
}

class _WebBackNavigatorObserver extends NavigatorObserver {
  final Set<Route<dynamic>> _trackedRoutes = <Route<dynamic>>{};

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute == null) return;
    if (WebBackGuard._onRoutePushed()) {
      _trackedRoutes.add(route);
    }
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_trackedRoutes.remove(route)) {
      WebBackGuard._onRoutePopped();
    }
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_trackedRoutes.remove(route)) {
      WebBackGuard._onRoutePopped();
    }
  }
}
