import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/services/account_service.dart';
import '../../models/app_user.dart';
import '../../models/household.dart';
import 'app_forms.dart';

const _hintStyle = TextStyle(color: Color(0xFF94A3B8), fontSize: 12, height: 1.4);

/// Formulaire en boîte de dialogue : un envoi à la fois ; le refus du serveur
/// s'affiche sur place, la saisie reste, et la boîte se ferme en rendant le
/// résultat de l'envoi.
mixin FormDialogState<W extends StatefulWidget> on State<W> {
  bool busy = false;
  String? error;

  Future<void> submit(Future<Object> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final result = await action();
      if (mounted) Navigator.of(context).pop(result);
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        busy = false;
        error = describeError(failure);
      });
    }
  }

  Widget formDialog({
    required String title,
    required List<Widget> fields,
    required String submitLabel,
    required VoidCallback? onSubmit,
    bool destructive = false,
  }) => AlertDialog(
    scrollable: true,
    title: Text(title),
    content: SizedBox(
      width: 420,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (error case final message?) ...[ErrorBanner(message), const SizedBox(height: 14)],
          ...fields,
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: busy ? null : () => Navigator.of(context).pop(),
        child: const Text('Annuler'),
      ),
      FilledButton(
        onPressed: busy ? null : onSubmit,
        style: destructive ? FilledButton.styleFrom(backgroundColor: Colors.redAccent) : null,
        child: Text(busy ? 'Un instant…' : submitLabel),
      ),
    ],
  );
}

/// Saisie d'un seul texte : nom affiché, nom du foyer.
class TextPromptDialog<T extends Object> extends StatefulWidget {
  final String title;
  final String label;
  final String initial;
  final int maxLength;
  final Future<T> Function(String value) onSubmit;

  const TextPromptDialog({
    super.key,
    required this.title,
    required this.label,
    required this.initial,
    required this.maxLength,
    required this.onSubmit,
  });

  @override
  State<TextPromptDialog<T>> createState() => _TextPromptDialogState<T>();
}

class _TextPromptDialogState<T extends Object> extends State<TextPromptDialog<T>>
    with FormDialogState<TextPromptDialog<T>> {
  late final _text = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _save() => submit(() {
    final value = _text.text.trim();
    if (value.isEmpty) throw const FormatException('Ce champ ne peut pas rester vide.');
    return widget.onSubmit(value);
  });

  @override
  Widget build(BuildContext context) => formDialog(
    title: widget.title,
    submitLabel: 'Enregistrer',
    onSubmit: _save,
    fields: [
      TextField(
        controller: _text,
        autofocus: true,
        textCapitalization: TextCapitalization.sentences,
        inputFormatters: [LengthLimitingTextInputFormatter(widget.maxLength)],
        onSubmitted: (_) => _save(),
        decoration: vineInputDecoration(widget.label),
      ),
    ],
  );
}

/// Changement de son propre mot de passe, avec l'actuel.
class PasswordDialog extends StatefulWidget {
  const PasswordDialog({super.key});

  @override
  State<PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<PasswordDialog> with FormDialogState<PasswordDialog> {
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _confirmation = TextEditingController();

  @override
  void dispose() {
    for (final controller in [_current, _next, _confirmation]) {
      controller.dispose();
    }
    super.dispose();
  }

  void _save() => submit(() async {
    if (_next.text != _confirmation.text) {
      throw const FormatException('Les deux mots de passe ne sont pas identiques.');
    }
    await AccountService.changePassword(current: _current.text, next: _next.text);
    return true;
  });

  @override
  Widget build(BuildContext context) => formDialog(
    title: 'Changer mon mot de passe',
    submitLabel: 'Changer',
    onSubmit: _save,
    fields: [
      PasswordField(controller: _current, label: 'Mot de passe actuel', textInputAction: TextInputAction.next),
      const SizedBox(height: 12),
      PasswordField(
        controller: _next,
        label: 'Nouveau mot de passe',
        helper: '10 caractères au moins. Une phrase est plus simple à retenir.',
        isNew: true,
        textInputAction: TextInputAction.next,
      ),
      const SizedBox(height: 12),
      PasswordField(
        controller: _confirmation,
        label: 'Confirmer le nouveau mot de passe',
        isNew: true,
        onSubmitted: (_) => _save(),
      ),
      const SizedBox(height: 12),
      const Text('Vos autres appareils seront déconnectés ; celui-ci reste connecté.', style: _hintStyle),
    ],
  );
}

/// Création d'un membre du foyer, ou modification de [member].
class MemberDialog extends StatefulWidget {
  final AppUser? member;

