import 'package:flutter/foundation.dart';

import '../../models/app_user.dart';
import '../../models/household.dart';
import '../api/api_client.dart';

/// Place occupée par les photos, ou ce qu'un nettoyage retirerait.
class PhotoUsage {
  final int photos;
  final int bytes;

  /// Nombre d'articles concernés (aperçu et résultat d'un nettoyage seulement).
  final int items;
  const PhotoUsage({required this.photos, required this.bytes, this.items = 0});

  factory PhotoUsage.fromJson(Map<String, dynamic> json) => PhotoUsage(
    photos: (json['photos'] as num?)?.toInt() ?? 0,
    bytes: (json['bytes'] as num?)?.toInt() ?? 0,
    items: (json['items'] as num?)?.toInt() ?? 0,
  );

  /// « 3,4 Mo », « 512 Ko ».
  String get size {
    if (bytes >= 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1).replaceAll('.', ',')} Mo';
    return '${(bytes / 1024).ceil()} Ko';
  }
}

/// Modèle Gemini proposé par l'API Google pour la rédaction d'avis.
class GeminiModelInfo {
  final String id;
  final String displayName;
  final String description;
  const GeminiModelInfo({required this.id, required this.displayName, this.description = ''});

  factory GeminiModelInfo.fromJson(Map<String, dynamic> json) {
    final id = json['id'] as String? ?? '';
    return GeminiModelInfo(
      id: id,
      displayName: (json['displayName'] as String?)?.trim().isNotEmpty == true
          ? (json['displayName'] as String).trim()
          : id,
      description: json['description'] as String? ?? '',
    );
  }
}

/// Réglages de l'instance : membres, jetons d'accès, photos, export.
class AccountService {
  static ApiClient get _api => ApiClient.instance;

  // --- Mon compte ---

  static Future<AppUser> renameSelf(String displayName) async {
    final data = await _api.patch('/v1/me', {'displayName': displayName}) as Map<String, dynamic>;
    return AppUser.fromJson(data['user'] as Map<String, dynamic>);
  }

  /// Les autres appareils du membre sont déconnectés ; celui-ci reste connecté.
  static Future<void> changePassword({required String current, required String next}) =>
      _api.post('/v1/me/password', body: {'currentPassword': current, 'newPassword': next});

  // --- Membres (administrateur) ---

  static Future<List<AppUser>> users() async {
    final data = await _api.get('/v1/users') as Map<String, dynamic>;
    return [for (final user in data['users'] as List<dynamic>) AppUser.fromJson(user as Map<String, dynamic>)];
  }

  static Future<AppUser> createUser({
    required String username,
    required String displayName,
    required String password,
    bool admin = false,
  }) async {
    final data = await _api.post('/v1/users', body: {
      'username': username,
      'displayName': displayName,
      'password': password,
      'role': admin ? 'admin' : 'member',
    }) as Map<String, dynamic>;
    return AppUser.fromJson(data['user'] as Map<String, dynamic>);
  }

  /// Seuls les champs fournis changent. Un nouveau mot de passe déconnecte le membre partout.
  static Future<AppUser> updateUser(int id, {String? displayName, bool? admin, String? password}) async {
    final data = await _api.patch('/v1/users/$id', {
      'displayName': ?displayName,
      if (admin != null) 'role': admin ? 'admin' : 'member',
      'password': ?password,
    }) as Map<String, dynamic>;
    return AppUser.fromJson(data['user'] as Map<String, dynamic>);
  }

  static Future<void> deleteUser(int id) => _api.delete('/v1/users/$id');

  // --- Foyer ---

  static Future<Household> renameHousehold(String name) async =>
      Household.fromJson(await _api.patch('/v1/household', {'name': name}) as Map<String, dynamic>);

  static Future<Household> updateAiReviewPrompt(String prompt) async =>
      Household.fromJson(await _api.patch('/v1/household', {'aiReviewPrompt': prompt}) as Map<String, dynamic>);

