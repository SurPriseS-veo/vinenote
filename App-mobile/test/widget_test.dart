import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:vine_app/core/services/auth_service.dart';
import 'package:vine_app/main.dart';
import 'package:vine_app/models/vine_item.dart';
import 'package:vine_app/ui/screens/settings_screen.dart';
import 'package:vine_app/ui/widgets/item_detail_panel.dart';

import 'support/fake_api.dart';

final _session = 'vns_${'a' * 64}';

const _item = {
  'asin': 'B0TEST0001',
  'title': 'Lampe de bureau',
  'imageUrl': '',
  'orderDate': '2026-11-02T09:00:00.000Z',
  'price': '24,99 €',
  'status': 'received',
  'photos': <Object>[],
  'createdAt': '2026-11-02T09:00:00.000Z',
  'updatedAt': '2026-11-02T09:00:00.000Z',
};

/// Instance avec un compte, une session valide sur l'appareil et un article.
FakeApi _instance() => FakeApi()
  ..on('GET /v1/status', (_) => {'setupRequired': false})
  ..on('GET /v1/me', (_) => {'user': adminJson})
  ..on('GET /v1/household', (_) => {'name': 'Foyer test', 'accountStats': null})
  ..on('GET /v1/items', (_) => {'items': [_item], 'nextCursor': null})
  ..on('GET /v1/items/B0TEST0001', (_) => _item)
  ..on('GET /v1/items/counts', (_) => {
    'total': 1,
    'ordered': 0,
    'received': 1,
    'testing': 0,
    'reviewed': 0,
    'validated': 0,
    'updatedAt': '2026-11-02T09:00:00.000Z',
  });

void main() {
  setUpAll(() => initializeDateFormatting('fr_FR', null));

  testWidgets('L’application accepte un écran d’entrée fourni par le test', (tester) async {
    await tester.pumpWidget(const VineApp(home: Scaffold(body: Text('Entrée de test'))));
    expect(find.text('Entrée de test'), findsOneWidget);
    expect(tester.widget<MaterialApp>(find.byType(MaterialApp)).theme!.brightness, Brightness.dark);
  });

  testWidgets('Avec une session valide, l’application ouvre la liste des articles', (tester) async {
    final api = _instance();
    final auth = AuthService(store: MemoryStore(server: FakeApi.origin, token: _session), web: false);
    await tester.pumpWidget(VineApp(home: AuthGate(auth: auth)));
    await tester.pump();
    await tester.pump();

    expect(find.text('Lampe de bureau'), findsWidgets);
    expect(api.requests.where((request) => request.url.path == '/v1/items').first.headers['authorization'], 'Bearer $_session');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Sans session, l’application demande la connexion', (tester) async {
    final api = _instance();
    final auth = AuthService(store: MemoryStore(server: FakeApi.origin), web: false);
    await tester.pumpWidget(VineApp(home: AuthGate(auth: auth)));
    await tester.pump();

    expect(find.text('Votre espace Vine'), findsOneWidget);
    expect(find.text('Se connecter'), findsOneWidget);
    expect(api.count('GET /v1/items'), 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Une session perdue referme les écrans ouverts et ramène à la connexion', (tester) async {
    final api = _instance();
    final store = MemoryStore(server: FakeApi.origin, token: _session);
    final auth = AuthService(store: store, web: false);
    await tester.pumpWidget(VineApp(home: AuthGate(auth: auth)));
    await tester.pump();
    await tester.pump();
    expect(auth.stage, AuthStage.signedIn);

    // Le serveur ne reconnaît plus la session au moment où les réglages s'ouvrent.
    api.fail('GET /v1/tokens', 401, 'Session expirée.');
    api.fail('GET /v1/photos/usage', 401, 'Session expirée.');
    api.fail('GET /v1/users', 401, 'Session expirée.');
    await tester.tap(find.byIcon(Icons.settings_rounded));
    await tester.pumpAndSettle();

    expect(auth.stage, AuthStage.signedOut);
    expect(store.token, isNull);
    expect(find.byType(SettingsScreen), findsNothing);
    expect(find.text('Se connecter'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Les onglets principaux, le menu Filtres et les onglets de fiche fonctionnent sans débordement', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final api = _instance();
    final auth = AuthService(store: MemoryStore(server: FakeApi.origin, token: _session), web: false);
    await tester.pumpWidget(VineApp(home: AuthGate(auth: auth)));
    await tester.pump();
    await tester.pump();

    // 3 onglets métier + bouton Filtres
    expect(find.text('À faire'), findsOneWidget);
    expect(find.text('IA prêts'), findsOneWidget);
    expect(find.text('Tous'), findsOneWidget);
    expect(find.text('Filtres'), findsOneWidget);

    // 3 onglets de la fiche détail sur grand écran
    expect(find.text('Avis & IA'), findsOneWidget);
    expect(find.text('Photos (0)'), findsOneWidget);
    expect(find.text('Devenir & Infos'), findsOneWidget);

    // Ouverture du menu Filtres et sélection d'une étape précise
    await tester.tap(find.text('Filtres'));
    await tester.pumpAndSettle();
    expect(find.text('Affiner la liste'), findsOneWidget);
    await tester.tap(find.text('Validé'));
    await tester.pumpAndSettle();

    // Pilule du filtre secondaire actif + réinitialisation au clic
    expect(find.text('Validé'), findsOneWidget);
    await tester.tap(find.text('Validé'));
    await tester.pump();
    await tester.pump();

    // Changement d'onglet dans la fiche détail
    await tester.tap(find.text('Devenir & Infos'));
    await tester.pump();
    expect(find.text('Informations Amazon'), findsOneWidget);

    expect(api.count('GET /v1/items'), greaterThanOrEqualTo(1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Le bouton Fiche Amazon ouvre l’URL produit canonique pour un ASIN valide', (tester) async {
    expect(amazonProductUri('../bad'), isNull);
    expect(amazonProductUri('B0TEST0001').toString(), 'https://www.amazon.fr/dp/B0TEST0001');

    Uri? openedUri;
    final product = VineItem(
      id: 'B0TEST0001',
      asin: 'B0TEST0001',
      title: 'Lampe de bureau',
      imageUrl: '',
      orderDate: DateTime(2026, 11, 2),
      createdAt: DateTime(2026, 11, 2),
      updatedAt: DateTime(2026, 11, 2),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ItemDetailPanel(
            item: product,
            onOpenProductUrl: (uri) async {
              openedUri = uri;
              return true;
            },
          ),
        ),
      ),
    );

    expect(find.text('Fiche Amazon'), findsOneWidget);
    await tester.tap(find.text('Fiche Amazon'));
    await tester.pump();

    expect(openedUri, Uri.parse('https://www.amazon.fr/dp/B0TEST0001'));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
