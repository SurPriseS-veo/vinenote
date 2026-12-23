import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vine_app/core/services/auth_service.dart';
import 'package:vine_app/models/app_user.dart';
import 'package:vine_app/models/household.dart';
import 'package:vine_app/ui/screens/settings_screen.dart';

import 'support/fake_api.dart';

final _newToken = 'vnt_${'b' * 64}';

Map<String, Object?> _token(int id, String name, String scope, String owner) => {
  'id': id,
  'name': name,
  'scope': scope,
  'prefix': 'vnt_0000000$id',
  'createdAt': '2026-11-01T10:00:00.000Z',
  'lastUsedAt': null,
  'owner': owner,
};

/// Instance de test : deux membres, un jeton chacun, trois photos.
class _Instance {
  final api = FakeApi();
  final tokens = [_token(5, 'Extension du bureau', 'import', 'alice'), _token(6, 'Agent de Bob', 'read', 'bob')];
  final auth = AuthService(store: MemoryStore(server: FakeApi.origin), web: false);
  Household? renamed;

  /// Téléchargements confiés au navigateur ou au système : « fichier <- adresse ».
  final downloads = <String>[];

  _Instance() {
    api.on('GET /v1/tokens', (_) => {'tokens': tokens});
    api.on('GET /v1/photos/usage', (_) => {'photos': 3, 'bytes': 3 * 1024 * 1024});
    api.on('GET /v1/users', (_) => {'users': [adminJson, memberJson]});
  }