  /// Configure la clé API Gemini et le modèle (administrateur).
  /// Passer `apiKey: ''` supprime la clé enregistrée.
  static Future<Household> updateGeminiConfig({String? apiKey, String? model}) async =>
      Household.fromJson(
        await _api.patch('/v1/ai-config', {
          'apiKey': ?apiKey,
          'model': ?model,
        }) as Map<String, dynamic>,
      );

  /// Vérifie la connexion à l'API Gemini (clé saisie ou clé enregistrée côté serveur).
  static Future<String> testGeminiConfig({String? apiKey, String? model}) async {
    final data = await _api.post(
      '/v1/ai-config/test',
      body: {
        'apiKey': ?apiKey,
        'model': ?model,
      },
      timeout: const Duration(seconds: 85),
    ) as Map<String, dynamic>;
    return data['model'] as String? ?? model ?? 'gemini-2.5-flash';
  }

  /// Liste les modèles Gemini disponibles pour la clé saisie ou enregistrée.
  static Future<List<GeminiModelInfo>> listGeminiModels({String? apiKey}) async {
    final data = await _api.post('/v1/ai-config/models', body: {
      'apiKey': ?apiKey,
    }) as Map<String, dynamic>;
    return [
      for (final entry in data['models'] as List<dynamic>? ?? const <dynamic>[])
        GeminiModelInfo.fromJson(entry as Map<String, dynamic>),
    ];
  }

  // --- Jetons d'accès (extension, agents IA) ---

  static Future<List<AccessToken>> tokens() async {
    final data = await _api.get('/v1/tokens') as Map<String, dynamic>;
    return [for (final token in data['tokens'] as List<dynamic>) AccessToken.fromJson(token as Map<String, dynamic>)];
  }

  /// Renvoie le jeton en clair : c'est la seule fois où il est lisible.
  static Future<String> createToken({required String name, required String scope}) async {
    final data = await _api.post('/v1/tokens', body: {'name': name, 'scope': scope}) as Map<String, dynamic>;
    return (data['token'] as Map<String, dynamic>)['token'] as String;
  }

  static Future<void> revokeToken(int id) => _api.delete('/v1/tokens/$id');

  // --- Photos ---

  static Future<PhotoUsage> photoUsage() async =>
      PhotoUsage.fromJson(await _api.get('/v1/photos/usage') as Map<String, dynamic>);

  /// Ce que le nettoyage supprimerait : photos des articles validés depuis plus de [days] jours.
  static Future<PhotoUsage> cleanupPreview(int days) async =>
      PhotoUsage.fromJson(await _api.get('/v1/photos/cleanup', query: {'days': '$days'}) as Map<String, dynamic>);

  static Future<PhotoUsage> cleanup(int days) async =>
      PhotoUsage.fromJson(await _api.post('/v1/photos/cleanup', body: {'days': days}) as Map<String, dynamic>);

  // --- Export ---

  /// Adresse qui télécharge l'archive ZIP du foyer. Application installée : lien
  /// temporaire, car le téléchargement est confié au système.
  static Future<Uri> exportUrl() async {
    if (kIsWeb) return _api.uri('/v1/export');
    return _api.downloadUri(await _api.post('/v1/export/download'));
  }

  // --- Extension du navigateur ---

  /// Version de l'extension que l'instance propose en téléchargement, ou `null`
  /// si elle n'en fournit pas (serveur plus ancien, ou installé sans elle).
  static Future<String?> extensionVersion() async {
    try {
      final data = await _api.get('/v1/extension') as Map<String, dynamic>;
      return data['version'] as String?;
    } on ApiException catch (error) {
      if (error.status == 404) return null;
      rethrow;
    }
  }

  /// Adresse qui télécharge l'archive de l'extension. Application installée :
  /// lien temporaire, comme pour l'export.
  static Future<Uri> extensionUrl() async {
    if (kIsWeb) return _api.uri('/v1/extension/archive');
    return _api.downloadUri(await _api.post('/v1/extension/download'));
  }
}
