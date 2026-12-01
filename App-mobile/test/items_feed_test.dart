import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:vine_app/core/api/api_client.dart';
import 'package:vine_app/core/services/items_service.dart';
import 'package:vine_app/models/vine_item.dart';

typedef _PageRead = ({ItemsQuery query, int limit, String? cursor, String? since});

/// Serveur en mémoire : mêmes règles de tri, de page et de repère que l'API.
class _Server implements ItemsSource {
  final _items = <String, VineItem>{};
  final pageReads = <_PageRead>[];
  int countsReads = 0;
  int _clock = 0;

  /// Refus rendu à toutes les requêtes tant qu'il est défini.
  Object? failure;

  /// Taille maximale d'une page, quel que soit `limit` demandé.
  int? pageCap;

  /// Appelé une fois, à la fin de la prochaine requête (écriture concurrente).
  void Function()? afterNextRequest;

  DateTime get _now => DateTime.utc(2026, 1, 1).add(Duration(seconds: _clock));
  String get marker => _now.toIso8601String();

  /// Crée ou modifie un article ; chaque écriture avance le repère, sauf si elle
  /// tombe dans la même milliseconde que la précédente ([sameInstant]).
  void put(
    String id, {
    int day = 1,
    VineStatus status = VineStatus.received,
    ProductDisposition disposition = ProductDisposition.kept,
    String title = 'Produit',
    bool sameInstant = false,
  }) {
    if (!sameInstant) _clock++;
    final previous = _items[id];
    _items[id] = VineItem(
      id: id,
      asin: id,
      title: title,
      imageUrl: '',
      orderDate: previous?.orderDate ?? DateTime.utc(2026, 1, day),
      status: status,
      disposition: disposition,
      createdAt: previous?.createdAt ?? _now,
      updatedAt: _now,
    );
  }

  /// Articles commandés un jour après l'autre : le dernier nommé est le plus récent.
  void seed(List<String> ids) {
    for (final (index, id) in ids.indexed) {
      put(id, day: index + 1);
    }
  }

  void _done() {
    final hook = afterNextRequest;
    afterNextRequest = null;
    hook?.call();
  }

  @override
  Future<StatusCounts> getStatusCounts() async {
    countsReads++;
    if (failure case final error?) throw error;
    final counts = StatusCounts({null: _items.length}, marker);
    _done();
    return counts;
  }

  @override
  Future<ItemsPage> fetchPage(ItemsQuery query, {required int limit, String? cursor, String? updatedSince}) async {
    pageReads.add((query: query, limit: limit, cursor: cursor, since: updatedSince));
    if (failure case final error?) throw error;
    final since = updatedSince == null ? null : DateTime.parse(updatedSince);
    final matching = _items.values
        // Borne incluse, comme le serveur.
        .where((item) => query.matches(item) && (since == null || !item.updatedAt.isBefore(since)))
        .toList()
      ..sort((a, b) {
        final dates = b.orderDate.compareTo(a.orderDate);
        return dates == 0 ? b.id.compareTo(a.id) : dates;
      });
    final start = cursor == null ? 0 : int.parse(cursor);
    final size = pageCap == null || pageCap! > limit ? limit : pageCap!;
    final end = start + size < matching.length ? start + size : matching.length;
    final page = ItemsPage(matching.sublist(start, end), end < matching.length ? '$end' : null);
    _done();
    return page;
  }

  @override
  Future<VineItem?> getItem(String asin) async => _items[asin];
}

class _Harness {
  final server = _Server();
  final pulse = StreamController<StatusCounts>.broadcast();
  final mutations = StreamController<ItemMutation>.broadcast();

  ItemsFeed open({ItemsQuery query = ItemsQuery.all, int pageSize = 2}) =>
      ItemsFeed(server, query, pageSize, pulse: pulse.stream, mutations: mutations.stream);

  /// Battement du serveur : annonce son repère courant aux listes qui l'écoutent.
  Future<void> beat() async {
    pulse.add(StatusCounts(const {}, server.marker));
    await pumpEventQueue();
  }

  Future<void> close() async {
    await pulse.close();
    await mutations.close();
  }
}

