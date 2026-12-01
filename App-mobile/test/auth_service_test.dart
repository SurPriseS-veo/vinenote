import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:vine_app/core/api/api_client.dart';
import 'package:vine_app/core/services/auth_service.dart';

import 'support/fake_api.dart';

final _session = 'vns_${'a' * 64}';
Matcher _refusal(String message) => isA<ApiException>().having((error) => error.message, 'message', message);

void main() {
  group('Adresse du serveur', () {
    test('la saisie est ramenée à l’origine du serveur', () {
      expect(normalizeServerUrl(' vinenote.exemple.fr '), 'https://vinenote.exemple.fr');
      expect(normalizeServerUrl('https://vinenote.exemple.fr/'), 'https://vinenote.exemple.fr');
      expect(normalizeServerUrl('HTTPS://VineNote.Exemple.fr:8443'), 'https://vinenote.exemple.fr:8443');
      expect(normalizeServerUrl('vinenote.exemple.fr:8443'), 'https://vinenote.exemple.fr:8443');
    });

    test('HTTP hors développement, chemins et identifiants sont refusés', () {
      for (final input in [
        '',
        '   ',
        'http://vinenote.exemple.fr',
        'ftp://vinenote.exemple.fr',
        'https://vinenote.exemple.fr/app',
        'https://vinenote.exemple.fr?serveur=1',
        'https://vinenote.exemple.fr#accueil',
        'https://alice:secret@vinenote.exemple.fr',
      ]) {
        expect(() => normalizeServerUrl(input, allowHttp: false), throwsFormatException, reason: '« $input »');
      }
      expect(normalizeServerUrl('http://192.168.1.20:8080', allowHttp: true), 'http://192.168.1.20:8080');
    });
  });

  group('Application installée', () {
    late FakeApi api;
    late MemoryStore store;
    AuthService open() => AuthService(store: store, web: false);

    setUp(() {
      api = FakeApi();
      store = MemoryStore(server: FakeApi.origin);
      api.on('GET /v1/status', (_) => {'setupRequired': false});
    });

    test('sans adresse enregistrée, le serveur est demandé avant toute requête', () async {
      store = MemoryStore();
      final auth = open();
      await auth.start();
      expect(auth.stage, AuthStage.needsServer);
      expect(api.calls, isEmpty);

      api.on('GET /v1/status', (_) => {'setupRequired': true});
      await auth.useServer('vinenote.test');
      expect(store.server, FakeApi.origin);
      expect(auth.stage, AuthStage.needsSetup);
    });

    test('la connexion garde le jeton dans le coffre et l’envoie en en-tête', () async {
      api.on('POST /v1/auth/login', (_) => {'user': adminJson, 'token': _session});
      api.on('GET /v1/household', (_) => {'name': 'Foyer'});
      final auth = open();
      await auth.start();
      expect(auth.stage, AuthStage.signedOut);
      expect(api.count('GET /v1/me'), 0, reason: 'sans jeton, la session n’est pas interrogée');

      await auth.login('alice', 'une phrase assez longue');
      expect(auth.stage, AuthStage.signedIn);
      expect(auth.user!.isAdmin, isTrue);
      expect(store.token, _session);
      expect(api.body('POST /v1/auth/login'), {
        'username': 'alice',
        'password': 'une phrase assez longue',
        'mode': 'token',
        'label': 'Application Android',
      });

      await ApiClient.instance.get('/v1/household');
      expect(api.requests.last.headers['authorization'], 'Bearer $_session');
    });

    test('au lancement, une session que le serveur refuse est oubliée', () async {
      store.token = _session;
      api.fail('GET /v1/me', 401, 'Session expirée.');
      final auth = open();
      await auth.start();
      expect(auth.stage, AuthStage.signedOut);
      expect(store.token, isNull);
      expect(ApiClient.instance.hasToken, isFalse);
    });

    test('une session perdue en cours d’usage ramène à la connexion', () async {
      store.token = _session;
      api.on('GET /v1/me', (_) => {'user': adminJson});
      final auth = open();
      await auth.start();
      expect(auth.stage, AuthStage.signedIn);

      api.fail('GET /v1/items/counts', 401, 'Session expirée.');
      await expectLater(ApiClient.instance.get('/v1/items/counts'), throwsA(_refusal('Session expirée.')));
      await pumpEventQueue();
      expect(auth.stage, AuthStage.signedOut);
      expect(auth.user, isNull);
      expect(store.token, isNull);
    });

    test('un mot de passe faux rend le message du serveur sans rien fermer', () async {
      api.fail('POST /v1/auth/login', 401, 'Identifiant ou mot de passe incorrect.');
      final auth = open();
      await auth.start();
      await expectLater(auth.login('alice', 'faux'), throwsA(_refusal('Identifiant ou mot de passe incorrect.')));
      expect(auth.stage, AuthStage.signedOut);
      expect(store.token, isNull);
    });

    test('premier compte : création, puis session par jeton', () async {
      api.on('GET /v1/status', (_) => {'setupRequired': true});
      api.on('POST /v1/setup', (_) => {'user': adminJson});
      api.on('POST /v1/auth/login', (_) => {'user': adminJson, 'token': _session});
      final auth = open();
      await auth.start();
      expect(auth.stage, AuthStage.needsSetup);

      await auth.setup(
        username: 'alice',
        displayName: 'Alice',
        password: 'une phrase assez longue',
        householdName: '  Famille Martin ',
      );
      expect(api.body('POST /v1/setup'), {
        'username': 'alice',
        'displayName': 'Alice',
        'password': 'une phrase assez longue',
        'householdName': 'Famille Martin',
      });
      expect(auth.stage, AuthStage.signedIn);
      expect(store.token, _session);
    });

    test('une adresse qui n’est pas un serveur VineNote est signalée', () async {
      api.raw('GET /v1/status', (_) => http.Response('<html>Bienvenue</html>', 200));
      final auth = open();
      await auth.start();
      expect(auth.stage, AuthStage.unreachable);
      expect(auth.error, 'Cette adresse ne répond pas comme un serveur VineNote.');
    });

    test('serveur injoignable : l’erreur est dite, un nouvel essai repart', () async {
      api.raw('GET /v1/status', (_) => throw http.ClientException('Connection refused'));
      final auth = open();
      await auth.start();
      expect(auth.stage, AuthStage.unreachable);
      expect(auth.error, 'Serveur injoignable. Vérifiez votre connexion.');

      api.on('GET /v1/status', (_) => {'setupRequired': false});
      await auth.refresh();
      expect(auth.stage, AuthStage.signedOut);
      expect(auth.error, isNull);
    });

    test('la déconnexion oublie le jeton même si le serveur ne répond plus', () async {
      store.token = _session;
      api.on('GET /v1/me', (_) => {'user': adminJson});
      final auth = open();
      await auth.start();
      api.raw('POST /v1/auth/logout', (_) => throw http.ClientException('offline'));

      await auth.logout();
      expect(auth.stage, AuthStage.signedOut);
      expect(store.token, isNull);
      expect(ApiClient.instance.hasToken, isFalse);
    });

    test('changer de serveur oublie l’adresse et la session', () async {
      store.token = _session;
      api.on('GET /v1/me', (_) => {'user': adminJson});
      final auth = open();
      await auth.start();

      await auth.forgetServer();
      expect(auth.stage, AuthStage.needsServer);
      expect(store.server, isNull);
      expect(store.token, isNull);
      expect(ApiClient.instance.hasServer, isFalse);
    });
  });

  group('Navigateur', () {
    test('la session est un cookie : aucun jeton n’est gardé ni envoyé', () async {
      final api = FakeApi();
      final store = MemoryStore();
      api.on('GET /v1/status', (_) => {'setupRequired': false});
      api.on('GET /v1/me', (_) => {'user': memberJson});
      api.on('POST /v1/auth/login', (_) => {'user': memberJson});
      final auth = AuthService(store: store, web: true);

      await auth.start();
      expect(auth.stage, AuthStage.signedIn);
      expect(auth.user!.isAdmin, isFalse);

      await auth.login('bob', 'une phrase assez longue');
      expect(api.body('POST /v1/auth/login')['mode'], 'cookie');
      expect(store.server, isNull);
      expect(store.token, isNull);
      expect(api.requests.any((request) => request.headers.containsKey('authorization')), isFalse);
    });
  });

  group('Client HTTP', () {
    test('un refus rend le message du serveur, sinon un message générique', () async {
      final api = FakeApi();
      api.fail('PATCH /v1/household', 403, 'Réservé à l’administrateur.');
      api.raw('GET /v1/export', (_) => http.Response('Bad Gateway', 502));
      await expectLater(
        ApiClient.instance.patch('/v1/household', {'name': 'Foyer'}),
        throwsA(_refusal('Réservé à l’administrateur.')),
      );
      await expectLater(
        ApiClient.instance.get('/v1/export'),
        throwsA(_refusal('Le serveur a refusé la demande (502).')),
      );
    });

    test('les paramètres sont encodés dans l’adresse', () {
      FakeApi();
      expect(
        ApiClient.instance.uri('/v1/items', {'status': 'received', 'search': 'lampe à pince'}).toString(),
        '${FakeApi.origin}/v1/items?status=received&search=lampe+%C3%A0+pince',
      );
    });

    test('un lien de téléchargement ne peut désigner que ce serveur', () {
      FakeApi();
      final ticket = 'a' * 64;
      expect(
        ApiClient.instance.downloadUri({'path': '/v1/downloads/$ticket'}).toString(),
        '${FakeApi.origin}/v1/downloads/$ticket',
      );
      for (final link in <Object?>[
        {'path': '@ailleurs.exemple/v1/downloads/$ticket'},
        {'path': '//ailleurs.exemple/v1/downloads/$ticket'},
        {'path': '/v1/downloads/$ticket?suite=1'},
        {'path': '/v1/export'},
        {'path': 42},
        <String, Object>{},
        null,
      ]) {
        expect(
          () => ApiClient.instance.downloadUri(link),
          throwsA(_refusal('Lien de téléchargement invalide.')),
          reason: '$link',
        );
      }
      expect(() => ApiClient.instance.uri('@ailleurs.exemple/v1/status'), throwsA(_refusal('Chemin invalide.')));
      expect(() => ApiClient.instance.uri('//ailleurs.exemple/v1/status'), throwsA(_refusal('Chemin invalide.')));
    });

    test('sans adresse de serveur, aucune requête ne part', () {
      final api = FakeApi();
      ApiClient.instance.useServer('');
      expect(() => ApiClient.instance.get('/v1/status'), throwsA(_refusal('Adresse du serveur manquante.')));
      expect(api.calls, isEmpty);
    });
  });
}
