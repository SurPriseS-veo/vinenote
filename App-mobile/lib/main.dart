import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'core/services/auth_service.dart';
import 'core/utils/web_back_guard.dart';
import 'ui/screens/auth_screen.dart';
import 'ui/screens/responsive_layout.dart';
import 'ui/widgets/app_forms.dart';

void main() async {
  // Avant tout : le bouton retour de la PWA est géré par WebBackGuard.
  WebBackGuard.install();
  WidgetsFlutterBinding.ensureInitialized();

  // Dates en français dans les listes et les fiches.
  try {
    await initializeDateFormatting('fr_FR', null);
  } catch (error) {
    debugPrint('Localisation française indisponible : $error');
  }

  runApp(const VineApp());
}

class VineApp extends StatelessWidget {
  final Widget? home;
  const VineApp({super.key, this.home});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'VineNote',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF0B1120),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF10B981), // émeraude
          secondary: Color(0xFF34D399),
          surface: Color(0xFF0F172A),
        ),
        fontFamily: '-apple-system',
        useMaterial3: true,
      ),
      navigatorObservers: [WebBackGuard.navigatorObserver],
      home: home ?? const AuthGate(),
    );
  }
}

/// Choisit l'écran selon la session : attente, entrée (serveur, premier compte,
/// connexion) ou application.
class AuthGate extends StatefulWidget {
  /// Session suivie ; celle de l'application par défaut.
  final AuthService? auth;
  const AuthGate({super.key, this.auth});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  late final AuthService _auth = widget.auth ?? AuthService.instance;
  late AuthStage _shown = _auth.stage;
  String? _startError;

  @override
  void initState() {
    super.initState();
    _auth.addListener(_onSessionChanged);
    unawaited(_start());
  }

  @override
  void dispose() {
    _auth.removeListener(_onSessionChanged);
    super.dispose();
  }

  Future<void> _start() async {
    try {
      await _auth.start();
    } catch (error) {
      // Réglages de l'appareil illisibles : ne pas rester sur l'attente sans explication.
      if (mounted) setState(() => _startError = describeError(error));
    }
  }

  void _retry() {
    setState(() => _startError = null);
    unawaited(_start());
  }

  void _onSessionChanged() {
    final stage = _auth.stage;
    // Session fermée ou perdue : les écrans ouverts par-dessus (réglages, fiche d'un
    // article, boîte de dialogue) appartenaient à la session, ils se referment.
    if (_shown == AuthStage.signedIn && stage != AuthStage.signedIn && mounted) {
      Navigator.of(context).popUntil((route) => route.isFirst);
    }
    _shown = stage;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _auth,
    builder: (context, _) {
      final user = _auth.user;
      if (_startError case final message?) {
        return Scaffold(
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Démarrage impossible : $message', textAlign: TextAlign.center),
                  const SizedBox(height: 16),
                  FilledButton(onPressed: _retry, child: const Text('Réessayer')),
                ],
              ),
            ),
          ),
        );
      }
      return switch (_auth.stage) {
        AuthStage.loading => const Scaffold(
          backgroundColor: Color(0xFF0B1120),
          body: Center(child: CircularProgressIndicator(color: Color(0xFF10B981))),
        ),
        AuthStage.signedIn when user != null => ResponsiveMainScreen(user: user, auth: _auth),
        _ => AuthScreen(auth: _auth),
      };
    },
  );
}
