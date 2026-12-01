import 'package:flutter/material.dart';

/// Texte précédé d'une petite icône de l'application, à la couleur du texte.
///
/// Remplace les emoji dans l'interface : la PWA n'embarque pas de police d'emoji,
/// et en afficher un lui ferait télécharger cette police chez un tiers.
class IconText extends StatelessWidget {
  final IconData icon;
  final String text;
  final TextStyle style;
  final TextAlign? textAlign;

  const IconText(this.icon, this.text, {super.key, required this.style, this.textAlign});

  @override
  Widget build(BuildContext context) => Text.rich(
    TextSpan(
      children: [
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: Padding(
            padding: const EdgeInsets.only(right: 4),
            child: Icon(icon, size: (style.fontSize ?? 12) + 2, color: style.color),
          ),
        ),
        TextSpan(text: text),
      ],
    ),
    style: style,
    textAlign: textAlign,
  );
}
