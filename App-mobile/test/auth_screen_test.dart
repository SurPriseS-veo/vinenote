import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:vine_app/core/services/auth_service.dart';
import 'package:vine_app/ui/screens/auth_screen.dart';

import 'support/fake_api.dart';

final _session = 'vns_${'a' * 64}';

/// L'écran d'entrée, redessiné à chaque changement de la session comme dans l'application.
Future<void> _show(WidgetTester tester, AuthService auth) async {
  tester.view.physicalSize = const Size(800, 1500);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: ListenableBuilder(listenable: auth, builder: (context, _) => AuthScreen(auth: auth)),
    ),
  );
  await auth.start();
  await tester.pump();
}

Finder _field(String label) => find.widgetWithText(TextField, label);

void main() {
  testWidgets('Instance neuve : le premier compte n’est créé qu’avec deux mots de passe identiques', (tester) async {
    final api = FakeApi();
    api.on('GET /v1/status', (_) => {'setupRequired': true});
    api.on('POST /v1/setup', (_) => {'user': adminJson});
    api.on('POST /v1/auth/login', (_) => {'user': adminJson, 'token': _session});
    final auth = AuthService(store: MemoryStore(server: FakeApi.origin), web: false);
    await _show(tester, auth);
    expect(find.text('Bienvenue'), findsOneWidget);

    await tester.enterText(_field('Identifiant'), ' Alice ');
    await tester.enterText(_field('Mot de passe'), 'une phrase assez longue');
    await tester.enterText(_field('Confirmer le mot de passe'), 'une autre phrase');
    await tester.tap(find.text('Créer le compte administrateur'));
    await tester.pump();
    expect(find.text('Les deux mots de passe ne sont pas identiques.'), findsOneWidget);
    expect(api.count('POST /v1/setup'), 0);

    await tester.enterText(_field('Confirmer le mot de passe'), 'une phrase assez longue');
    await tester.tap(find.text('Créer le compte administrateur'));
    await tester.pump();
    await tester.pump();
    expect(api.body('POST /v1/setup'), {
      'username': 'alice',
      'displayName': 'alice',
      'password': 'une phrase assez longue',
    });
    expect(auth.stage, AuthStage.signedIn);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Connexion : le refus du serveur est affiché, puis la session s’ouvre', (tester) async {
    final api = FakeApi();
    api.on('GET /v1/status', (_) => {'setupRequired': false});
    api.fail('POST /v1/auth/login', 401, 'Identifiant ou mot de passe incorrect.');
    final auth = AuthService(store: MemoryStore(server: FakeApi.origin), web: false);
    await _show(tester, auth);
    expect(find.text('Votre espace Vine'), findsOneWidget);

    await tester.tap(find.text('Se connecter'));
    await tester.pump();
    expect(find.text('Saisissez votre identifiant et votre mot de passe.'), findsOneWidget);
    expect(api.count('POST /v1/auth/login'), 0);

    await tester.enterText(_field('Identifiant'), ' Alice ');
    await tester.enterText(_field('Mot de passe'), 'mauvais mot de passe');
    await tester.tap(find.text('Se connecter'));
    await tester.pump();
    await tester.pump();
    expect(find.text('Identifiant ou mot de passe incorrect.'), findsOneWidget);
    expect(auth.stage, AuthStage.signedOut);

    api.on('POST /v1/auth/login', (_) => {'user': adminJson, 'token': _session});
    await tester.tap(find.text('Se connecter'));
    await tester.pump();
    await tester.pump();
    expect(api.body('POST /v1/auth/login')['username'], 'alice');
    expect(auth.stage, AuthStage.signedIn);
  });

  testWidgets('Application installée : l’adresse du serveur est demandée, vérifiée, et peut être changée', (
    tester,
  ) async {
    final api = FakeApi();
    api.on('GET /v1/status', (_) => {'setupRequired': false});
    final store = MemoryStore();
    final auth = AuthService(store: store, web: false);
    await _show(tester, auth);
    expect(find.text('Votre serveur VineNote'), findsOneWidget);
    expect(api.calls, isEmpty);

    await tester.enterText(_field('Adresse du serveur'), 'https://vinenote.test/app');
    await tester.tap(find.text('Continuer'));
    await tester.pump();
    expect(find.text('Saisissez seulement l’adresse du serveur, sans chemin ni identifiants.'), findsOneWidget);
    expect(api.calls, isEmpty);

    await tester.enterText(_field('Adresse du serveur'), 'vinenote.test');
    await tester.tap(find.text('Continuer'));
    await tester.pump();
    await tester.pump();
    expect(store.server, FakeApi.origin);
    expect(find.text('Votre espace Vine'), findsOneWidget);
    expect(find.text('Connecté à vinenote.test'), findsOneWidget);

    await tester.tap(find.text('Changer de serveur'));
    await tester.pump();
    await tester.pump();
    expect(store.server, isNull);
    expect(find.text('Votre serveur VineNote'), findsOneWidget);
  });

  testWidgets('Serveur injoignable : la cause est dite et un nouvel essai est proposé', (tester) async {
    final api = FakeApi();
    api.raw('GET /v1/status', (_) => throw http.ClientException('Connection refused'));
    final auth = AuthService(store: MemoryStore(server: FakeApi.origin), web: false);
    await _show(tester, auth);
    expect(find.text('Serveur injoignable'), findsOneWidget);
    expect(find.text('Serveur injoignable. Vérifiez votre connexion.'), findsOneWidget);

    api.on('GET /v1/status', (_) => {'setupRequired': false});
    await tester.tap(find.text('Réessayer'));
    await tester.pump();
    await tester.pump();
    expect(find.text('Votre espace Vine'), findsOneWidget);
    expect(find.text('Serveur injoignable. Vérifiez votre connexion.'), findsNothing);
  });

  testWidgets('L’écran d’entrée tient sur un petit téléphone', (tester) async {
    final api = FakeApi();
    api.on('GET /v1/status', (_) => {'setupRequired': true});
    final auth = AuthService(store: MemoryStore(server: FakeApi.origin), web: false);
    await _show(tester, auth);
    tester.view.physicalSize = const Size(320, 568);
    await tester.pump();
    expect(find.text('Bienvenue'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