  /// Le membre modifié est la personne connectée : son mot de passe se change
  /// avec l'actuel, depuis « Changer mon mot de passe ».
  final bool isSelf;

  const MemberDialog({super.key, this.member, this.isSelf = false});

  @override
  State<MemberDialog> createState() => _MemberDialogState();
}

class _MemberDialogState extends State<MemberDialog> with FormDialogState<MemberDialog> {
  late final _displayName = TextEditingController(text: widget.member?.displayName ?? '');
  final _username = TextEditingController();
  final _password = TextEditingController();
  late bool _admin = widget.member?.isAdmin ?? false;

  @override
  void dispose() {
    for (final controller in [_displayName, _username, _password]) {
      controller.dispose();
    }
    super.dispose();
  }

  void _save() => submit(() async {
    final member = widget.member;
    final displayName = _displayName.text.trim();
    if (member == null) {
      final username = _username.text.trim().toLowerCase();
      return AccountService.createUser(
        username: username,
        displayName: displayName.isEmpty ? username : displayName,
        password: _password.text,
        admin: _admin,
      );
    }
    if (displayName.isEmpty) throw const FormatException('Le nom ne peut pas rester vide.');
    final newName = displayName == member.displayName ? null : displayName;
    final newRole = _admin == member.isAdmin ? null : _admin;
    final newPassword = _password.text.isEmpty ? null : _password.text;
    if (newName == null && newRole == null && newPassword == null) return member;
    return AccountService.updateUser(member.id, displayName: newName, admin: newRole, password: newPassword);
  });

  @override
  Widget build(BuildContext context) {
    final member = widget.member;
    return formDialog(
      title: member == null ? 'Ajouter un membre' : 'Modifier ${member.displayName}',
      submitLabel: member == null ? 'Créer le compte' : 'Enregistrer',
      onSubmit: _save,
      fields: [
        TextField(
          controller: _displayName,
          textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.next,
          inputFormatters: [LengthLimitingTextInputFormatter(80)],
          decoration: vineInputDecoration('Nom affiché', hint: 'Alice'),
        ),
        const SizedBox(height: 12),
        if (member == null) ...[
          TextField(
            controller: _username,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.next,
            decoration: vineInputDecoration(
              'Identifiant',
              helper: '3 à 32 caractères : lettres, chiffres, point, tiret, tiret bas.',
            ),
          ),
          const SizedBox(height: 12),
          PasswordField(
            controller: _password,
            label: 'Mot de passe',
            helper: '10 caractères au moins. Transmettez-le au membre, qui pourra le changer.',
            isNew: true,
            onSubmitted: (_) => _save(),
          ),
        ] else if (!widget.isSelf)
          PasswordField(
            controller: _password,
            label: 'Nouveau mot de passe',
            helper: 'Laissez vide pour le conserver. Sinon, le membre est déconnecté de tous ses appareils.',
            isNew: true,
            onSubmitted: (_) => _save(),
          ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _admin,
          onChanged: busy ? null : (value) => setState(() => _admin = value),
          title: const Text('Administrateur'),
          subtitle: const Text('Gère les membres, le nom du foyer et le nettoyage des photos.', style: _hintStyle),
        ),
      ],
    );
  }
}

/// Jeton tout juste créé : sa valeur et sa portée.
typedef CreatedToken = ({String token, String scope});

/// Création d'un jeton d'accès pour l'extension ou un agent IA.
class TokenDialog extends StatefulWidget {
  const TokenDialog({super.key});

  @override
  State<TokenDialog> createState() => _TokenDialogState();
}

class _TokenDialogState extends State<TokenDialog> with FormDialogState<TokenDialog> {
  static const _help = {
    'import': 'Importe vos commandes et vos avis depuis Amazon.',
    'read': 'Consulte les articles et les résumés, sans rien modifier.',
    'write': 'Consulte, et enregistre des brouillons d’avis.',
  };