  Future<void> show(WidgetTester tester, Map<String, Object> user, {Size size = const Size(800, 2600)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    auth
      ..user = AppUser.fromJson(user)
      ..stage = AuthStage.signedIn;
    await tester.pumpWidget(
      MaterialApp(
        home: SettingsScreen(
          user: AppUser.fromJson(user),
          household: const Household(name: 'Foyer test'),
          onHouseholdUpdated: (household) => renamed = household,
          auth: auth,
          download: (url, filename) async => downloads.add('$filename <- $url'),
        ),
      ),
    );
    await tester.pump();
  }
}

Finder _field(String label) => find.widgetWithText(TextField, label);

void main() {
  testWidgets('Un membre voit son compte, ses jetons et les photos, sans l’administration', (tester) async {
    final instance = _Instance();
    await instance.show(tester, memberJson);

    expect(find.text('@bob · Membre'), findsOneWidget);
    expect(find.text('3 photos · 3,0 Mo'), findsOneWidget);
    expect(find.text('Agent de Bob'), findsOneWidget);
    expect(find.text(FakeApi.origin), findsOneWidget);
    expect(find.text('Ajouter un membre'), findsNothing);
    expect(find.text('Nettoyer les anciennes photos'), findsNothing);
    expect(tester.widget<ListTile>(find.widgetWithText(ListTile, 'Foyer test')).onTap, isNull);
    expect(instance.api.count('GET /v1/users'), 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('L’administrateur renomme le foyer et ajoute un membre', (tester) async {
    final instance = _Instance();
    instance.api.on('PATCH /v1/household', (_) => {'name': 'Famille Martin'});
    instance.api.on('POST /v1/users', (_) => {
      'user': {'id': 3, 'username': 'carla', 'displayName': 'Carla', 'role': 'member'},
    });
    await instance.show(tester, adminJson);
    expect(find.text('Alice (vous)'), findsOneWidget);
    expect(find.text('@bob · Membre'), findsOneWidget);

    await tester.tap(find.text('Foyer test'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Famille Martin');
    await tester.tap(find.text('Enregistrer'));
    await tester.pumpAndSettle();
    expect(instance.api.body('PATCH /v1/household'), {'name': 'Famille Martin'});
    expect(instance.renamed?.name, 'Famille Martin');
    expect(find.text('Famille Martin'), findsOneWidget);

    await tester.tap(find.text('Ajouter un membre'));
    await tester.pumpAndSettle();
    await tester.enterText(_field('Nom affiché'), 'Carla');
    await tester.enterText(_field('Identifiant'), ' Carla ');
    await tester.enterText(_field('Mot de passe'), 'une phrase assez longue');
    await tester.tap(find.text('Créer le compte'));
    await tester.pumpAndSettle();
    expect(instance.api.body('POST /v1/users'), {
      'username': 'carla',
      'displayName': 'Carla',
      'password': 'une phrase assez longue',
      'role': 'member',
    });
    expect(find.text('@carla · Membre'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Supprimer un membre demande une confirmation et retire ses jetons de la liste', (tester) async {
    final instance = _Instance();
    instance.api.on('DELETE /v1/users/2', (_) => null);
    await instance.show(tester, adminJson);

    await tester.tap(find.byTooltip('Supprimer ce compte'));
    await tester.pumpAndSettle();
    expect(find.text('Supprimer Bob ?'), findsOneWidget);
    await tester.tap(find.text('Annuler'));
    await tester.pumpAndSettle();
    expect(instance.api.count('DELETE /v1/users/2'), 0);

    await tester.tap(find.byTooltip('Supprimer ce compte'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Supprimer le compte'));
    await tester.pumpAndSettle();
    expect(instance.api.count('DELETE /v1/users/2'), 1);
    expect(find.text('@bob · Membre'), findsNothing);
    expect(find.text('Agent de Bob'), findsNothing);
    expect(find.text('Extension du bureau'), findsOneWidget);
  });

  testWidgets('Un jeton créé est montré une seule fois, puis la liste est relue', (tester) async {
    String? copied;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map<Object?, Object?>)['text'] as String?;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final instance = _Instance();
    instance.api.on('POST /v1/tokens', (_) {
      instance.tokens.add(_token(9, 'Agent du portable', 'read', 'alice'));
      return {
        'token': {'id': 9, 'name': 'Agent du portable', 'scope': 'read', 'prefix': 'vnt_00000009', 'token': _newToken},
      };
    });
    await instance.show(tester, adminJson);

    await tester.tap(find.text('Créer un jeton d’accès'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Créer le jeton'));
    await tester.pump();
    expect(find.text('Donnez un nom à ce jeton pour le reconnaître plus tard.'), findsOneWidget);
    expect(instance.api.count('POST /v1/tokens'), 0);

    await tester.enterText(_field('Nom du jeton'), 'Agent du portable');
    await tester.tap(find.text('Agent IA : lecture seule'));
    await tester.pump();
    await tester.tap(find.text('Créer le jeton'));
    await tester.pumpAndSettle();
    expect(instance.api.body('POST /v1/tokens'), {'name': 'Agent du portable', 'scope': 'read'});
    expect(find.text(_newToken), findsOneWidget);
    expect(find.textContaining('${FakeApi.origin}/mcp'), findsOneWidget);

    await tester.tap(find.text('Copier le jeton'));
    await tester.pump();
    expect(copied, _newToken);
    expect(find.text('Jeton copié'), findsOneWidget);

    await tester.tap(find.text('Fermer'));
    await tester.pumpAndSettle();
    expect(find.text(_newToken), findsNothing, reason: 'le jeton ne reste nulle part à l’écran');
    expect(instance.api.count('GET /v1/tokens'), 2);
    expect(find.text('Agent du portable'), findsOneWidget);
  });

  testWidgets('Le serveur propose son extension : téléchargement, étapes et adresse à copier', (tester) async {
    String? copied;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map<Object?, Object?>)['text'] as String?;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final ticket = '/v1/downloads/${'c' * 64}';
    final instance = _Instance();
    instance.api.on('GET /v1/extension', (_) => {'version': '2.1.0'});
    instance.api.on('POST /v1/extension/download', (_) => {'path': ticket, 'expiresInSeconds': 120});
    await instance.show(tester, memberJson);

    expect(find.text('Version 2.1.0, pour Chrome ou Edge sur ordinateur'), findsOneWidget);
    await tester.tap(find.text('Installer l’extension du navigateur'));
    await tester.pumpAndSettle();
    expect(find.text('Installer l’extension'), findsOneWidget);
    expect(find.textContaining('chrome://extensions'), findsOneWidget);
    expect(find.textContaining('Charger l’extension non empaquetée'), findsOneWidget);
    expect(find.textContaining('portée « Extension du navigateur »'), findsOneWidget);
    expect(instance.downloads, isEmpty, reason: 'rien ne se télécharge avant le clic');

    await tester.tap(find.text('Télécharger l’extension 2.1.0'));
    await tester.pumpAndSettle();
    expect(instance.downloads, ['vinenote-extension-2.1.0.zip <- ${FakeApi.origin}$ticket']);
    expect(find.text('Téléchargement lancé'), findsOneWidget);

    await tester.tap(find.text('Copier l’adresse du serveur'));
    await tester.pump();
    expect(copied, FakeApi.origin);
    expect(find.text('Adresse copiée'), findsOneWidget);

    await tester.tap(find.text('Fermer'));
    await tester.pumpAndSettle();
    expect(find.text('Installer l’extension'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Un serveur qui ne fournit pas l’extension ne la propose pas, sans rien casser', (tester) async {
    final instance = _Instance();
    instance.api.fail('GET /v1/extension', 404, 'Cette instance ne fournit pas l’extension.');
    await instance.show(tester, adminJson);

    expect(instance.api.count('GET /v1/extension'), 1);
    expect(find.text('Installer l’extension du navigateur'), findsNothing);
    expect(find.text('Réessayer'), findsNothing, reason: 'ce n’est pas une panne');
    expect(find.text('Créer un jeton d’accès'), findsOneWidget);
    expect(find.text('Extension du bureau'), findsOneWidget);
    expect(find.text('Ajouter un membre'), findsOneWidget, reason: 'les membres sont lus quand même');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Un téléchargement d’extension refusé est dit sur place, et la boîte tient sur un petit téléphone', (tester) async {
    final instance = _Instance();
    instance.api.on('GET /v1/extension', (_) => {'version': '2.1.0'});
    instance.api.fail('POST /v1/extension/download', 429, 'Trop de téléchargements demandés. Réessayez dans deux minutes.');
    await instance.show(tester, memberJson, size: const Size(360, 640));

    final tile = find.text('Installer l’extension du navigateur');
    await tester.scrollUntilVisible(tile, 200, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    await tester.tap(tile);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Télécharger l’extension 2.1.0'));
    await tester.pumpAndSettle();

    expect(find.text('Trop de téléchargements demandés. Réessayez dans deux minutes.'), findsOneWidget);
    expect(find.text('Téléchargement lancé'), findsNothing);
    expect(instance.downloads, isEmpty);
    expect(find.text('Installer l’extension'), findsOneWidget, reason: 'la boîte reste ouverte');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Une panne en lisant l’extension proposée se dit comme les autres', (tester) async {
    final instance = _Instance();
    instance.api.fail('GET /v1/extension', 500, 'Erreur du serveur.');
    await instance.show(tester, memberJson);

    expect(find.text('Erreur du serveur.'), findsOneWidget);
    expect(find.text('Réessayer'), findsOneWidget);
    expect(find.text('Installer l’extension du navigateur'), findsNothing);
  });

  testWidgets('Révoquer un jeton demande une confirmation', (tester) async {
    final instance = _Instance();
    instance.api.on('DELETE /v1/tokens/5', (_) => null);
    await instance.show(tester, adminJson);

    await tester.tap(find.byTooltip('Révoquer ce jeton').first);
    await tester.pumpAndSettle();
    expect(find.text('Révoquer « Extension du bureau » ?'), findsOneWidget);
    await tester.tap(find.text('Annuler'));
    await tester.pumpAndSettle();
    expect(instance.api.count('DELETE /v1/tokens/5'), 0);

    await tester.tap(find.byTooltip('Révoquer ce jeton').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Révoquer'));
    await tester.pumpAndSettle();
    expect(instance.api.count('DELETE /v1/tokens/5'), 1);
    expect(find.text('Extension du bureau'), findsNothing);
    expect(find.text('Agent de Bob'), findsOneWidget);
  });

  testWidgets('Le nettoyage des photos montre ce qu’il supprimerait avant de le proposer', (tester) async {
    final instance = _Instance();
    instance.api.on('GET /v1/photos/cleanup', (request) => {
      'days': int.parse(request.url.queryParameters['days']!),
      'photos': 3,
      'bytes': 3 * 1024 * 1024,
      'items': 2,
    });
    instance.api.on('POST /v1/photos/cleanup', (_) => {'days': 90, 'photos': 3, 'bytes': 3 * 1024 * 1024, 'items': 2});
    await instance.show(tester, adminJson);

    await tester.tap(find.text('Nettoyer les anciennes photos'));
    await tester.pumpAndSettle();
    expect(find.text('Voir ce qui serait supprimé'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '10');
    await tester.tap(find.text('Voir ce qui serait supprimé'));
    await tester.pump();
    expect(find.text('Indiquez une durée de 30 à 3650 jours.'), findsOneWidget);
    expect(instance.api.count('GET /v1/photos/cleanup'), 0);

    await tester.enterText(find.byType(TextField), '180');
    await tester.tap(find.text('Voir ce qui serait supprimé'));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('3 photos de 2 articles (3,0 Mo) seront supprimées définitivement'), findsOneWidget);
    expect(find.text('Supprimer 3 photos'), findsOneWidget);

    // Durée modifiée après l'aperçu : il ne vaut plus, la suppression n'est plus proposée.
    await tester.enterText(find.byType(TextField), '90');
    await tester.pump();
    expect(find.text('Supprimer 3 photos'), findsNothing);
    expect(instance.api.count('POST /v1/photos/cleanup'), 0);

    await tester.tap(find.text('Voir ce qui serait supprimé'));
    await tester.pump();
    await tester.pump();
    expect(instance.api.requests.last.url.queryParameters, {'days': '90'});
    await tester.tap(find.text('Supprimer 3 photos'));
    await tester.pumpAndSettle();
    expect(instance.api.body('POST /v1/photos/cleanup'), {'days': 90});
    expect(find.text('3 photos supprimées : 3,0 Mo libérés.'), findsOneWidget);
    expect(instance.api.count('GET /v1/photos/usage'), 2);
  });

  testWidgets('Une panne au chargement est dite, et « Réessayer » relit', (tester) async {
    final instance = _Instance();
    instance.api.fail('GET /v1/tokens', 500, 'Base de données indisponible.');
    await instance.show(tester, adminJson);
    expect(find.text('Base de données indisponible.'), findsOneWidget);
    expect(find.text('Indisponible'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    instance.api.on('GET /v1/tokens', (_) => {'tokens': instance.tokens});
    await tester.tap(find.text('Réessayer'));
    await tester.pump();
    await tester.pump();
    expect(find.text('Base de données indisponible.'), findsNothing);
    expect(find.text('3 photos · 3,0 Mo'), findsOneWidget);
  });

  testWidgets('Changer son nom met à jour la session', (tester) async {
    final instance = _Instance();
    instance.api.on('PATCH /v1/me', (_) => {
      'user': {...adminJson, 'displayName': 'Alice M.'},
    });
    await instance.show(tester, adminJson);

    await tester.tap(find.text('Mon nom'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '  ');
    await tester.tap(find.text('Enregistrer'));
    await tester.pump();
    expect(find.text('Ce champ ne peut pas rester vide.'), findsOneWidget);
    expect(instance.api.count('PATCH /v1/me'), 0);

    await tester.enterText(find.byType(TextField), 'Alice M.');
    await tester.tap(find.text('Enregistrer'));
    await tester.pumpAndSettle();
    expect(instance.api.body('PATCH /v1/me'), {'displayName': 'Alice M.'});
    expect(instance.auth.user!.displayName, 'Alice M.');
    expect(find.text('Alice M. (vous)'), findsOneWidget);
  });

  testWidgets('Le mot de passe se change avec l’actuel ; un refus laisse la saisie en place', (tester) async {
    final instance = _Instance();
    instance.api.fail('POST /v1/me/password', 403, 'Mot de passe actuel incorrect.');
    await instance.show(tester, memberJson);

    await tester.tap(find.text('Changer mon mot de passe'));
    await tester.pumpAndSettle();
    await tester.enterText(_field('Mot de passe actuel'), 'ancien mot de passe');
    await tester.enterText(_field('Nouveau mot de passe'), 'nouvelle phrase longue');
    await tester.enterText(_field('Confirmer le nouveau mot de passe'), 'autre chose');
    await tester.tap(find.text('Changer'));
    await tester.pump();
    expect(find.text('Les deux mots de passe ne sont pas identiques.'), findsOneWidget);
    expect(instance.api.count('POST /v1/me/password'), 0);

    await tester.enterText(_field('Confirmer le nouveau mot de passe'), 'nouvelle phrase longue');
    await tester.tap(find.text('Changer'));
    await tester.pumpAndSettle();
    expect(find.text('Mot de passe actuel incorrect.'), findsOneWidget);
    expect(find.text('ancien mot de passe'), findsOneWidget, reason: 'la saisie reste pour corriger');

    instance.api.on('POST /v1/me/password', (_) => null);
    await tester.tap(find.text('Changer'));
    await tester.pumpAndSettle();
    expect(instance.api.body('POST /v1/me/password'), {
      'currentPassword': 'ancien mot de passe',
      'newPassword': 'nouvelle phrase longue',
    });
    expect(find.text('Mot de passe modifié. Vos autres appareils sont déconnectés.'), findsOneWidget);
  });

  testWidgets('Se déconnecter ferme la session', (tester) async {
    final instance = _Instance();
    instance.api.on('POST /v1/auth/logout', (_) => null);
    await instance.show(tester, memberJson);

    await tester.tap(find.text('Se déconnecter'));
    await tester.pump();
    await tester.pump();
    expect(instance.api.count('POST /v1/auth/logout'), 1);
    expect(instance.auth.stage, AuthStage.signedOut);
    expect(instance.auth.user, isNull);
  });

  testWidgets('Réglages et formulaires tiennent sur un petit téléphone', (tester) async {
    final instance = _Instance();
    await instance.show(tester, adminJson, size: const Size(320, 640));
    expect(find.text('Paramètres'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Construit la ligne si elle est encore hors de la liste, puis l'amène dans l'écran.
    final list = find.byType(Scrollable).first;
    Future<void> reveal(Finder finder) async {
      await tester.scrollUntilVisible(finder, 200, scrollable: list);
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
    }

    await reveal(find.text('Ajouter un membre'));
    await tester.tap(find.text('Ajouter un membre'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Annuler'));
    await tester.pumpAndSettle();

    await reveal(find.text('Créer un jeton d’accès'));
    await tester.tap(find.text('Créer un jeton d’accès'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Annuler'));
    await tester.pumpAndSettle();

    await reveal(find.text('Se déconnecter'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('L’administrateur configure, teste et supprime la clé API Gemini', (tester) async {
    final instance = _Instance();
    instance.api.on('POST /v1/ai-config/models', (_) => {
      'models': [
        {'id': 'gemini-3.5-flash', 'displayName': 'Gemini 3.5 Flash', 'description': ''},
        {'id': 'gemini-2.5-pro', 'displayName': 'Gemini 2.5 Pro', 'description': ''},
      ],
    });
    instance.api.on('POST /v1/ai-config/test', (_) => {'ok': true, 'model': 'gemini-3.5-flash'});
    instance.api.on('PATCH /v1/ai-config', (_) {
      final body = instance.api.body('PATCH /v1/ai-config');
      final apiKey = body['apiKey'] as String?;
      final configured = apiKey == null || apiKey.isNotEmpty;
      return {
        'name': 'Foyer test',
        'aiReviewPrompt': '',
        'geminiConfigured': configured,
        'geminiModel': body['model'] ?? 'gemini-3.5-flash',
        'geminiKeyHint': configured ? '…9876' : '',
        'accountStats': null,
      };
    });
    await instance.show(tester, adminJson);

    expect(find.text('API Gemini (génération directe)'), findsOneWidget);
    expect(find.text('Désactivée (mode file d’attente MCP)'), findsOneWidget);

    await tester.tap(find.text('API Gemini (génération directe)'));
    await tester.pumpAndSettle();
    await tester.enterText(_field('Clé API Gemini'), 'test-gemini-secret-key-9876');
    await tester.tap(find.text('Lister les modèles'));
    await tester.pumpAndSettle();
    expect(instance.api.body('POST /v1/ai-config/models'), {'apiKey': 'test-gemini-secret-key-9876'});
    expect(find.text('Modèles disponibles (2)'), findsOneWidget);
    await tester.tap(find.text('gemini-3.5-flash'));
    await tester.pump();

    await tester.tap(find.text('Tester la connexion'));
    await tester.pumpAndSettle();
    expect(instance.api.body('POST /v1/ai-config/test'), {
      'apiKey': 'test-gemini-secret-key-9876',
      'model': 'gemini-3.5-flash',
    });
    expect(find.text('Connexion réussie (gemini-3.5-flash).'), findsOneWidget);

    await tester.tap(find.text('Enregistrer'));
    await tester.pumpAndSettle();
    expect(instance.api.body('PATCH /v1/ai-config'), {
      'apiKey': 'test-gemini-secret-key-9876',
      'model': 'gemini-3.5-flash',
    });
    expect(instance.renamed?.geminiConfigured, isTrue);
    expect(find.text('Activée · gemini-3.5-flash (clé …9876)'), findsOneWidget);

    // Réouverture : les modèles se chargent automatiquement avec la clé enregistrée, puis suppression.
    await tester.tap(find.text('API Gemini (génération directe)'));
    await tester.pumpAndSettle();
    expect(instance.api.count('POST /v1/ai-config/models'), 2);
    expect(find.text('Modèles disponibles (2)'), findsOneWidget);
    await tester.tap(find.text('Supprimer la clé enregistrée'));
    await tester.pumpAndSettle();
    expect(instance.api.body('PATCH /v1/ai-config'), {'apiKey': ''});
    expect(instance.renamed?.geminiConfigured, isFalse);
    expect(find.text('Désactivée (mode file d’attente MCP)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
