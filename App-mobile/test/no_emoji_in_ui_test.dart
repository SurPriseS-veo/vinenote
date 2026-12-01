import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  // La PWA n'embarque pas de police d'emoji : en afficher un dans l'interface lui
  // ferait télécharger cette police chez un tiers (fonts.gstatic.com) à chaque visite.
  test('Aucun emoji dans le code de l’interface : une icône à la place', () {
    // L'analyseur ne connaît pas les classes Unicode (\p{…}), valides avec « unicode: true ».
    // ignore: valid_regexps
    final pictograph = RegExp(r'\p{Extended_Pictographic}', unicode: true);
    final comment = RegExp(r'//.*$');
    final found = <String>[];
    final sources = Directory('lib').listSync(recursive: true).whereType<File>().where((file) => file.path.endsWith('.dart'));
    for (final file in sources) {
      final lines = file.readAsLinesSync();
      for (var index = 0; index < lines.length; index++) {
        // Les commentaires ne sont jamais affichés.
        if (pictograph.hasMatch(lines[index].replaceFirst(comment, ''))) found.add('${file.path}:${index + 1}');
      }
    }
    expect(found, isEmpty, reason: 'Utiliser IconText ou Icon (lib/ui/widgets/icon_text.dart).');
  });
}