  final _name = TextEditingController();
  String _scope = 'import';

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() => submit(() async {
    final name = _name.text.trim();
    if (name.isEmpty) throw const FormatException('Donnez un nom à ce jeton pour le reconnaître plus tard.');
    final CreatedToken created = (token: await AccountService.createToken(name: name, scope: _scope), scope: _scope);
    return created;
  });

  @override
  Widget build(BuildContext context) => formDialog(
    title: 'Créer un jeton d’accès',
    submitLabel: 'Créer le jeton',
    onSubmit: _save,
    fields: [
      TextField(
        controller: _name,
        autofocus: true,
        textCapitalization: TextCapitalization.sentences,
        inputFormatters: [LengthLimitingTextInputFormatter(80)],
        decoration: vineInputDecoration('Nom du jeton', hint: 'Extension Chrome du bureau'),
      ),
      const SizedBox(height: 8),
      for (final scope in AccessToken.scopes.entries)
        ListTile(
          contentPadding: EdgeInsets.zero,
          selected: scope.key == _scope,
          leading: Icon(scope.key == _scope ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded),
          title: Text(scope.value),
          subtitle: Text(_help[scope.key] ?? '', style: _hintStyle),
          onTap: busy ? null : () => setState(() => _scope = scope.key),
        ),
    ],
  );
}

/// Montre le jeton créé : c'est la seule fois où il est lisible.
class TokenRevealDialog extends StatefulWidget {
  final CreatedToken created;

  /// Adresse du serveur, à saisir avec le jeton dans l'extension ou l'agent.
  final String server;

  const TokenRevealDialog({super.key, required this.created, required this.server});

  @override
  State<TokenRevealDialog> createState() => _TokenRevealDialogState();
}

class _TokenRevealDialogState extends State<TokenRevealDialog> {
  bool _copied = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.created.token));
    if (mounted) setState(() => _copied = true);
  }

  @override
  Widget build(BuildContext context) {
    final forExtension = widget.created.scope == 'import';
    return AlertDialog(
      scrollable: true,
      title: const Text('Votre jeton d’accès'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Copiez-le maintenant : il ne sera plus jamais affiché.'),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFF0B1120),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFF1E293B)),
              ),
              child: SelectableText(
                widget.created.token,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 13, height: 1.4),
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _copy,
              icon: Icon(_copied ? Icons.check_rounded : Icons.copy_rounded, size: 18),
              label: Text(_copied ? 'Jeton copié' : 'Copier le jeton'),
            ),
            const SizedBox(height: 14),
            Text(
              forExtension
                  ? 'Dans l’extension VineNote, saisissez l’adresse de ce serveur (${widget.server}) puis ce jeton.'
                  : 'Adresse à donner à votre agent : ${widget.server}/mcp, avec ce jeton dans l’en-tête '
                        '« Authorization: Bearer ». Le fichier docs/MCP.md du projet détaille la configuration.',
              style: _hintStyle,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Fermer')),
      ],
    );
  }
}

/// Nettoyage des photos des articles validés depuis longtemps : la suppression
/// n'est proposée qu'après avoir montré ce qu'elle retirerait.
class PhotoCleanupDialog extends StatefulWidget {
  const PhotoCleanupDialog({super.key});

  @override
  State<PhotoCleanupDialog> createState() => _PhotoCleanupDialogState();
}

class _PhotoCleanupDialogState extends State<PhotoCleanupDialog> with FormDialogState<PhotoCleanupDialog> {
  final _days = TextEditingController(text: '180');

  /// Aperçu obtenu pour [_previewDays] ; effacé dès que la durée change.
  PhotoUsage? _preview;
  int _previewDays = 0;

  @override
  void dispose() {
    _days.dispose();
    super.dispose();
  }

