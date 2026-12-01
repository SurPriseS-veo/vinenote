/// Membre du foyer, tel que le serveur le décrit.
class AppUser {
  final int id;
  final String username;
  final String displayName;
  final String role;

  const AppUser({
    required this.id,
    required this.username,
    required this.displayName,
    required this.role,
  });

  bool get isAdmin => role == 'admin';
  String get roleLabel => isAdmin ? 'Administrateur' : 'Membre';
  String get initial => displayName.isEmpty ? '?' : displayName[0].toUpperCase();

  factory AppUser.fromJson(Map<String, dynamic> json) => AppUser(
    id: (json['id'] as num).toInt(),
    username: json['username'] as String? ?? '',
    displayName: json['displayName'] as String? ?? '',
    role: json['role'] as String? ?? 'member',
  );
}

/// Jeton d'accès de l'extension ou d'un agent MCP. Le jeton lui-même n'est
/// jamais relu : seul son début ([prefix]) sert à le reconnaître.
class AccessToken {
  final int id;
  final String name;
  final String scope;
  final String prefix;
  final DateTime createdAt;
  final DateTime? lastUsedAt;

  /// Nom d'utilisateur du propriétaire ; nul pour un jeton créé en ligne de commande.
  final String? owner;

  const AccessToken({
    required this.id,
    required this.name,
    required this.scope,
    required this.prefix,
    required this.createdAt,
    this.lastUsedAt,
    this.owner,
  });

  static const scopes = {
    'import': 'Extension du navigateur',
    'read': 'Agent IA : lecture seule',
    'write': 'Agent IA : lecture et rédaction',
  };

  String get scopeLabel => scopes[scope] ?? scope;

  factory AccessToken.fromJson(Map<String, dynamic> json) => AccessToken(
    id: (json['id'] as num).toInt(),
    name: json['name'] as String? ?? '',
    scope: json['scope'] as String? ?? '',
    prefix: json['prefix'] as String? ?? '',
    createdAt: DateTime.tryParse(json['createdAt'] as String? ?? '') ?? DateTime.now(),
    lastUsedAt: DateTime.tryParse(json['lastUsedAt'] as String? ?? ''),
    owner: json['owner'] as String?,
  );
}
