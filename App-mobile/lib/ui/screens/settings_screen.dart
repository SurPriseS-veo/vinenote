import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../core/services/account_service.dart';
import '../../core/services/auth_service.dart';
import '../../core/services/items_service.dart';
import '../../core/utils/web_downloader.dart';
import '../../models/app_user.dart';
import '../../models/household.dart';
import '../widgets/app_forms.dart';
import '../widgets/settings_dialogs.dart';

/// Réglages de l'instance : son compte, le foyer et ses membres, les jetons
/// d'accès de l'extension et des agents IA, les photos et l'export.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.user,
    required this.household,
    required this.onHouseholdUpdated,
    this.auth,
    this.download = PlatformDownloader.triggerDownload,
  });
  final AppUser user;
  final Household? household;
  final ValueChanged<Household> onHouseholdUpdated;

  /// Session à tenir à jour et à fermer ; celle de l'application par défaut.
  final AuthService? auth;

  /// Confie un téléchargement (adresse, nom du fichier) au navigateur ou au système.
  final Future<void> Function(String url, String filename) download;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  static const _emerald = Color(0xFF10B981);
  static final _day = DateFormat('dd/MM/yyyy');

  late AppUser _user = widget.user;
  late Household? _household = widget.household;
  List<AppUser>? _members;
  List<AccessToken>? _tokens;
  PhotoUsage? _usage;

  /// Version de l'extension que le serveur propose ; `null` s'il n'en fournit pas.
  String? _extensionVersion;
  String? _loadError;
  bool _busy = false;

  AuthService get _auth => widget.auth ?? AuthService.instance;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// Jetons, photos et membres : ce que seul le serveur connaît.
  Future<void> _load() async {
    setState(() => _loadError = null);
    try {
      final loaded = await Future.wait<Object?>([
        AccountService.tokens(),
        AccountService.photoUsage(),
        AccountService.extensionVersion(),
        if (_user.isAdmin) AccountService.users(),
      ]);
      if (!mounted) return;
      setState(() {
        _tokens = loaded[0] as List<AccessToken>;
        _usage = loaded[1] as PhotoUsage;
        _extensionVersion = loaded[2] as String?;
        if (loaded.length > 3) _members = loaded[3] as List<AppUser>;
      });
    } catch (error) {
      if (mounted) setState(() => _loadError = describeError(error));
    }
  }

  void _message(String value) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(value), behavior: SnackBarBehavior.floating),
    );
  }

  /// Action directe des réglages (sans formulaire) : une à la fois, échec affiché.
  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      _message(describeError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // --- Mon compte ---

  Future<void> _renameSelf() async {
    final updated = await showDialog<AppUser>(
      context: context,
      builder: (_) => TextPromptDialog<AppUser>(
        title: 'Mon nom',
        label: 'Nom affiché',
        initial: _user.displayName,
        maxLength: 80,
        onSubmit: AccountService.renameSelf,
      ),
    );
    if (updated != null) _applyMember(updated);
  }

  Future<void> _changePassword() async {
    final changed = await showDialog<bool>(context: context, builder: (_) => const PasswordDialog());
    if (changed == true) _message('Mot de passe modifié. Vos autres appareils sont déconnectés.');
  }

  // --- Foyer et membres ---

  Future<void> _renameHousehold() async {
    final updated = await showDialog<Household>(
      context: context,
      builder: (_) => TextPromptDialog<Household>(
        title: 'Nom du foyer',
        label: 'Nom du foyer',
        initial: _household?.name ?? '',
        maxLength: 120,
        onSubmit: AccountService.renameHousehold,
      ),
    );
    if (updated == null || !mounted) return;
    setState(() => _household = updated);
    widget.onHouseholdUpdated(updated);
  }

  Future<void> _editMember([AppUser? member]) async {
    final saved = await showDialog<AppUser>(
      context: context,
      builder: (_) => MemberDialog(member: member, isSelf: member?.id == _user.id),
    );
    if (saved == null) return;
    _applyMember(saved);
    if (member == null) _message('Compte de ${saved.displayName} créé.');
  }

  /// Membre créé ou modifié : la liste le reflète, et la session aussi si c'est la personne connectée.
  void _applyMember(AppUser member) {
    if (!mounted) return;
    setState(() {
      final members = _members;
      if (members != null) {
        final index = members.indexWhere((other) => other.id == member.id);
        _members = index < 0 ? [...members, member] : ([...members]..[index] = member);
      }
      if (member.id == _user.id) _user = member;
    });
    if (member.id == _user.id) _auth.updateUser(member);
  }

  Future<void> _deleteMember(AppUser member) async {
    final confirmed = await confirmDialog(
      context,
      title: 'Supprimer ${member.displayName} ?',
      message:
          'Son compte, ses sessions et ses jetons d’accès seront supprimés. '
          'Les articles, les avis et les photos du foyer sont conservés.',
      confirmLabel: 'Supprimer le compte',
      destructive: true,
    );
    if (!confirmed) return;
    await _run(() async {
      await AccountService.deleteUser(member.id);
      if (!mounted) return;
      setState(() {
        _members = [...?_members]..removeWhere((other) => other.id == member.id);
        // Ses jetons sont partis avec lui.
        _tokens = [...?_tokens]..removeWhere((token) => token.owner == member.username);
      });
      _message('Compte de ${member.displayName} supprimé.');
    });
  }

  // --- Jetons d'accès ---

  Future<void> _createToken() async {
    final created = await showDialog<CreatedToken>(context: context, builder: (_) => const TokenDialog());
    if (created == null || !mounted) return;
    // La liste se relit pendant que le jeton est affiché : il ne faut surtout pas le perdre.
    unawaited(_load());
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => TokenRevealDialog(created: created, server: _auth.server),
    );
  }

  Future<void> _revokeToken(AccessToken token) async {
    final confirmed = await confirmDialog(
      context,
      title: 'Révoquer « ${token.name} » ?',
      message: 'L’extension ou l’agent qui utilise ce jeton perdra aussitôt l’accès à ce serveur.',
      confirmLabel: 'Révoquer',
      destructive: true,
    );
    if (!confirmed) return;
    await _run(() async {
      await AccountService.revokeToken(token.id);
      if (!mounted) return;
      setState(() => _tokens = [...?_tokens]..removeWhere((other) => other.id == token.id));
      _message('Jeton révoqué.');
    });
  }

  Future<void> _installExtension(String version) => showDialog<void>(
    context: context,
    builder: (_) => ExtensionInstallDialog(
      version: version,
      server: _auth.server,
      onDownload: () async {
        final uri = await AccountService.extensionUrl();
        await widget.download(uri.toString(), 'vinenote-extension-$version.zip');
      },
    ),
  );

  Future<void> _copyServer() async {
    await Clipboard.setData(ClipboardData(text: _auth.server));
    _message('Adresse du serveur copiée.');
  }

  Future<void> _editAiReviewPrompt() async {
    final controller = TextEditingController(text: _household?.aiReviewPrompt ?? '');
    String? error;
    bool saving = false;
    final updated = await showDialog<Household>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Consignes de rédaction IA'),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Style et règles transmis à l’agent IA pour tous les avis du foyer (ton, structure, longueur, éléments à éviter).',
                  style: TextStyle(fontSize: 12, color: Colors.white70),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  readOnly: !_user.isAdmin,
                  maxLines: 6,
                  maxLength: 4000,
                  decoration: vineInputDecoration(
                    'Consignes globales',
                    hint: 'Ex : Ton naturel à la première personne, 2 à 3 paragraphes courts, sans prix ni mention de livraison.',
                  ),
                ),
                if (error != null) ...[
                  const SizedBox(height: 8),
                  ErrorBanner(error!),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.of(dialogContext).pop(),
              child: Text(_user.isAdmin ? 'Annuler' : 'Fermer'),
            ),
            if (_user.isAdmin)
              FilledButton(
                onPressed: saving
                    ? null
                    : () async {
                        setDialogState(() {
                          saving = true;
                          error = null;
                        });
                        try {
                          final result = await AccountService.updateAiReviewPrompt(controller.text);
                          if (dialogContext.mounted) Navigator.of(dialogContext).pop(result);
                        } catch (e) {
                          setDialogState(() {
                            saving = false;
                            error = describeError(e);
                          });
                        }
                      },
                child: const Text('Enregistrer'),
              ),
          ],
        ),
      ),
    );
    controller.dispose();
    if (updated == null || !mounted) return;
    setState(() => _household = updated);
    widget.onHouseholdUpdated(updated);
    _message('Consignes de rédaction IA enregistrées.');
  }

  Future<void> _editGeminiConfig() async {
    final updated = await showDialog<Household>(
      context: context,
      builder: (_) => GeminiConfigDialog(household: _household ?? const Household(name: 'Mon foyer')),
    );
    if (updated == null || !mounted) return;
    setState(() => _household = updated);
    widget.onHouseholdUpdated(updated);
    _message(
      updated.geminiConfigured
          ? 'API Gemini activée (${updated.geminiModel}).'
          : 'Clé API Gemini supprimée (mode file d’attente MCP).',
    );
  }

  // --- Photos et données ---

  Future<void> _cleanPhotos() async {
    final removed = await showDialog<PhotoUsage>(context: context, builder: (_) => const PhotoCleanupDialog());
    if (removed == null || !mounted) return;
    _message('${_count(removed.photos, 'photo supprimée', 'photos supprimées')} : ${removed.size} libérés.');
    // Les listes ouvertes retirent ces photos sans attendre le prochain battement.
    unawaited(ServerPulse.instance.check());
    await _load();
  }

  Future<void> _export() => _run(() async {
    final uri = await AccountService.exportUrl();
    await widget.download(uri.toString(), 'vinenote-export.zip');
    _message('Téléchargement de l’archive lancé.');
  });

  static String _count(int count, String singular, String plural) => '$count ${count > 1 ? plural : singular}';

  String _tokenDetails(AccessToken token) {
    final owner = token.owner == null
        ? ' · créé en ligne de commande'
        : token.owner == _user.username
        ? ''
        : ' · de @${token.owner}';
    final used = token.lastUsedAt;
    return '${token.scopeLabel}$owner\n'
        '${token.prefix}… · ${used == null ? 'jamais utilisé' : 'utilisé le ${_day.format(used.toLocal())}'}';
  }

  @override
  Widget build(BuildContext context) {
    final user = _user;
    final tokens = _tokens;
    final members = _members;
    final usage = _usage;
    return Scaffold(
      appBar: AppBar(title: const Text('Paramètres'), backgroundColor: const Color(0xFF0F172A)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      children: [
                        CircleAvatar(radius: 26, child: Text(user.initial)),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(user.displayName, style: Theme.of(context).textTheme.titleMedium),
                              Text(
                                '@${user.username} · ${user.roleLabel}',
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (_loadError case final message?) ...[
                  const SizedBox(height: 16),
                  ErrorBanner(message),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: _load,
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('Réessayer'),
                    ),
                  ),
                ],

                _title('Mon compte'),
                _group([
                  ListTile(
                    leading: const Icon(Icons.badge_outlined, color: _emerald),
                    title: const Text('Mon nom'),
                    subtitle: Text(user.displayName),
                    trailing: const Icon(Icons.edit_outlined, size: 20),
                    onTap: _renameSelf,
                  ),
                  ListTile(
                    leading: const Icon(Icons.lock_outline_rounded),
                    title: const Text('Changer mon mot de passe'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: _changePassword,
                  ),
                ]),

                _title('Foyer'),
                _group([
                  ListTile(
                    leading: const Icon(Icons.home_outlined, color: _emerald),
                    title: Text(_household?.name ?? 'Mon foyer'),
                    subtitle: const Text('Nom du foyer'),
                    trailing: user.isAdmin ? const Icon(Icons.edit_outlined, size: 20) : null,
                    onTap: user.isAdmin ? _renameHousehold : null,
                  ),
                  if (user.isAdmin) ...[
                    for (final member in members ?? const <AppUser>[])
                      ListTile(
                        leading: CircleAvatar(radius: 16, child: Text(member.initial, style: const TextStyle(fontSize: 13))),
                        title: Text(member.id == user.id ? '${member.displayName} (vous)' : member.displayName),
                        subtitle: Text('@${member.username} · ${member.roleLabel}'),
                        trailing: member.id == user.id
                            ? null
                            : IconButton(
                                tooltip: 'Supprimer ce compte',
                                icon: const Icon(Icons.delete_outline_rounded, size: 20),
                                onPressed: _busy ? null : () => _deleteMember(member),
                              ),
                        onTap: () => _editMember(member),
                      ),
                    if (members == null && _loadError == null) const _LoadingTile('Lecture des membres…'),
                    ListTile(
                      leading: const Icon(Icons.person_add_alt_1_outlined),
                      title: const Text('Ajouter un membre'),
                      subtitle: const Text('Chaque membre a son identifiant et son mot de passe'),
                      onTap: _editMember,
                    ),
                  ],
                ]),

                _title('Extension et agents IA'),
                _group([
                  ListTile(
                    leading: const Icon(Icons.dns_outlined, color: _emerald),
                    title: const Text('Adresse de ce serveur'),
                    subtitle: Text(_auth.server),
                    trailing: IconButton(
                      tooltip: 'Copier l’adresse',
                      icon: const Icon(Icons.copy_rounded, size: 20),
                      onPressed: _copyServer,
                    ),
                  ),
                  if (_extensionVersion case final version?)
                    ListTile(
                      leading: const Icon(Icons.extension_outlined, color: _emerald),
                      title: const Text('Installer l’extension du navigateur'),
                      subtitle: Text('Version $version, pour Chrome ou Edge sur ordinateur'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => _installExtension(version),
                    ),
                  for (final token in tokens ?? const <AccessToken>[])
                    ListTile(
                      isThreeLine: true,
                      leading: Icon(token.scope == 'import' ? Icons.extension_outlined : Icons.smart_toy_outlined),
                      title: Text(token.name),
                      subtitle: Text(_tokenDetails(token)),
                      trailing: IconButton(
                        tooltip: 'Révoquer ce jeton',
                        icon: const Icon(Icons.delete_outline_rounded, size: 20),
                        onPressed: _busy ? null : () => _revokeToken(token),
                      ),
                    ),
                  if (tokens == null && _loadError == null) const _LoadingTile('Lecture des jetons…'),
                  ListTile(
                    leading: const Icon(Icons.key_outlined),
                    title: const Text('Créer un jeton d’accès'),
                    subtitle: const Text('Pour l’extension du navigateur ou un agent IA'),
                    onTap: _createToken,
                  ),
                  ListTile(
                    leading: const Icon(Icons.auto_awesome_outlined, color: _emerald),
                    title: const Text('Consignes de rédaction IA'),
                    subtitle: Text(
                      (_household?.aiReviewPrompt.trim().isNotEmpty ?? false)
                          ? _household!.aiReviewPrompt.trim()
                          : 'Aucune consigne définie (style par défaut de l’agent)',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: Icon(user.isAdmin ? Icons.edit_outlined : Icons.visibility_outlined, size: 20),
                    onTap: _editAiReviewPrompt,
                  ),
                  if (user.isAdmin)
                    ListTile(
                      leading: Icon(
                        Icons.bolt_rounded,
                        color: (_household?.geminiConfigured ?? false) ? _emerald : null,
                      ),
                      title: const Text('API Gemini (génération directe)'),
                      subtitle: Text(
                        (_household?.geminiConfigured ?? false)
                            ? 'Activée · ${_household!.geminiModel}'
                                  '${_household!.geminiKeyHint.isNotEmpty ? ' (clé ${_household!.geminiKeyHint})' : ''}'
                            : 'Désactivée (mode file d’attente MCP)',
                      ),
                      trailing: const Icon(Icons.edit_outlined, size: 20),
                      onTap: _editGeminiConfig,
                    ),
                ]),

                _title('Photos'),
                _group([
                  ListTile(
                    leading: const Icon(Icons.photo_library_outlined, color: _emerald),
                    title: const Text('Photos enregistrées'),
                    subtitle: Text(
                      usage == null
                          ? (_loadError == null ? 'Lecture…' : 'Indisponible')
                          : '${_count(usage.photos, 'photo', 'photos')} · ${usage.size}',
                    ),
                  ),
                  if (user.isAdmin)
                    ListTile(
                      leading: const Icon(Icons.cleaning_services_outlined),
                      title: const Text('Nettoyer les anciennes photos'),
                      subtitle: const Text('Photos des articles validés depuis longtemps'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: _cleanPhotos,
                    ),
                ]),

                _title('Mes données'),
                _group([
                  ListTile(
                    leading: const Icon(Icons.archive_outlined, color: _emerald),
                    title: const Text('Télécharger les données du foyer'),
                    subtitle: const Text('Archive ZIP avec les articles, les avis et les photos'),
                    trailing: const Icon(Icons.download_rounded),
                    onTap: _busy ? null : _export,
                  ),
                  ListTile(
                    leading: const Icon(Icons.logout_rounded),
                    title: const Text('Se déconnecter'),
                    onTap: _busy ? null : () => _run(_auth.logout),
                  ),
                ]),
                if (_busy)
                  const Padding(
                    padding: EdgeInsets.all(20),
                    child: Center(child: CircularProgressIndicator()),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _title(String text) => Padding(
    padding: const EdgeInsets.only(top: 20, bottom: 8),
    child: Text(text, style: Theme.of(context).textTheme.titleMedium),
  );

  Widget _group(List<Widget> tiles) => Card(
    clipBehavior: Clip.antiAlias,
    child: Column(
      children: [
        for (final (index, tile) in tiles.indexed) ...[
          if (index > 0) const Divider(height: 1, color: Color(0xFF334155)),
          tile,
        ],
      ],
    ),
  );
}

class _LoadingTile extends StatelessWidget {
  final String label;
  const _LoadingTile(this.label);

  @override
  Widget build(BuildContext context) => ListTile(
    leading: const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
    title: Text(label, style: Theme.of(context).textTheme.bodySmall),
  );
}
