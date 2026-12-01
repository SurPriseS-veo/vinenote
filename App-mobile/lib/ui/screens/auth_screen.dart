import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/services/auth_service.dart';
import '../widgets/app_forms.dart';

/// Écran d'entrée, selon l'état de l'instance : adresse du serveur (application
/// installée), création du premier compte, ou connexion.
class AuthScreen extends StatefulWidget {
  final AuthService auth;
  const AuthScreen({super.key, required this.auth});

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final _server = TextEditingController();
  final _household = TextEditingController();
  final _displayName = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  bool _busy = false;
  String? _error;

  AuthService get _auth => widget.auth;

  @override
  void dispose() {
    for (final controller in [_server, _household, _displayName, _username, _password, _confirmation]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) setState(() => _error = describeError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _useServer() => _run(() => _auth.useServer(_server.text));

  void _login() => _run(() async {
    if (_username.text.trim().isEmpty || _password.text.isEmpty) {
      throw const FormatException('Saisissez votre identifiant et votre mot de passe.');
    }
    await _auth.login(_username.text.trim().toLowerCase(), _password.text);
  });

  void _setup() => _run(() async {
    if (_password.text != _confirmation.text) {
      throw const FormatException('Les deux mots de passe ne sont pas identiques.');
    }
    final username = _username.text.trim().toLowerCase();
    await _auth.setup(
      username: username,
      displayName: _displayName.text.trim().isEmpty ? username : _displayName.text.trim(),
      password: _password.text,
      householdName: _household.text,
    );
  });

  @override
  Widget build(BuildContext context) {
    final stage = _auth.stage;
    final (title, subtitle) = switch (stage) {
      AuthStage.needsServer => ('Votre serveur VineNote', 'Indiquez l’adresse de l’instance que vous hébergez.'),
      AuthStage.needsSetup => ('Bienvenue', 'Cette instance est neuve : le compte créé ici en sera l’administrateur.'),
      AuthStage.unreachable => (
        'Serveur injoignable',
        'Vos données sont sur votre serveur : il doit être joignable pour continuer.',
      ),
      _ => ('Votre espace Vine', 'Retrouvez vos commandes, vos avis et vos photos dans un seul endroit.'),
    };
    return Scaffold(
      backgroundColor: const Color(0xFF0B1120),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isCompact = constraints.maxWidth < 600;
            // Colonne de 460 px au plus, centrée par des marges du défilement lui-même :
            // la hauteur du contenu est ainsi mesurée à sa vraie largeur, et l'écran
            // défile au lieu de déborder quand la fenêtre est large mais peu haute.
            final side = math.max(0.0, (constraints.maxWidth - 460) / 2);
            return CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: side),
                  sliver: SliverFillRemaining(
                    hasScrollBody: false,
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: isCompact ? 28 : 36, vertical: isCompact ? 32 : 40),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Image.asset('assets/images/logo_icon.png', width: 36, height: 36),
                              const SizedBox(width: 10),
                              const Text(
                                'VineNote',
                                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, letterSpacing: 0.2),
                              ),
                            ],
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 36),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Container(
                                  width: 72,
                                  height: 72,
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF10B981).withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(22),
                                  ),
                                  child: Icon(
                                    stage == AuthStage.unreachable
                                        ? Icons.cloud_off_rounded
                                        : Icons.inventory_2_rounded,
                                    color: const Color(0xFF34D399),
                                    size: 36,
                                  ),
                                ),
                                const SizedBox(height: 28),
                                Text(
                                  title,
                                  style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w700, height: 1.12),
                                ),
                                const SizedBox(height: 12),
                                Text(
                                  subtitle,
                                  style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 16, height: 1.5),
                                ),
                              ],
                            ),
                          ),
                          AutofillGroup(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if ((_error ?? (stage == AuthStage.unreachable ? _auth.error : null))
                                    case final message?) ...[
                                  ErrorBanner(message),
                                  const SizedBox(height: 16),
                                ],
                                ...switch (stage) {
                                  AuthStage.needsServer => _serverForm(),
                                  AuthStage.needsSetup => _setupForm(),
                                  AuthStage.unreachable => _unreachableActions(),
                                  _ => _loginForm(),
                                },
                                const SizedBox(height: 16),
                                Text(
                                  kIsWeb || !_auth.server.startsWith('http')
                                      ? 'Vos données restent sur votre serveur.'
                                      : 'Connecté à ${Uri.parse(_auth.server).host}',
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(color: Color(0xFF64748B), fontSize: 12),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _primaryButton(String label, String busyLabel, VoidCallback onPressed, IconData icon) => FilledButton.icon(
    onPressed: _busy ? null : onPressed,
    style: FilledButton.styleFrom(
      backgroundColor: Colors.white,
      foregroundColor: const Color(0xFF0B1120),
      disabledBackgroundColor: Colors.white70,
      minimumSize: const Size.fromHeight(56),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    icon: _busy
        ? const SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF0B1120)),
          )
        : Icon(icon, size: 22),
    label: Text(_busy ? busyLabel : label, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
  );

  Widget _secondaryLink(String label, VoidCallback onPressed) => TextButton(
    onPressed: _busy ? null : onPressed,
    style: TextButton.styleFrom(foregroundColor: const Color(0xFF94A3B8)),
    child: Text(label, style: const TextStyle(fontSize: 12)),
  );

  List<Widget> _serverForm() => [
    TextField(
      controller: _server,
      keyboardType: TextInputType.url,
      autocorrect: false,
      textInputAction: TextInputAction.done,
      onSubmitted: (_) => _useServer(),
      decoration: vineInputDecoration('Adresse du serveur', hint: 'https://vinenote.exemple.fr'),
    ),
    const SizedBox(height: 16),
    _primaryButton('Continuer', 'Connexion au serveur…', _useServer, Icons.arrow_forward_rounded),
  ];

  List<Widget> _loginForm() => [
    TextField(
      controller: _username,
      autocorrect: false,
      enableSuggestions: false,
      autofillHints: const [AutofillHints.username],
      textInputAction: TextInputAction.next,
      decoration: vineInputDecoration('Identifiant'),
    ),
    const SizedBox(height: 12),
    PasswordField(controller: _password, label: 'Mot de passe', onSubmitted: (_) => _login()),
    const SizedBox(height: 16),
    _primaryButton('Se connecter', 'Connexion…', _login, Icons.login_rounded),
    if (!kIsWeb) _secondaryLink('Changer de serveur', () => _run(_auth.forgetServer)),
  ];

  List<Widget> _setupForm() => [
    TextField(
      controller: _household,
      textInputAction: TextInputAction.next,
      decoration: vineInputDecoration(
        'Nom du foyer',
        hint: 'Famille Martin',
        helper: 'Facultatif, modifiable ensuite.',
      ),
    ),
    const SizedBox(height: 12),
    TextField(
      controller: _displayName,
      autofillHints: const [AutofillHints.name],
      textInputAction: TextInputAction.next,
      decoration: vineInputDecoration('Votre nom', hint: 'Alice'),
    ),
    const SizedBox(height: 12),
    TextField(
      controller: _username,
      autocorrect: false,
      enableSuggestions: false,
      autofillHints: const [AutofillHints.newUsername],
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
      helper: '10 caractères au moins. Une phrase est plus simple à retenir.',
      isNew: true,
      textInputAction: TextInputAction.next,
    ),
    const SizedBox(height: 12),
    PasswordField(
      controller: _confirmation,
      label: 'Confirmer le mot de passe',
      isNew: true,
      onSubmitted: (_) => _setup(),
    ),
    const SizedBox(height: 16),
    _primaryButton('Créer le compte administrateur', 'Création…', _setup, Icons.admin_panel_settings_outlined),
  ];

  List<Widget> _unreachableActions() => [
    _primaryButton('Réessayer', 'Nouvel essai…', () => _run(_auth.refresh), Icons.refresh_rounded),
    if (!kIsWeb) _secondaryLink('Changer de serveur', () => _run(_auth.forgetServer)),
  ];
}
