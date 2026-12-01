import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:vine_app/core/services/review_autosaver.dart';

ReviewDraft draft(String text) => ReviewDraft(text, 4, [], []);

void main() {
  testWidgets('Typing a burst writes only the latest value after the debounce', (tester) async {
    final writes = <String>[];
    final saver = ReviewAutosaver(initial: draft(''), save: (d) async => writes.add(d.text), onError: (_) => fail('Unexpected error'));
    for (int i = 0; i < 30; i++) {
      saver.update(draft('texte $i'));
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(writes, isEmpty);
    await tester.pump(const Duration(milliseconds: 800));
    expect(writes, ['texte 29']);
    await saver.close();
    expect(writes, hasLength(1));
  });

  test('Leaving a detail flushes the latest draft immediately', () async {
    final writes = <String>[];
    final saver = ReviewAutosaver(initial: draft(''), save: (d) async => writes.add(d.text), onError: (_) => fail('Unexpected error'));
    saver.update(draft('final'));
    await saver.close();
    expect(writes, ['final']);
  });

  test('Concurrent edits are serialized and snapshot mutable lists', () async {
    final gate = Completer<void>();
    final writes = <ReviewDraft>[];
    final saver = ReviewAutosaver(initial: draft(''), save: (d) async {
      writes.add(d);
      if (writes.length == 1) await gate.future;
    }, onError: (_) => fail('Unexpected error'));
    final pros = ['solide'];
    saver.update(ReviewDraft('premier', 3, pros, []));
    final first = saver.flush();
    await Future<void>.delayed(Duration.zero);
    pros.add('léger');
    saver.update(ReviewDraft('second', 5, pros, []));
    final second = saver.close();
    expect(writes.single.pros, ['solide']);
    gate.complete();
    await Future.wait([first, second]);
    expect(writes.map((d) => d.text), ['premier', 'second']);
  });

  test('A failed write remains retryable with the unchanged draft', () async {
    int attempts = 0;
    final errors = <Object>[];
    final saver = ReviewAutosaver(initial: draft(''), save: (d) async {
      if (++attempts == 1) throw StateError('offline');
    }, onError: errors.add);
    saver.update(draft('avis'));
    await saver.flush();
    expect(errors, hasLength(1));
    await saver.flush();
    expect(attempts, 2);
    await saver.close();
    expect(attempts, 2);
  });
}