List<String> _ids(ItemsFeed feed) => [for (final item in feed.currentItems!) item.id];

void main() {
  test('La première page arrive triée, la suite suit le curseur du serveur', () async {
    final h = _Harness()..server.seed(['A', 'B', 'C', 'D', 'E']);
    final feed = h.open();
    await pumpEventQueue();
    expect(_ids(feed), ['E', 'D']);
    expect(feed.hasMore, isTrue);

    await feed.loadMore();
    expect(_ids(feed), ['E', 'D', 'C', 'B']);
    await feed.loadMore();
    expect(_ids(feed), ['E', 'D', 'C', 'B', 'A']);
    expect(feed.hasMore, isFalse);

    await feed.loadMore();
    expect(h.server.pageReads.map((read) => read.cursor), [null, '2', '4']);
    await feed.dispose();
    await h.close();
  });

  test('Quand le repère avance, seuls les articles changés sont relus', () async {
    final h = _Harness()..server.seed(['A', 'B', 'C']);
    final feed = h.open(pageSize: 10);
    await pumpEventQueue();
    final loaded = h.server.marker;
    h.server.pageReads.clear();

    await h.beat();
    expect(h.server.pageReads, isEmpty, reason: 'repère inchangé : rien à relire');

    h.server.put('D', day: 9); // import de l'extension
    h.server.put('B', title: 'Produit renommé'); // autre appareil
    await h.beat();
    expect(_ids(feed), ['D', 'C', 'B', 'A']);
    expect(feed.currentItems![2].title, 'Produit renommé');
    expect(h.server.pageReads, hasLength(1));
    expect(h.server.pageReads.single.since, loaded);

    await h.beat();
    expect(h.server.pageReads, hasLength(1), reason: 'le repère atteint n’est pas relu');
    await feed.dispose();
    await h.close();
  });

  test('Une écriture tombée dans la milliseconde du repère est rattrapée au changement suivant', () async {
    final h = _Harness()..server.seed(['A', 'B']);
    final feed = h.open(pageSize: 10);
    await pumpEventQueue();

    h.server.put('Y', day: 20, sameInstant: true);
    await h.beat();
    expect(_ids(feed), ['B', 'A'], reason: 'le repère n’a pas bougé : rien ne signale encore cette écriture');

    h.server.put('Z', day: 21);
    await h.beat();
    expect(_ids(feed), ['Z', 'Y', 'B', 'A']);
    await feed.dispose();
    await h.close();
  });

  test('Un article qui ne correspond plus au filtre en sort, un autre y entre', () async {
    final h = _Harness();
    h.server
      ..put('A', day: 1)
      ..put('B', day: 2)
      ..put('C', day: 3, status: VineStatus.ordered);
    final feed = h.open(query: const ItemsQuery(pendingOnly: true), pageSize: 10);
    await pumpEventQueue();
    expect(_ids(feed), ['B', 'A']);

    h.server
      ..put('A', status: VineStatus.validated)
      ..put('C', status: VineStatus.received);
    await h.beat();
    expect(_ids(feed), ['C', 'B']);
    // Les changements sont lus sans le filtre : sinon l'article validé resterait affiché.
    expect(h.server.pageReads.last.query.toParams(), isEmpty);
    await feed.dispose();
    await h.close();
  });

  test('Une modification faite sur cet appareil s’applique sans requête', () async {
    final h = _Harness()..server.seed(['A', 'B']);
    final feed = h.open(query: const ItemsQuery(status: VineStatus.received), pageSize: 10);
    await pumpEventQueue();
    final pages = h.server.pageReads.length, counts = h.server.countsReads;
    VineItem local(String id, VineStatus status) => VineItem(
      id: id,
      asin: id,
      title: 'Produit',
      imageUrl: '',
      status: status,
      orderDate: DateTime.utc(2026, 2),
      createdAt: DateTime.utc(2026, 2),
      updatedAt: DateTime.utc(2026, 2),
    );

    h.mutations.add(ItemMutation(local('A', VineStatus.validated), affectsCounts: true));
    h.mutations.add(ItemMutation(local('Z', VineStatus.received)));
    h.mutations.add(ItemMutation(local('Y', VineStatus.ordered)));
    await pumpEventQueue();
    expect(_ids(feed), ['Z', 'B']);
    expect(h.server.pageReads, hasLength(pages));
    expect(h.server.countsReads, counts);
    await feed.dispose();
    await h.close();
  });

  test('Au-delà de cinq pages de changements, la liste est relue en entier', () async {
    final h = _Harness()..server.seed(['A', 'B', 'C', 'D', 'E', 'F', 'G']);
    final feed = h.open(pageSize: 10);
    await pumpEventQueue();
    h.server.pageReads.clear();

    h.server.pageCap = 1;
    for (final id in ['A', 'B', 'C', 'D', 'E', 'F']) {
      h.server.put(id, title: 'Modifié');
    }
    h.server.put('H', day: 20);
    await h.beat();
    h.server.pageCap = null;

    final changes = h.server.pageReads.where((read) => read.since != null).length;
    final reloads = h.server.pageReads.where((read) => read.since == null).toList();
    expect(changes, 5);
    expect(reloads, hasLength(1));
    expect(reloads.single.cursor, isNull);
    await feed.dispose();
    await h.close();
  });

  test('Liste mise en veille : aucune requête, puis rattrapage au retour', () async {
    final h = _Harness()..server.seed(['A', 'B']);
    final feed = h.open(pageSize: 10);
    await pumpEventQueue();
    feed.suspend();
    await pumpEventQueue();
    expect(h.pulse.hasListener, isFalse);
    final pages = h.server.pageReads.length, counts = h.server.countsReads;

    h.server.put('Z', day: 30);
    await h.beat();
    expect(h.server.pageReads, hasLength(pages));
    expect(h.server.countsReads, counts);
    expect(_ids(feed), ['B', 'A'], reason: 'les pages restent en mémoire');

    feed.resume();
    await pumpEventQueue();
    expect(h.pulse.hasListener, isTrue);
    expect(_ids(feed), ['Z', 'B', 'A']);
    await feed.dispose();
    await h.close();
  });

  test('Une écriture survenue pendant le premier chargement n’est pas perdue', () async {
    final h = _Harness()..server.seed(['A', 'B']);
    // Entre les deux requêtes du chargement, l'extension importe un article.
    h.server.afterNextRequest = () => h.server.put('N', day: 15);
    final feed = h.open(pageSize: 10);
    await pumpEventQueue();
    await h.beat();
    expect(_ids(feed), ['N', 'B', 'A']);
    await feed.dispose();
    await h.close();
  });

  test('Une erreur de lecture vide la liste, et « Actualiser » la rétablit', () async {
    final h = _Harness()..server.seed(['A', 'B']);
    final feed = h.open(pageSize: 10);
    final errors = <Object>[];
    final sub = feed.stream.listen((_) {}, onError: errors.add);
    await pumpEventQueue();
    expect(_ids(feed), ['B', 'A']);

    h.server.failure = const ApiException(500, 'Panne du serveur.');
    await feed.reload();
    await pumpEventQueue();
    expect(feed.currentItems, isNull, reason: 'ne pas laisser une liste qu’on ne peut plus garantir');
    expect(errors, hasLength(1));

    h.server.failure = null;
    await feed.reload();
    expect(_ids(feed), ['B', 'A']);
    await sub.cancel();
    await feed.dispose();
    await h.close();
  });

  test('Tout charger lit les pages restantes et n’émet la liste qu’une fois', () async {
    final h = _Harness()..server.seed(['A', 'B', 'C', 'D', 'E', 'F', 'G']);
    final feed = h.open();
    await pumpEventQueue();
    h.server.pageCap = 2;
    final emitted = <int>[];
    final sub = feed.stream.listen((items) => emitted.add(items.length));

    await feed.loadAll();
    await pumpEventQueue();
    expect(_ids(feed), ['G', 'F', 'E', 'D', 'C', 'B', 'A']);
    expect(emitted, [7]);
    expect(feed.hasMore, isFalse);
    await sub.cancel();
    await feed.dispose();
    await h.close();
  });

  test('Un seul filtre suit le serveur ; revenir à un filtre retrouve ses pages', () async {
    final h = _Harness()..server.seed(['A', 'B', 'C', 'D']);
    final cache = ItemsFeedCache<String>();
    final all = cache.activate('tous', h.open);
    await pumpEventQueue();
    await all.loadMore();
    expect(_ids(all), ['D', 'C', 'B', 'A']);

    final pending = cache.activate('à faire', () => h.open(query: const ItemsQuery(pendingOnly: true)));
    await pumpEventQueue();
    h.server.pageReads.clear();
    h.server.put('E', day: 30);
    await h.beat();
    expect(_ids(pending).first, 'E');
    expect(_ids(all), ['D', 'C', 'B', 'A'], reason: 'le filtre caché ne suit plus le serveur');
    expect(h.server.pageReads, hasLength(1), reason: 'une seule liste a relu les changements');

    final restored = cache.activate('tous', () => throw StateError('La liste ne devait pas être recréée.'));
    await pumpEventQueue();
    expect(restored, same(all));
    expect(_ids(restored), ['E', 'D', 'C', 'B', 'A'], reason: 'pages gardées, changements rattrapés');
    await cache.clear();
    expect(h.pulse.hasListener, isFalse);
    await h.close();
  });

  test('Le filtre le moins récent est libéré, et tout l’est à la fermeture', () async {
    final h = _Harness()..server.seed(['A', 'B']);
    final cache = ItemsFeedCache<String>(capacity: 2);
    final oldest = cache.activate('a', h.open);
    cache.activate('b', h.open);
    cache.activate('c', h.open);
    await pumpEventQueue();

    final replacement = cache.activate('a', h.open);
    expect(replacement, isNot(same(oldest)));
    await pumpEventQueue();
    oldest.resume();
    await h.beat();
    expect(h.pulse.hasListener, isTrue);

    await cache.clear();
    expect(h.pulse.hasListener, isFalse);
    expect(h.mutations.hasListener, isFalse);
    await h.close();
  });

  group('Battement du serveur', () {
    testWidgets('bat toutes les vingt secondes, seulement quand on l’écoute', (tester) async {
      final server = _Server()..seed(['A']);
      final pulse = ServerPulse(source: server);
      await tester.pump(const Duration(minutes: 1));
      expect(server.countsReads, 0);

      final received = <StatusCounts>[];
      final sub = pulse.stream.listen(received.add);
      await tester.pump(const Duration(seconds: 19));
      expect(server.countsReads, 0);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(server.countsReads, 1);
      expect(received.single.marker, server.marker);

      // Application en arrière-plan : plus rien, puis une relecture immédiate au retour.
      pulse.pause();
      await tester.pump(const Duration(minutes: 5));
      expect(server.countsReads, 1);
      pulse.resume();
      await tester.pump();
      expect(server.countsReads, 2);

      // Sans « await » : attendre un futur né hors du temps simulé figerait le test.
      unawaited(sub.cancel());
      await tester.pump(const Duration(minutes: 5));
      expect(server.countsReads, 2);
    });

    testWidgets('un serveur injoignable n’arrête pas le battement', (tester) async {
      final server = _Server()..seed(['A']);
      final pulse = ServerPulse(source: server);
      final received = <StatusCounts>[];
      final errors = <Object>[];
      // Abonné sans traitement d'erreur, comme les listes : aucune panne ne doit lui parvenir.
      final sub = pulse.stream.listen(received.add);
      final failures = pulse.failures.listen(errors.add);

      server.failure = const ApiException(0, 'Serveur injoignable.');
      await tester.pump(const Duration(seconds: 20));
      await tester.pump();
      expect(errors, isEmpty, reason: 'coupure passagère : le prochain battement réessaie');

      server.failure = const ApiException(500, 'Panne du serveur.');
      await tester.pump(const Duration(seconds: 20));
      await tester.pump();
      expect(errors, hasLength(1));

      server.failure = null;
      await tester.pump(const Duration(seconds: 20));
      await tester.pump();
      expect(received, hasLength(1));
      unawaited(sub.cancel());
      unawaited(failures.cancel());
    });
  });
}
