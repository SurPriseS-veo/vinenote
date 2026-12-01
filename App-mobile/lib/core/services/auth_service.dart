import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/app_user.dart';
import '../api/api_client.dart';

/// Où en est l'application vis-à-vis du serveur.
enum AuthStage {
  loading,

  /// Application installée : l'adresse du serveur n'a pas encore été saisie.
  needsServer,

  /// Le serveur ne répond pas ; [AuthService.error] dit pourquoi.
  unreachable,

  /// Instance neuve : aucun compte, le premier créé sera l'administrateur.
  needsSetup,
  signedOut,
  signedIn,
}

/// Ce que l'application installée garde sur l'appareil. Rien sur le Web, où la
/// session est un cookie tenu par le navigateur.
abstract class SessionStore {
  Future<String?> readServer();
  Future<void> writeServer(String? server);
  Future<String?> readToken();
  Future<void> writeToken(String? token);
}

/// Adresse du serveur dans les préférences, jeton de session dans le coffre du système.
class DeviceSessionStore implements SessionStore {
  const DeviceSessionStore();
  static const _serverKey = 'vinenote.server';
  static const _tokenKey = 'vinenote.session';
  static const _vault = FlutterSecureStorage();

  @override
  Future<String?> readServer() async => (await SharedPreferences.getInstance()).getString(_serverKey);

  @override
  Future<void> writeServer(String? server) async {
    final preferences = await SharedPreferences.getInstance();
    if (server == null) {
      await preferences.remove(_serverKey);
    } else {
      await preferences.setString(_serverKey, server);
    }
  }

  @override
  Future<String?> readToken() async {
    try {
      return await _vault.read(key: _tokenKey);
    } on PlatformException catch (error) {
      // Coffre illisible (clé du système perdue ou remplacée) : la session est perdue, on se reconnecte.
      debugPrint('Coffre du système illisible (${error.code}) : session oubliée.');
      await _vault.delete(key: _tokenKey);
      return null;
    }
  }

  @override
  Future<void> writeToken(String? token) =>
      token == null ? _vault.delete(key: _tokenKey) : _vault.write(key: _tokenKey, value: token);
}

/// Adresse saisie par l'utilisateur → origine du serveur (« https://vinenote.exemple.fr »).
///
/// L'application installée exige HTTPS : le jeton de session voyage dans un
/// en-tête. HTTP n'est admis qu'en développement ([allowHttp]).
String normalizeServerUrl(String input, {bool allowHttp = kDebugMode}) {
  final text = input.trim();
  final uri = Uri.tryParse(RegExp(r'^[a-z][a-z0-9+.-]*://', caseSensitive: false).hasMatch(text) ? text : 'https://$text');
  if (text.isEmpty || uri == null || uri.host.isEmpty) {
    throw const FormatException('Saisissez l’adresse de votre serveur VineNote, par exemple https://vinenote.exemple.fr.');
  }
  if (uri.userInfo.isNotEmpty || uri.hasQuery || uri.hasFragment || (uri.path.isNotEmpty && uri.path != '/')) {
    throw const FormatException('Saisissez seulement l’adresse du serveur, sans chemin ni identifiants.');
  }
  if (uri.scheme != 'https' && !(allowHttp && uri.scheme == 'http')) {
    throw const FormatException('L’application exige une adresse en HTTPS.');
  }
  return uri.origin;
}

/// Session de l'utilisateur sur son serveur VineNote.
class AuthService extends ChangeNotifier {
  AuthService({ApiClient? api, this._store = const DeviceSessionStore(), bool? web})
      : _api = api ?? ApiClient.instance, _web = web ?? kIsWeb {
    _api.onUnauthorized = _sessionLost;
  }
  static final AuthService instance = AuthService();

  final ApiClient _api;
  final SessionStore _store;
  final bool _web;

  AuthStage stage = AuthStage.loading;
  AppUser? user;
  String? error;

  String get server => _api.baseUrl;

