import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vine_app/models/vine_item.dart';
import 'package:vine_app/ui/widgets/review_editor.dart';

VineItem item(String id) => VineItem(id: id, asin: id, title: 'Produit', imageUrl: '',
  orderDate: DateTime(2026), createdAt: DateTime(2026), updatedAt: DateTime(2026));

void main() {
  testWidgets('A narrow editor has no overflow and flushes to the original item on switch', (tester) async {
    final writes = <String>[];
    Widget editor(String id) => MaterialApp(home: Scaffold(body: Center(child: SizedBox(width: 280,
      child: SingleChildScrollView(child: ReviewEditor(item: item(id), onSave: (text, rating, pros, cons) async {
        writes.add('$id:$text');
      }))))));
    await tester.pumpWidget(editor('A'));
    expect(tester.takeException(), isNull);
    await tester.enterText(find.byType(TextField).first, 'Avis encore en cours');
    await tester.pumpWidget(editor('B'));
    await tester.pump();
    expect(writes, ['A:Avis encore en cours']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('A save failure is visible with an explicit retry', (tester) async {
    int attempts = 0;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(
      child: ReviewEditor(item: item('A'), onSave: (text, rating, pros, cons) async {
        if (++attempts == 1) throw StateError('refused');
      })))));
    await tester.enterText(find.byType(TextField).first, 'Avis');
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pump();
    expect(find.text('Échec de sauvegarde'), findsOneWidget);
    await tester.tap(find.text('Réessayer'));
    await tester.pump();
    expect(attempts, 2);
  });

  testWidgets('Copy all includes title once, rating, review and pros/cons', (tester) async {
    String? copied;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map<Object?, Object?>)['text'] as String?;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final product = VineItem(
      id: 'B', asin: 'B', title: 'Lampe de bureauLampe de bureau', rating: 4, imageUrl: '',
      orderDate: DateTime(2026), createdAt: DateTime(2026), updatedAt: DateTime(2026),
      pros: const ['Lumière douce'], cons: const ['Câble court'], reviewDraft: 'Mon avis privé',
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SizedBox(width: 280,
      child: SingleChildScrollView(child: ReviewEditor(item: product,
        onSave: (text, rating, pros, cons) async {}))))));
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Tout copier'));
    await tester.pump();
    expect(copied, 'Titre : Lampe de bureau\nNote : 4/5\n\nAvis :\nMon avis privé\n\n'
      'Points forts :\n• Lumière douce\n\nPoints faibles :\n• Câble court');
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('Photo download button appears only with photos and downloads them', (tester) async {
    VineItem? downloaded;
    Widget editor(List<String> photos) => MaterialApp(home: Scaffold(body: SizedBox(width: 280,
      child: SingleChildScrollView(child: ReviewEditor(
        item: VineItem(id: 'P', asin: 'P', title: 'Produit', imageUrl: '', photoIds: photos,
          orderDate: DateTime(2026), createdAt: DateTime(2026), updatedAt: DateTime(2026)),
        onSave: (text, rating, pros, cons) async {},
        downloadPhotos: (item, {onProgress}) async {
          downloaded = item;
          return item.photoIds.length;
        },
      )))));
    await tester.pumpWidget(editor(const []));
    expect(find.textContaining('Télécharger les photos'), findsNothing);
    await tester.pumpWidget(editor(const ['a.jpg', 'b.jpg']));
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Télécharger les photos (2)'));
    await tester.pump();
    expect(downloaded?.photoIds, ['a.jpg', 'b.jpg']);
    expect(find.text('Ouverture de 2 téléchargement(s) demandée.'), findsOneWidget);
  });

  testWidgets('Review recommendation disappears at 500 characters', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(
      child: ReviewEditor(item: item('C'), onSave: (text, rating, pros, cons) async {})))));
    expect(find.text('Recommandé : 500 caractères minimum'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'a' * 500);
    await tester.pump();
    expect(find.text('Recommandé : 500 caractères minimum'), findsNothing);
    await tester.pump(const Duration(milliseconds: 900));
  });
}
