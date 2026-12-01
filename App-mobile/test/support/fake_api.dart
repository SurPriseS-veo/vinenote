import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vine_app/core/api/api_client.dart';
import 'package:vine_app/core/services/auth_service.dart';

/// Faux serveur VineNote : réponses programmées par route, et journal des appels.
///
/// Aucune requête ne sort de la machine : le client HTTP de l'application est
/// remplacé le temps du test.
class FakeApi {
  static const origin = 'https://vinenote.test';

  /// Appels reçus, dans l'ordre : « GET /v1/tokens », « POST /v1/photos/cleanup »…
  final calls = <String>[];

  /// Requêtes reçues, pour lire un corps, un paramètre ou un en-tête.
  final requests = <http.Request>[];
  final _routes = <String, FutureOr<http.Response> Function(http.Request)>{};

  /// Branche ce faux serveur sur le client de l'application jusqu'à la fin du test.
  FakeApi() {
    ApiClient.instance
      ..useHttpClient(MockClient(_handle))
      ..useServer(origin)
      ..useToken(null);
    addTearDown(() {
      ApiClient.instance
        ..useServer('')
        ..useToken(null)
        ..onUnauthorized = null;
    });
  }

  /// Réponse JSON de [route] (« GET /v1/status ») ; [reply] peut la calculer à chaque appel.
  void on(String route, Object? Function(http.Request request) reply, {int status = 200}) =>
      _routes[route] = (request) => json(reply(request), status);

  /// Refus du serveur, avec son message.
  void fail(String route, int status, String message) => on(route, (_) => {'error': message}, status: status);

  /// Réponse quelconque (corps non JSON, panne réseau…).
  void raw(String route, FutureOr<http.Response> Function(http.Request request) reply) => _routes[route] = reply;

  int count(String route) => calls.where((call) => call == route).length;

  /// Dernier corps JSON reçu par [route].
  Map<String, dynamic> body(String route) {
    final request = requests.lastWhere((request) => '${request.method} ${request.url.path}' == route);
    return jsonDecode(request.body) as Map<String, dynamic>;
  }

  static http.Response json(Object? body, [int status = 200]) => http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  Future<http.Response> _handle(http.Request request) async {
    final route = '${request.method} ${request.url.path}';
    calls.add(route);
    requests.add(request);
    final reply = _routes[route];
    return reply == null ? json({'error': 'Route inconnue.'}, 404) : await reply(request);
  }
}

/// Ce que l'application installée garderait sur l'appareil.
class MemoryStore implements SessionStore {
  String? server;
  String? token;
  MemoryStore({this.server, this.token});

  @override
  Future<String?> readServer() async => server;
  @override
  Future<void> writeServer(String? value) async => server = value;
  @override
  Future<String?> readToken() async => token;
  @override
  Future<void> writeToken(String? value) async => token = value;
}

const adminJson = {'id': 1, 'username': 'alice', 'displayName': 'Alice', 'role': 'admin'};
const memberJson = {'id': 2, 'username': 'bob', 'displayName': 'Bob', 'role': 'member'};