  /// Au lancement : retrouve le serveur et la session enregistrés, puis interroge le serveur.
  Future<void> start() async {
    _set(AuthStage.loading);
    if (!_web) {
      final server = await _store.readServer();
      if (server == null) return _set(AuthStage.needsServer);
      _api.useServer(server);
      _api.useToken(await _store.readToken());
    }
    await refresh();
  }

  /// Interroge le serveur : instance neuve, session valide ou connexion à faire.
  Future<void> refresh() async {
    try {
      final status = await _api.get('/v1/status', session: false);
      // Une autre adresse peut répondre « 200 » avec une page quelconque.
      if (status is! Map<String, dynamic> || status['setupRequired'] is! bool) {
        throw const ApiException(0, 'Cette adresse ne répond pas comme un serveur VineNote.');
      }
      if (status['setupRequired'] == true) return _set(AuthStage.needsSetup);
      if (!_web && !_api.hasToken) return _set(AuthStage.signedOut);
      try {
        final me = await _api.get('/v1/me', session: false) as Map<String, dynamic>;
        user = AppUser.fromJson(me['user'] as Map<String, dynamic>);
        _set(AuthStage.signedIn);
      } on ApiException catch (failure) {
        if (!failure.unauthorized) rethrow;
        await _forgetSession();
        _set(AuthStage.signedOut);
      }
    } on ApiException catch (failure) {
      error = failure.message;
      _set(AuthStage.unreachable);
    }
  }

  /// Application installée : enregistre l'adresse du serveur, puis l'interroge.
  Future<void> useServer(String input) async {
    final server = normalizeServerUrl(input);
    _api.useServer(server);
    _api.useToken(null);
    await _store.writeToken(null);
    await _store.writeServer(server);
    await refresh();
  }

  /// Application installée : oublie le serveur et sa session, pour en saisir un autre.
  Future<void> forgetServer() async {
    await _forgetSession();
    await _store.writeServer(null);
    _api.useServer('');
    _set(AuthStage.needsServer);
  }

  /// Instance neuve : crée le compte administrateur et ouvre sa session.
  Future<void> setup({
    required String username,
    required String displayName,
    required String password,
    String? householdName,
  }) async {
    final created = await _api.post('/v1/setup', session: false, body: {
      'username': username,
      'displayName': displayName,
      'password': password,
      if (householdName != null && householdName.trim().isNotEmpty) 'householdName': householdName.trim(),
    }) as Map<String, dynamic>;
    // Le serveur ouvre une session par cookie ; l'application installée demande ensuite son jeton.
    if (!_web) return login(username, password);
    user = AppUser.fromJson(created['user'] as Map<String, dynamic>);
    _set(AuthStage.signedIn);
  }

  Future<void> login(String username, String password) async {
    final session = await _api.post('/v1/auth/login', session: false, body: {
      'username': username,
      'password': password,
      'mode': _web ? 'cookie' : 'token',
      if (!_web) 'label': 'Application Android',
    }) as Map<String, dynamic>;
    if (!_web) {
      final token = session['token'] as String;
      _api.useToken(token);
      await _store.writeToken(token);
    }
    user = AppUser.fromJson(session['user'] as Map<String, dynamic>);
    _set(AuthStage.signedIn);
  }

  Future<void> logout() async {
    try {
      await _api.post('/v1/auth/logout', session: false);
    } on ApiException catch (failure) {
      // Serveur injoignable ou session déjà fermée : l'appareil oublie la session dans tous les cas.
      debugPrint('Déconnexion côté serveur non confirmée : ${failure.message}');
    }
    await _forgetSession();
    _set(AuthStage.signedOut);
  }

  /// Nom affiché modifié dans les réglages.
  void updateUser(AppUser updated) {
    user = updated;
    notifyListeners();
  }

  // Le serveur ne reconnaît plus la session (expirée, mot de passe changé ailleurs).
  void _sessionLost() {
    if (stage != AuthStage.signedIn) return;
    _forgetSession();
    _set(AuthStage.signedOut);
  }

  Future<void> _forgetSession() async {
    user = null;
    _api.useToken(null);
    if (!_web) await _store.writeToken(null);
  }

  void _set(AuthStage next) {
    stage = next;
    if (next != AuthStage.unreachable) error = null;
    notifyListeners();
  }
}
