import 'dart:async';

import '../../models/vine_item.dart';
import 'items_service.dart';

/// Filtre d'une liste d'articles, appliqué par le serveur et revérifié ici pour
/// les articles qui changent après le chargement.
class ItemsQuery {
  final VineStatus? status;
  final bool pendingOnly;
  final bool aiReviewReadyOnly;
  final ProductDisposition? disposition;
  const ItemsQuery({
    this.status,
    this.pendingOnly = false,
    this.aiReviewReadyOnly = false,
    this.disposition,
  });

  static const all = ItemsQuery();

  Map<String, String> toParams() => {
    'status': ?status?.name,
    if (pendingOnly) 'pendingOnly': 'true',
    if (aiReviewReadyOnly) 'aiReviewReadyOnly': 'true',
    'disposition': ?disposition?.name,
  };

  bool matches(VineItem item) =>
      (status == null || item.status == status) &&
      (!pendingOnly || item.status.awaitsReview) &&
      (!aiReviewReadyOnly || item.isAiReviewReadyToPost) &&
      (disposition == null || item.disposition == disposition);
}

/// Ce dont une liste a besoin du serveur.
abstract class ItemsSource {
  Future<ItemsPage> fetchPage(
    ItemsQuery query, {
    required int limit,
    String? cursor,
    String? updatedSince,
  });
  Future<VineItem?> getItem(String asin);
  Future<StatusCounts> getStatusCounts();
}

/// Liste d'articles chargée page par page, tenue à jour tant qu'elle est affichée.
///
/// Le serveur donne un repère (date de la dernière écriture d'un article). Quand
/// il avance, seuls les articles écrits depuis l'ancien repère, lui compris, sont
/// relus, quel que soit le nombre de pages déjà chargées. Une modification faite
/// sur cet appareil s'applique tout de suite.
class ItemsFeed {
  final ItemsSource source;
  final ItemsQuery query;
  final int pageSize;
  final Stream<StatusCounts> _pulse;
  final Stream<ItemMutation> _mutations;

  final _controller = StreamController<List<VineItem>>.broadcast();
  final Map<String, VineItem> _items = {};
  StreamSubscription<StatusCounts>? _pulseSub;
  StreamSubscription<ItemMutation>? _mutationSub;
  List<VineItem>? currentItems;
  String? _cursor;
  String? _marker;
  bool hasMore = true;
  bool loading = false;
  bool _disposed = false;
  bool _loadedHead = false;
  bool _syncing = false;
  int _generation = 0;

  /// Au-delà, autant tout relire que suivre les changements un par un.
  static const _maxChangePages = 5;

  Stream<List<VineItem>> get stream => _controller.stream;

  ItemsFeed(
    this.source,
    this.query,
    this.pageSize, {
    Stream<StatusCounts>? pulse,
    Stream<ItemMutation>? mutations,
  })  : _pulse = pulse ?? ServerPulse.instance.stream,
        _mutations = mutations ?? ItemsService.changes {
    resume();
  }

  /// Garde les pages en mémoire, sans plus rien demander au serveur.
  void suspend() {
    _generation++;
    unawaited(_pulseSub?.cancel());
    unawaited(_mutationSub?.cancel());
    _pulseSub = null;
    _mutationSub = null;
  }

  void resume() {
    if (_disposed || _pulseSub != null) return;
    final generation = ++_generation;
    _mutationSub = _mutations.listen((mutation) => apply(mutation.item));
    _pulseSub = _pulse.listen((counts) {
      if (generation == _generation) unawaited(_follow(counts.marker));
    });
    if (!_loadedHead) {
      unawaited(reload());
    } else {
      // Liste restée en mémoire pendant qu'une autre était affichée : rattraper ce qui a changé entre-temps.
      unawaited(_catchUp(generation));
    }
  }

  Future<void> _catchUp(int generation) async {
    try {
      final marker = (await source.getStatusCounts()).marker;
      if (generation == _generation) await _follow(marker);
    } catch (error, stack) {
      if (!_disposed && generation == _generation) _controller.addError(error, stack);
    }
  }