  Future<void> _showPreview() async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final days = int.tryParse(_days.text.trim());
      if (days == null || days < 30 || days > 3650) {
        throw const FormatException('Indiquez une durée de 30 à 3650 jours.');
      }
      final preview = await AccountService.cleanupPreview(days);
      if (!mounted) return;
      setState(() {
        _preview = preview;
        _previewDays = days;
        busy = false;
      });
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        busy = false;
        error = describeError(failure);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    return formDialog(
      title: 'Nettoyer les anciennes photos',
      destructive: preview != null,
      submitLabel: preview == null
          ? 'Voir ce qui serait supprimé'
          : preview.photos == 0
          ? 'Rien à supprimer'
          : 'Supprimer ${preview.photos} photo${preview.photos > 1 ? 's' : ''}',
      onSubmit: preview == null
          ? _showPreview
          : preview.photos == 0
          ? null
          : () => submit(() => AccountService.cleanup(_previewDays)),
      fields: [
        const Text(
          'Les photos des articles dont l’avis est validé depuis longtemps sont supprimées du serveur. '
          'Les fiches, les avis et les notes sont conservés.',
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _days,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(4)],
          onChanged: (_) => setState(() => _preview = null),
          onSubmitted: (_) => _showPreview(),
          decoration: vineInputDecoration('Avis validé depuis plus de (jours)', helper: '30 jours au minimum.'),
        ),
        if (preview != null) ...[
          const SizedBox(height: 14),
          Text(
            preview.photos == 0
                ? 'Aucune photo ne correspond à cette durée.'
                : '${preview.photos} photo${preview.photos > 1 ? 's' : ''} de ${preview.items} '
                      'article${preview.items > 1 ? 's' : ''} (${preview.size}) '
                      '${preview.photos > 1 ? 'seront supprimées' : 'sera supprimée'} définitivement. '
                      'Téléchargez d’abord vos données si vous voulez les garder.',
            style: TextStyle(
              color: preview.photos == 0 ? const Color(0xFF94A3B8) : const Color(0xFFFDA4AF),
              height: 1.4,
            ),
          ),
        ],
      ],
    );
  }
}

/// Installer l'extension du navigateur : l'archive que l'instance fournit dans sa
/// propre version, puis les étapes à suivre dans Chrome ou Edge.
class ExtensionInstallDialog extends StatefulWidget {
  final String version;

  /// Adresse du serveur, à saisir dans l'extension.
  final String server;

  /// Lance le téléchargement de l'archive.
  final Future<void> Function() onDownload;

  const ExtensionInstallDialog({super.key, required this.version, required this.server, required this.onDownload});

  @override
  State<ExtensionInstallDialog> createState() => _ExtensionInstallDialogState();
}

class _ExtensionInstallDialogState extends State<ExtensionInstallDialog> {
  bool _downloading = false;
  bool _downloaded = false;
  bool _copied = false;
  String? _error;

  Future<void> _download() async {
    if (_downloading) return;
    setState(() {
      _downloading = true;
      _error = null;
    });
    try {
      await widget.onDownload();
      if (mounted) setState(() => _downloaded = true);
    } catch (failure) {
      if (mounted) setState(() => _error = describeError(failure));
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.server));
    if (mounted) setState(() => _copied = true);
  }

  Widget _step(int number, String text, {Widget? child}) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CircleAvatar(
          radius: 12,
          backgroundColor: const Color(0xFF1E293B),
          child: Text('$number', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(text, style: const TextStyle(height: 1.4)),
              if (child != null) ...[const SizedBox(height: 10), child],
            ],
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: const Text('Installer l’extension'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'L’extension lit vos pages Amazon Vine et envoie commandes et avis à ce serveur. '
              'Elle s’installe dans Chrome ou Edge, sur un ordinateur.',
              style: _hintStyle,
            ),
            const SizedBox(height: 18),
            _step(
              1,
              'Téléchargez l’archive, puis décompressez-la.',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FilledButton.icon(
                    onPressed: _downloading ? null : _download,
                    icon: Icon(_downloaded ? Icons.check_rounded : Icons.download_rounded, size: 18),
                    label: Text(_downloaded ? 'Téléchargement lancé' : 'Télécharger l’extension ${widget.version}'),
                  ),
                  if (_error case final message?) ...[const SizedBox(height: 10), ErrorBanner(message)],
                ],
              ),
            ),
            _step(
              2,
              'Dans Chrome ou Edge, ouvrez la page des extensions (chrome://extensions ou '
              'edge://extensions) et activez le mode développeur.',
            ),
            _step(3, 'Cliquez sur « Charger l’extension non empaquetée » et choisissez le dossier décompressé.'),
            _step(
              4,
              'Dans l’extension, ouvrez « Connexion au serveur » : saisissez l’adresse de ce serveur '
              'et un jeton d’accès de portée « Extension du navigateur ».',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SelectableText(widget.server, style: const TextStyle(fontFamily: 'monospace', fontSize: 13)),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _copy,
                    icon: Icon(_copied ? Icons.check_rounded : Icons.copy_rounded, size: 18),
                    label: Text(_copied ? 'Adresse copiée' : 'Copier l’adresse du serveur'),
                  ),
                ],
              ),
            ),
            const Text(
              'Après une mise à jour de ce serveur, téléchargez l’extension de nouveau et chargez-la '
              'de la même façon : elle remplace l’ancienne et garde ses réglages.',
              style: _hintStyle,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Fermer')),
      ],
    );
  }
}

