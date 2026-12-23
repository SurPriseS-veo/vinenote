import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vine_app/models/vine_item.dart';
import 'package:vine_app/ui/widgets/ai_review_section.dart';
import 'package:vine_app/ui/widgets/item_card.dart';

VineItem _item({
  VineStatus status = VineStatus.received,
  String aiReview = '',
  DateTime? aiReviewRequestedAt,
  String aiReviewPrompt = '',
  DateTime? aiReviewUpdatedAt,
}) {
  final now = DateTime(2026, 12, 2, 16, 0);
  return VineItem(
    id: 'B000000001',
    asin: 'B000000001',
    title: 'Veste légère',
    imageUrl: '',
    orderDate: now,
    status: status,
    aiReview: aiReview,
    aiReviewRequestedAt: aiReviewRequestedAt,
    aiReviewPrompt: aiReviewPrompt,
    aiReviewUpdatedAt: aiReviewUpdatedAt,
    createdAt: now,
    updatedAt: now,
  );
}

void main() {
  testWidgets('AiReviewSection sends request with optional prompt, cancels and marks as posted', (tester) async {
    ({bool? requested, String? prompt, String? aiReview})? lastCall;
    var markedPosted = false;
    var item = _item();

    Future<void> pump(VineItem current) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: AiReviewSection(
              item: current,
              onUpdate: ({requested, prompt, aiReview}) async {
                lastCall = (requested: requested, prompt: prompt, aiReview: aiReview);
                return current;
              },
              onMarkPosted: () async {
                markedPosted = true;
                return current.copyWith(status: VineStatus.reviewed);
              },
            ),
          ),
        ),
      ),
    );

    await pump(item);
    expect(find.text('Demander l’avis à l’IA'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Fais court.');
    await tester.tap(find.text('Demander l’avis à l’IA'));
    await tester.pumpAndSettle();
    expect(lastCall?.requested, isTrue);
    expect(lastCall?.prompt, 'Fais court.');

    item = _item(aiReviewRequestedAt: DateTime(2026, 12, 2, 16, 5), aiReviewPrompt: 'Fais court.');
    await pump(item);
    expect(find.text('En attente de l’IA'), findsOneWidget);
    await tester.tap(find.text('Annuler la demande'));
    await tester.pumpAndSettle();
    expect(lastCall?.requested, isFalse);

    item = _item(aiReview: 'Très belle veste légère et agréable.', aiReviewUpdatedAt: DateTime(2026, 12, 2, 16, 10));
    await pump(item);
    expect(find.textContaining('Avis IA prêt'), findsOneWidget);
    expect(find.text('Copier l’avis IA'), findsOneWidget);
    expect(find.text('Marquer comme posté'), findsOneWidget);
    expect(find.text('Redemander à l’IA'), findsOneWidget);
    expect(find.text('Très belle veste légère et agréable.'), findsOneWidget);

    await tester.tap(find.text('Marquer comme posté'));
    await tester.pumpAndSettle();
    expect(markedPosted, isTrue);

    await pump(item.copyWith(status: VineStatus.reviewed));
    expect(find.text('Marquer comme posté'), findsNothing);
    expect(find.text('Avis posté'), findsOneWidget);
  });

  testWidgets('ItemCard displays pending and ready AI badges', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              ItemCard(
                item: _item(aiReviewRequestedAt: DateTime(2026, 12, 2, 16, 5)),
                isSelected: false,
                onTap: () {},
              ),
              ItemCard(
                item: _item(aiReview: 'Avis généré'),
                isSelected: false,
                onTap: () {},
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.text('IA en attente'), findsOneWidget);
    expect(find.text('Avis IA prêt'), findsOneWidget);
  });

  testWidgets('AiReviewSection collapses empty prompt when collapsiblePrompt is true', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: AiReviewSection(
              item: _item(),
              collapsiblePrompt: true,
              onUpdate: ({requested, prompt, aiReview}) async => _item(),
            ),
          ),
        ),
      ),
    );

    expect(find.byType(TextField), findsNothing);
    expect(find.text('Ajouter une consigne ponctuelle (facultatif)'), findsOneWidget);

    await tester.tap(find.text('Ajouter une consigne ponctuelle (facultatif)'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('AiReviewSection offers direct Gemini generation when directAiEnabled is true', (tester) async {
    String? generatedPrompt;
    var item = _item();

    Future<void> pump(VineItem current) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: AiReviewSection(
              item: current,
              directAiEnabled: true,
              onGenerate: ({prompt}) async {
                generatedPrompt = prompt;
                return current.copyWith(aiReview: 'Avis généré directement par Gemini.');
              },
            ),
          ),
        ),
      ),
    );

    await pump(item);
    expect(find.text('Générer l’avis (Gemini)'), findsOneWidget);
    expect(find.text('Demander l’avis à l’IA'), findsNothing);
    await tester.enterText(find.byType(TextField), 'Reste concis.');
    await tester.tap(find.text('Générer l’avis (Gemini)'));
    await tester.pumpAndSettle();
    expect(generatedPrompt, 'Reste concis.');

    item = _item(aiReview: 'Avis généré directement par Gemini.', aiReviewUpdatedAt: DateTime(2026, 12, 2, 16, 10));
    await pump(item);
    expect(find.text('Régénérer (Gemini)'), findsOneWidget);
    expect(find.text('Redemander à l’IA'), findsNothing);
  });
}
