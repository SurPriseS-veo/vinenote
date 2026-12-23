import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Refus du serveur VineNote, ou serveur injoignable (`status` vaut alors 0).
class ApiException implements Exception {
  final int status;
  final String message;
  const ApiException(this.status, this.message);

  bool get unauthorized => status == 401;
  bool get unreachable => status == 0;

  @override
  String toString() => message;
}

/// Accès HTTP au serveur VineNote de l'utilisateur.
///
/// Web : l'application est servie par ce serveur ; la session est un cookie que
/// le navigateur joint de lui-même et que ce code ne voit jamais. Application
/// installée : l'utilisateur saisit l'adresse de son serveur, et la session est
/// un jeton envoyé en en-tête.
class ApiClient {
  ApiClient._();
  static final ApiClient instance = ApiClient._();

  http.Client _http = http.Client();
  String _baseUrl = kIsWeb ? Uri.base.origin : '';
  String? _token;

  /// Appelé quand le serveur ne reconnaît plus la session en cours.
  VoidCallback? onUnauthorized;

  String get baseUrl => _baseUrl;
  bool get hasServer => _baseUrl.isNotEmpty;
  bool get hasToken => _token != null;

  void useServer(String baseUrl) => _baseUrl = baseUrl;
  void useToken(String? token) => _token = token;

  @visibleForTesting
  void useHttpClient(http.Client client) => _http = client;

  /// En-têtes à joindre aux images chargées hors de ce client (vide sur le Web).
  Map<String, String> get authHeaders =>
      _token == null ? const {} : {'Authorization': 'Bearer $_token'};

  Uri uri(String path, [Map<String, String>? query]) {
    if (!hasServer) throw const ApiException(0, 'Adresse du serveur manquante.');
    // Accolé à l'adresse du serveur, un chemin sans « / » initial désignerait un autre hôte.
    if (!path.startsWith('/') || path.startsWith('//')) throw const ApiException(0, 'Chemin invalide.');
    final base = Uri.parse('$_baseUrl$path');
    return query == null || query.isEmpty ? base : base.replace(queryParameters: query);
  }

  static final _downloadPath = RegExp(r'^/v1/downloads/[a-f0-9]{64}$');

  /// Adresse d'un lien de téléchargement temporaire rendu par le serveur (`{path}`).
  /// Elle est ouverte hors de l'application : seul un téléchargement de ce serveur est accepté.
  Uri downloadUri(Object? link) {
    final path = link is Map ? link['path'] : null;
    if (path is! String || !_downloadPath.hasMatch(path)) {
      throw const ApiException(0, 'Lien de téléchargement invalide.');
    }
    return uri(path);
  }

  /// [session] à `false` : un refus 401 est une réponse normale (mot de passe
  /// faux, pas encore connecté), pas une session perdue.
  Future<dynamic> get(String path, {Map<String, String>? query, bool session = true}) =>
      _send('GET', uri(path, query), session: session);

  Future<dynamic> post(String path, {Object? body, bool session = true, Duration? timeout}) =>
      _send('POST', uri(path), body: body, session: session, timeout: timeout ?? const Duration(seconds: 30));

  Future<dynamic> patch(String path, Object body) => _send('PATCH', uri(path), body: body);

  Future<dynamic> delete(String path) => _send('DELETE', uri(path));

  Future<dynamic> upload(String path, Uint8List bytes, String contentType) => _send(
    'POST', uri(path), bytes: bytes, contentType: contentType, timeout: const Duration(minutes: 2));

  Future<dynamic> _send(
    String method,
    Uri uri, {
    Object? body,
    Uint8List? bytes,
    String? contentType,
    Duration timeout = const Duration(seconds: 30),
    bool session = true,
  }) async {
    final request = http.Request(method, uri)..headers.addAll(authHeaders);
    if (bytes != null) {
      request.headers['Content-Type'] = contentType!;
      request.bodyBytes = bytes;
    } else if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    final http.Response response;
    try {
      // Le délai couvre l'attente de la réponse comme sa lecture.
      response = await _http.send(request).then(http.Response.fromStream).timeout(timeout);
    } on TimeoutException {
      throw const ApiException(0, 'Le serveur ne répond pas. Réessayez.');
    } on http.ClientException {
      throw const ApiException(0, 'Serveur injoignable. Vérifiez votre connexion.');
    } on Exception catch (error) {
      // Certificat refusé, par exemple : hors du Web, tous les échecs réseau ne sont pas des ClientException.
      debugPrint('Connexion au serveur impossible : ${error.runtimeType}');
      throw const ApiException(0, 'Connexion au serveur impossible. Vérifiez son adresse et son certificat HTTPS.');
    }
    Object? data;
    try {
      data = response.bodyBytes.isEmpty ? null : jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      data = null; // réponse qui n'est pas du JSON : traitée selon son code ci-dessous
    }
    if (response.statusCode >= 200 && response.statusCode < 300) return data;
    if (response.statusCode == 401 && session) onUnauthorized?.call();
    throw ApiException(
      response.statusCode,
      data is Map && data['error'] is String
          ? data['error'] as String
          : 'Le serveur a refusé la demande (${response.statusCode}).',
    );
  }
}