/// Configuration administrateur de l'API Gemini (génération directe d'avis).
class GeminiConfigDialog extends StatefulWidget {
  final Household household;
  const GeminiConfigDialog({super.key, required this.household});

  @override
  State<GeminiConfigDialog> createState() => _GeminiConfigDialogState();
}

class _GeminiConfigDialogState extends State<GeminiConfigDialog> {
  static const _presets = ['gemini-2.5-flash', 'gemini-2.5-pro', 'gemini-2.5-flash-lite'];
  static const _emerald = Color(0xFF10B981);

  final _apiKey = TextEditingController();
  late final _model = TextEditingController(text: widget.household.geminiModel);
  bool _hidden = true;
  bool _saving = false;
  bool _testing = false;
  bool _loadingModels = false;
  List<GeminiModelInfo>? _availableModels;
  String? _error;
  String? _testOk;

  bool get _busy => _saving || _testing;

  @override
  void initState() {
    super.initState();
    if (widget.household.geminiConfigured) {
      unawaited(_loadModels(silent: true));
    }
  }

  @override
  void dispose() {
    _apiKey.dispose();
    _model.dispose();
    super.dispose();
  }

  Future<void> _loadModels({bool silent = false}) async {
    if (_loadingModels) return;
    final key = _apiKey.text.trim();
    if (!widget.household.geminiConfigured && key.isEmpty) {
      if (!silent) {
        setState(() {
          _error = 'Saisissez une clé API Gemini avant de lister les modèles.';
          _testOk = null;
        });
      }
      return;
    }
    setState(() {
      _loadingModels = true;
      if (!silent) _error = null;
    });
    try {
      final models = await AccountService.listGeminiModels(apiKey: key.isEmpty ? null : key);
      if (mounted) setState(() => _availableModels = models);
    } catch (failure) {
      if (mounted && !silent) setState(() => _error = describeError(failure));
    } finally {
      if (mounted) setState(() => _loadingModels = false);
    }
  }

