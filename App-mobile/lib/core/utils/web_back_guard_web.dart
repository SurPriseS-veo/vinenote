import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/services.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:web/web.dart' as web;

/// Bouton retour du téléphone dans la PWA.
///
/// Flutter ajoute son entrée d'historique au démarrage, avant tout appui de
/// l'utilisateur. Firefox et Chrome sautent ces entrées « sans interaction » :
/// le retour quittait l'appli sans que Flutter ne le voie. Ici, l'entrée de
/// garde est ajoutée pendant un appui réel, et chaque retour est transmis à
/// Flutter (fiche, fenêtre, filtre…) avant de remettre la garde en place.
class WebBackGuard {
  static const String _tag = 'vinenote-back-guard';
  static bool _installed = false;
  static bool _holding = false;
  static Timer? _holdTimer;

  /// À appeler tout au début de main(), avant runApp.
  static void install() {
    if (_installed) return;
    _installed = true;
    // Désactive la gestion d'historique du moteur Flutter : on la fait ici.
    setUrlStrategy(null);
    web.window.addEventListener('popstate', _onPopState.toJS);
    // La garde n'est fiable que si elle naît d'une vraie interaction.
    for (final type in const ['pointerdown', 'keydown']) {
      web.window.addEventListener(type, _onUserActivation.toJS, true.toJS);
    }
  }

  static bool get _onGuard {
    final state = web.window.history.state;
    return state != null &&
        state.isA<JSString>() &&
        (state as JSString).toDart == _tag;
  }

  static void _pushGuard() {
    if (_onGuard) return;
    web.window.history.pushState(_tag.toJS, '');
  }

  static void _onUserActivation(web.Event _) {
    if (_holding) {
      // L'utilisateur reprend la main : il ne voulait pas quitter.
      _holdTimer?.cancel();
      _holding = false;
    }
    _pushGuard();
  }

  static void _onPopState(web.PopStateEvent event) {
    if (_onGuard) return; // Retour « avant » vers la garde : rien à faire.
    // Retour arrière : on est revenu sur l'entrée de base. Flutter décide.
    final message = const JSONMethodCodec().encodeMethodCall(
      const MethodCall('popRoute'),
    );
    ServicesBinding.instance.channelBuffers.push(
      SystemChannels.navigation.name,
      message,
      (_) {
        if (!_holding) _pushGuard();
      },
    );
  }

  /// Écran principal sans rien à fermer : on laisse l'historique sur l'entrée
  /// de base pendant [window]. Un second retour quitte alors l'appli.
  static void holdForExit(Duration window) {
    _holding = true;
    _holdTimer?.cancel();
    _holdTimer = Timer(window, () {
      _holding = false;
      _pushGuard();
    });
  }

  static bool get isActive => _installed;
}