  /// Relit la première page et oublie les suivantes.
  Future<void> reload() async {
    final generation = _generation;
    try {
      // Repère pris avant la page : un changement survenu entre les deux sera relu, jamais perdu.
      final marker = (await source.getStatusCounts()).marker;
      final page = await source.fetchPage(query, limit: pageSize);
      if (_disposed || generation != _generation) return;
      _items
        ..clear()
        ..addEntries(page.items.map((item) => MapEntry(item.id, item)));
      _cursor = page.nextCursor;
      hasMore = page.nextCursor != null;
      _marker = marker;
      _loadedHead = true;
      _emit();
    } catch (error, stack) {
      if (_disposed || generation != _generation) return;
      // Ne pas laisser à l'écran une liste qu'on ne peut plus garantir.
      currentItems = null;
      _items.clear();
      _cursor = null;
      _loadedHead = false;
      hasMore = true;
      _controller.addError(error, stack);
    }
  }

  /// Article modifié : il entre dans la liste, y change, ou en sort selon le filtre.
  void apply(VineItem item) {
    if (_disposed || !_loadedHead) return;
    final known = _items.containsKey(item.id);
    if (query.matches(item)) {
      _items[item.id] = item;
    } else if (known) {
      _items.remove(item.id);
    } else {
      return;
    }
    _emit();
  }

  Future<void> _follow(String? marker) async {
    if (_disposed || _syncing || !_loadedHead || marker == null || marker == _marker) return;
    final since = _marker;
    if (since == null) return reload();
    _syncing = true;
    final generation = _generation;
    try {
      // Tous les articles changés, sans le filtre : celui qui ne lui correspond plus doit sortir de la liste.
      final changed = <VineItem>[];
      String? cursor;
      for (var page = 0; ; page++) {
        if (page == _maxChangePages) {
          await reload();
          return;
        }
        final result = await source.fetchPage(ItemsQuery.all, limit: 200, cursor: cursor, updatedSince: since);
        if (_disposed || generation != _generation) return;
        changed.addAll(result.items);
        cursor = result.nextCursor;
        if (cursor == null) break;
      }
      for (final item in changed) {
        if (query.matches(item)) {
          _items[item.id] = item;
        } else {
          _items.remove(item.id);
        }
      }
      _marker = marker;
      if (changed.isNotEmpty) _emit();
    } catch (error, stack) {
      if (!_disposed && generation == _generation) _controller.addError(error, stack);
    } finally {
      _syncing = false;
    }
  }

  void _emit() {
    if (_disposed) return;
    final items = _items.values.toList()
      ..sort((a, b) {
        final dates = b.orderDate.compareTo(a.orderDate);
        return dates == 0 ? b.id.compareTo(a.id) : dates;
      });
    currentItems = List.unmodifiable(items);
    _controller.add(currentItems!);
  }

  Future<void> loadMore() => _loadPages(1, pageSize);

  /// Charge toutes les pages suivantes et n'émet la liste qu'une fois, à la fin.
  Future<void> loadAll({int maxPages = 100}) => _loadPages(maxPages, 200);

  Future<void> _loadPages(int maxPages, int limit) async {
    if (_disposed || loading || !hasMore || !_loadedHead || _cursor == null) return;
    loading = true;
    final generation = _generation;
    try {
      for (var page = 0; page < maxPages && _cursor != null; page++) {
        final result = await source.fetchPage(query, limit: limit, cursor: _cursor);
        if (_disposed || generation != _generation) return;
        for (final item in result.items) {
          _items[item.id] = item;
        }
        _cursor = result.nextCursor;
        hasMore = _cursor != null;
      }
      _emit();
    } finally {
      loading = false;
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    _generation++;
    await _pulseSub?.cancel();
    await _mutationSub?.cancel();
    await _controller.close();
  }
}

/// Garde en mémoire les derniers filtres consultés. Seul le filtre affiché suit le serveur.
class ItemsFeedCache<K> {
  final int capacity;
  final Map<K, ItemsFeed> _feeds = {};
  ItemsFeed? _active;

  ItemsFeedCache({this.capacity = 3}) : assert(capacity > 0);

  ItemsFeed activate(K key, ItemsFeed Function() create) {
    _active?.suspend();
    final feed = _feeds.remove(key) ?? create();
    _feeds[key] = feed;
    while (_feeds.length > capacity) {
      unawaited(_feeds.remove(_feeds.keys.first)!.dispose());
    }
    _active = feed;
    feed.resume();
    return feed;
  }

  Future<void> clear() async {
    final feeds = _feeds.values.toList();
    _feeds.clear();
    _active = null;
    await Future.wait(feeds.map((feed) => feed.dispose()));
  }
}