  Future<void> _test() async {
    if (_busy) return;
    final key = _apiKey.text.trim();
    final model = _model.text.trim();
    if (!widget.household.geminiConfigured && key.isEmpty) {
      setState(() {
        _error = 'Saisissez une clé API Gemini avant de tester.';
        _testOk = null;
      });
      return;
    }
    setState(() {
      _testing = true;
      _error = null;
      _testOk = null;
    });
    try {
      final testedModel = await AccountService.testGeminiConfig(
        apiKey: key.isEmpty ? null : key,
        model: model.isEmpty ? null : model,
      );
      if (mounted) {
        setState(() => _testOk = 'Connexion réussie ($testedModel).');
        if (_availableModels == null) unawaited(_loadModels(silent: true));
      }
    } catch (failure) {
      if (mounted) setState(() => _error = describeError(failure));
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _save() async {
    if (_busy) return;
    final key = _apiKey.text.trim();
    final model = _model.text.trim();
    if (!widget.household.geminiConfigured && key.isEmpty) {
      setState(() {
        _error = 'Saisissez une clé API Gemini.';
        _testOk = null;
      });
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
      _testOk = null;
    });
    try {
      final updated = await AccountService.updateGeminiConfig(
        apiKey: key.isEmpty ? null : key,
        model: model.isEmpty ? null : model,
      );
      if (mounted) Navigator.of(context).pop(updated);
    } catch (failure) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = describeError(failure);
        });
      }
    }
  }

  Future<void> _clearKey() async {
    if (_busy) return;
    setState(() {
      _saving = true;
      _error = null;
      _testOk = null;
    });
    try {
      final updated = await AccountService.updateGeminiConfig(apiKey: '');
      if (mounted) Navigator.of(context).pop(updated);
    } catch (failure) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = describeError(failure);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final configured = widget.household.geminiConfigured;
    final currentModel = _model.text.trim();
    return AlertDialog(
      scrollable: true,
      title: const Text('API Gemini (génération directe)'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Permet de générer un avis en un clic depuis chaque fiche, en complément du mode MCP. '
              'La clé est stockée uniquement sur votre serveur et exclue de l’export ZIP.',
              style: _hintStyle,
            ),
            const SizedBox(height: 14),
            if (_error case final message?) ...[
              ErrorBanner(message),
              const SizedBox(height: 12),
            ],
            if (_testOk case final message?) ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: _emerald.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: _emerald.withValues(alpha: 0.4)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.check_circle_outline_rounded, color: _emerald, size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(message, style: const TextStyle(color: Color(0xFF6EE7B7), fontSize: 13)),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
            ],
            TextField(
              controller: _apiKey,
              obscureText: _hidden,
              autocorrect: false,
              enableSuggestions: false,
              inputFormatters: [LengthLimitingTextInputFormatter(200)],
              decoration: vineInputDecoration(
                'Clé API Gemini',
                hint: configured
                    ? 'Laisser vide pour conserver (${widget.household.geminiKeyHint})'
                    : 'Clé créée dans Google AI Studio',
                helper: configured
                    ? 'Clé actuelle enregistrée (${widget.household.geminiKeyHint}). Saisissez-en une nouvelle pour la remplacer.'
                    : 'Utilise les crédits ou la facturation associés à cette clé Google AI Studio.',
                suffixIcon: IconButton(
                  tooltip: _hidden ? 'Afficher la clé' : 'Masquer la clé',
                  icon: Icon(_hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined, size: 20),
                  onPressed: () => setState(() => _hidden = !_hidden),
                ),
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _model,
              autocorrect: false,
              enableSuggestions: false,
              inputFormatters: [LengthLimitingTextInputFormatter(64)],
              onChanged: (_) => setState(() {}),
              decoration: vineInputDecoration(
                'Modèle Gemini',
                hint: 'gemini-2.5-flash',
              ),
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  _availableModels != null
                      ? 'Modèles disponibles (${_availableModels!.length})'
                      : 'Modèles courants',
                  style: _hintStyle,
                ),
                TextButton.icon(
                  onPressed: _busy || _loadingModels ? null : () => _loadModels(),
                  icon: _loadingModels
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_rounded, size: 16),
                  label: Text(_availableModels != null ? 'Actualiser' : 'Lister les modèles'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            if (_availableModels case final models? when models.isNotEmpty)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 150),
                child: SingleChildScrollView(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      for (final model in models)
                        Tooltip(
                          message: model.displayName,
                          child: ChoiceChip(
                            label: Text(model.id, style: const TextStyle(fontSize: 12)),
                            selected: currentModel == model.id,
                            onSelected: _busy
                                ? null
                                : (_) => setState(() {
                                    _model.text = model.id;
                                    _testOk = null;
                                  }),
                          ),
                        ),
                    ],
                  ),
                ),
              )
            else
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final preset in _presets)
                    ChoiceChip(
                      label: Text(preset, style: const TextStyle(fontSize: 12)),
                      selected: currentModel == preset,
                      onSelected: _busy
                          ? null
                          : (_) => setState(() {
                              _model.text = preset;
                              _testOk = null;
                            }),
                    ),
                ],
              ),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: _busy ? null : _test,
              icon: _testing
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.network_check_rounded, size: 18),
              label: Text(_testing ? 'Test en cours…' : 'Tester la connexion'),
            ),
            if (configured) ...[
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _busy ? null : _clearKey,
                  icon: const Icon(Icons.delete_outline_rounded, size: 18),
                  label: const Text('Supprimer la clé enregistrée'),
                  style: TextButton.styleFrom(foregroundColor: const Color(0xFFFDA4AF)),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('Annuler'),
        ),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: Text(_saving ? 'Un instant…' : 'Enregistrer'),
        ),
      ],
    );
  }
}
