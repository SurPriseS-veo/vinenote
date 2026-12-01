import 'package:flutter/material.dart';

import '../../core/api/api_client.dart';

/// Champ de saisie de l'application : fond sombre, bord arrondi, accent émeraude.
InputDecoration vineInputDecoration(String label, {String? hint, String? helper, Widget? suffixIcon}) {
  OutlineInputBorder border(Color color) => OutlineInputBorder(
    borderRadius: BorderRadius.circular(12),
    borderSide: BorderSide(color: color),
  );
  return InputDecoration(
    labelText: label,
    hintText: hint,
    helperText: helper,
    helperMaxLines: 3,
    suffixIcon: suffixIcon,
    filled: true,
    fillColor: const Color(0xFF0F172A),
    labelStyle: const TextStyle(color: Color(0xFF94A3B8)),
    hintStyle: const TextStyle(color: Color(0xFF475569)),
    helperStyle: const TextStyle(color: Color(0xFF64748B), fontSize: 11),
    enabledBorder: border(const Color(0xFF1E293B)),
    focusedBorder: border(const Color(0xFF10B981)),
    errorBorder: border(const Color(0xFFF43F5E)),
    focusedErrorBorder: border(const Color(0xFFF43F5E)),
  );
}

/// Message à montrer pour une opération refusée : celui du serveur quand il y en a un.
String describeError(Object error) {
  if (error is ApiException) return error.message;
  if (error is FormatException) return error.message;
  if (error is StateError) return error.message;
  // Cas imprévu : la cause va au journal de développement, l'écran reste sobre.
  debugPrint('Erreur inattendue : $error');
  return 'Opération impossible. Réessayez.';
}

/// Mot de passe masqué, avec bouton pour l'afficher.
class PasswordField extends StatefulWidget {
  final TextEditingController controller;
  final String label;
  final String? helper;
  final bool isNew;
  final TextInputAction textInputAction;
  final ValueChanged<String>? onSubmitted;

  const PasswordField({
    super.key,
    required this.controller,
    required this.label,
    this.helper,
    this.isNew = false,
    this.textInputAction = TextInputAction.done,
    this.onSubmitted,
  });

  @override
  State<PasswordField> createState() => _PasswordFieldState();
}

class _PasswordFieldState extends State<PasswordField> {
  bool _hidden = true;

  @override
  Widget build(BuildContext context) => TextField(
    controller: widget.controller,
    obscureText: _hidden,
    autocorrect: false,
    enableSuggestions: false,
    autofillHints: [widget.isNew ? AutofillHints.newPassword : AutofillHints.password],
    textInputAction: widget.textInputAction,
    onSubmitted: widget.onSubmitted,
    decoration: vineInputDecoration(
      widget.label,
      helper: widget.helper,
      suffixIcon: IconButton(
        tooltip: _hidden ? 'Afficher le mot de passe' : 'Masquer le mot de passe',
        icon: Icon(_hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined, size: 20),
        onPressed: () => setState(() => _hidden = !_hidden),
      ),
    ),
  );
}

/// Encart d'erreur des formulaires (rose sur fond sombre).
class ErrorBanner extends StatelessWidget {
  final String message;
  const ErrorBanner(this.message, {super.key});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: const Color(0xFFF43F5E).withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Row(
      children: [
        const Icon(Icons.error_outline_rounded, color: Color(0xFFFDA4AF), size: 20),
        const SizedBox(width: 10),
        Expanded(
          child: Text(message, style: const TextStyle(color: Color(0xFFFDA4AF), fontSize: 13)),
        ),
      ],
    ),
  );
}

/// Demande de confirmation avant une action qu'on ne peut pas défaire.
Future<bool> confirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  bool destructive = false,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      scrollable: true,
      title: Text(title),
      content: SizedBox(width: 420, child: Text(message)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Annuler')),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          style: destructive ? FilledButton.styleFrom(backgroundColor: Colors.redAccent) : null,
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  return confirmed == true;
}
