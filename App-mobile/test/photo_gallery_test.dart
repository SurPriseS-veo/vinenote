import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:vine_app/models/vine_item.dart';
import 'package:vine_app/ui/widgets/photo_gallery.dart';

VineItem item(String id, List<String> photos, {DateTime? purgedAt}) => VineItem(
  id: id,
  asin: id,
  title: 'Photo test',
  imageUrl: '',
  orderDate: DateTime(2026),
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
  photoIds: photos,
  photosPurgedAt: purgedAt,
);

/// Ce que la galerie demande au serveur.
class _Server {
  final uploads = <({String asin, Uint8List bytes})>[];
  final removed = <String>[];
  Object? failure;

  Future<VineItem> upload(String asin, Uint8List bytes) async {
    uploads.add((asin: asin, bytes: bytes));
    return item(asin, ['nouvelle']);
  }

  Future<VineItem> remove(String photoId) async {
    if (failure case final error?) throw error;
    removed.add(photoId);
    return item('A', const []);
  }
}

class _Picker extends Fake implements ImagePicker {
  int calls = 0;
  double? width;
  double? height;
  int? quality;
  bool? metadata;
  final result = Completer<XFile?>();
  @override
  Future<XFile?> pickImage({
    required ImageSource source,
    double? maxWidth,
    double? maxHeight,
    int? imageQuality,
    CameraDevice preferredCameraDevice = CameraDevice.rear,
    bool requestFullMetadata = true,
  }) {
    calls++;
    width = maxWidth;
    height = maxHeight;
    quality = imageQuality;
    metadata = requestFullMetadata;
    return result.future;
  }
}

/// Rend aussitôt le fichier choisi.
class _InstantPicker extends Fake implements ImagePicker {
  final XFile file;
  _InstantPicker(this.file);
  @override
  Future<XFile?> pickImage({
    required ImageSource source,
    double? maxWidth,
    double? maxHeight,
    int? imageQuality,
    CameraDevice preferredCameraDevice = CameraDevice.rear,
    bool requestFullMetadata = true,
  }) async => file;
}

Widget _gallery(VineItem item, {ImagePicker? picker, _Server? server}) {
  final backend = server ?? _Server();
  return MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: PhotoGallery(
          item: item,
          imagePicker: picker,
          upload: backend.upload,
          remove: backend.remove,
          photoUrl: (photoId) => 'https://vinenote.test/v1/photos/$photoId',
          photoHeaders: () => const {'Authorization': 'Bearer session-de-test'},
        ),
      ),
    ),
  );
}

PopupMenuButton<ImageSource> _addButton(WidgetTester tester) =>
    tester.widget<PopupMenuButton<ImageSource>>(find.byType(PopupMenuButton<ImageSource>));

void main() {
  testWidgets('Chaque photo est demandée au serveur avec la session de l’appareil', (tester) async {
    await tester.pumpWidget(_gallery(item('A', ['p1', 'p2'])));
    final images = tester
        .widgetList<Image>(find.byType(Image))
        .map((image) => image.image as NetworkImage)
        .toList();
    expect(images.map((image) => image.url), [
      'https://vinenote.test/v1/photos/p1',
      'https://vinenote.test/v1/photos/p2',
    ]);
    expect(images.every((image) => image.headers?['Authorization'] == 'Bearer session-de-test'), isTrue);
    expect(find.text('Photos du test (2)'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('La photo est réduite avant la compression, et un double choix est ignoré', (tester) async {
    final picker = _Picker();
    await tester.pumpWidget(_gallery(item('A', []), picker: picker));
    final select = _addButton(tester).onSelected!;
    select(ImageSource.gallery);
    select(ImageSource.gallery);
    await tester.pump();
    expect(picker.calls, 1);
    expect(picker.width, 1200);
    expect(picker.height, 1200);
    expect(picker.quality, 100);
    expect(picker.metadata, isFalse);
    expect(_addButton(tester).enabled, isFalse);

    picker.result.complete(null);
    await tester.pump();
    expect(_addButton(tester).enabled, isTrue);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('Une image choisie est convertie en JPEG puis envoyée une seule fois', (tester) async {
    final server = _Server();
    final source = img.encodePng(img.Image(width: 1600, height: 800));
    final picker = _InstantPicker(
      XFile.fromData(source, name: 'photo.png', mimeType: 'image/png', length: source.length),
    );
    await tester.pumpWidget(_gallery(item('A', []), picker: picker, server: server));

    // La compression tourne dans un isolat : elle a besoin du temps réel, et tout
    // ce qu'on y attend doit y être né (un futur du temps simulé n'y aboutirait pas).
    await tester.runAsync(() async {
      _addButton(tester).onSelected!(ImageSource.gallery);
      final deadline = DateTime.now().add(const Duration(seconds: 30));
      while (server.uploads.isEmpty && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    await tester.pump();

    expect(server.uploads.single.asin, 'A');
    final sent = server.uploads.single.bytes;
    expect(sent.sublist(0, 3), [0xFF, 0xD8, 0xFF], reason: 'signature JPEG');
    final decoded = img.decodeJpg(sent)!;
    expect((decoded.width, decoded.height), (1200, 600));
    expect(find.text('Photo ajoutée avec succès !'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('À dix photos, l’ajout est fermé', (tester) async {
    await tester.pumpWidget(_gallery(item('A', [for (var i = 0; i < 10; i++) 'p$i'])));
    expect(_addButton(tester).enabled, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Supprimer une photo le demande au serveur ; son refus est affiché', (tester) async {
    final server = _Server();
    await tester.pumpWidget(_gallery(item('A', ['p1']), server: server));
    await tester.tap(find.byTooltip('Supprimer la photo'));
    await tester.pump();
    expect(server.removed, ['p1']);

    server.failure = StateError('Photo introuvable.');
    await tester.tap(find.byTooltip('Supprimer la photo'));
    await tester.pump();
    expect(server.removed, ['p1']);
    expect(find.text('Photo non supprimée : Photo introuvable.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('Après un nettoyage, la fiche dit que les photos ont été retirées', (tester) async {
    await tester.pumpWidget(_gallery(item('A', [], purgedAt: DateTime(2026, 6))));
    expect(find.text("Photos retirées lors d'un nettoyage"), findsOneWidget);
    expect(find.textContaining('fiche et avis conservés'), findsOneWidget);
    expect(find.text('Aucune photo associée à ce test'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
