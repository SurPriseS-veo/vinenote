import 'dart:async';

import '../../models/household.dart';
import '../../models/vine_item.dart';
import '../api/api_client.dart';
import 'items_feed.dart';

export 'items_feed.dart';

/// Article que cet appareil vient de modifier : les listes ouvertes se mettent
/// à jour sans attendre le serveur.
class ItemMutation {
  final VineItem item;
  final bool affectsCounts;
  const ItemMutation(this.item, {this.affectsCounts = false});
}

/// Compteurs du foyer, et repère de la dernière écriture d'un article.
class StatusCounts {
  final Map<VineStatus?, int> counts;
  final int aiReviewReady;
  final int aiReviewRequested;

  /// Date serveur de la dernière écriture ; elle change dès qu'un article est
  /// importé ou modifié, d'où que cela vienne.
  final String? marker;
  const StatusCounts(this.counts, this.marker, {this.aiReviewReady = 0, this.aiReviewRequested = 0});
}

/// Une page d'articles rendue par le serveur.
class ItemsPage {
  final List<VineItem> items;
  final String? nextCursor;
  const ItemsPage(this.items, this.nextCursor);
}

/// Articles du foyer, lus et modifiés sur le serveur VineNote.
class ItemsService implements ItemsSource {
  final ApiClient _api;
  ItemsService({ApiClient? api}) : _api = api ?? ApiClient.instance;

  static final _changes = StreamController<ItemMutation>.broadcast();
  static Stream<ItemMutation> get changes => _changes.stream;

  /// Liste paginée, du plus récent au plus ancien, tenue à jour tant qu'elle est affichée.
  ItemsFeed openItems({
    VineStatus? filterStatus,
    bool pendingOnly = false,
    bool aiReviewReadyOnly = false,
    ProductDisposition? disposition,
    int pageSize = 150,
  }) {
    return ItemsFeed(
      this,
      ItemsQuery(
        status: filterStatus,
        pendingOnly: pendingOnly,
        aiReviewReadyOnly: aiReviewReadyOnly,
        disposition: disposition,
      ),
      pageSize.clamp(1, 150),
    );
  }

  @override
  Future<ItemsPage> fetchPage(
    ItemsQuery query, {
    required int limit,
    String? cursor,
    String? updatedSince,
  }) async {
    final data = await _api.get('/v1/items', query: {
      ...query.toParams(),
      'limit': '$limit',
      'cursor': ?cursor,
      'updatedSince': ?updatedSince,
    }) as Map<String, dynamic>;
    return ItemsPage(
      [for (final item in data['items'] as List<dynamic>) VineItem.fromJson(item as Map<String, dynamic>)],
      data['nextCursor'] as String?,
    );
  }

  /// L'article, ou `null` s'il n'existe plus.
  @override
  Future<VineItem?> getItem(String asin) async {
    try {
      return VineItem.fromJson(await _api.get('/v1/items/$asin') as Map<String, dynamic>);
    } on ApiException catch (error) {
      if (error.status == 404) return null;
      rethrow;
    }
  }

  @override
  Future<StatusCounts> getStatusCounts() async {
    final data = await _api.get('/v1/items/counts') as Map<String, dynamic>;
    return StatusCounts(
      {
        null: (data['total'] as num?)?.toInt() ?? 0,
        for (final status in VineStatus.values) status: (data[status.name] as num?)?.toInt() ?? 0,
      },
      data['updatedAt'] as String?,
      aiReviewReady: (data['aiReviewReady'] as num?)?.toInt() ?? 0,
      aiReviewRequested: (data['aiReviewRequested'] as num?)?.toInt() ?? 0,
    );
  }

  Future<Household> getHousehold() async =>
      Household.fromJson(await _api.get('/v1/household') as Map<String, dynamic>);

  Future<VineItem> updateItemStatus(String asin, VineStatus status) =>
      _mutate(_api.patch('/v1/items/$asin/status', {'status': status.name}), affectsCounts: true);

  Future<VineItem> updateItemDisposition({
    required String asin,
    required ProductDisposition disposition,
    double? resalePrice,
    String? resalePlatform,
    DateTime? dispositionDate,
    String? recipient,
  }) {
    return _mutate(_api.patch('/v1/items/$asin/disposition', {
      'disposition': disposition.name,
      if (disposition == ProductDisposition.sold) ...{
        'resalePrice': resalePrice,
        'resalePlatform': resalePlatform ?? '',
      },
      if (disposition == ProductDisposition.donated) 'dispositionRecipient': recipient ?? '',
      if (disposition != ProductDisposition.kept && dispositionDate != null)
        'dispositionDate': dispositionDate.toUtc().toIso8601String(),
    }));
  }

  /// Brouillon d'avis, note et points forts/faibles.
  Future<VineItem> updateReview({
    required String asin,
    required String reviewDraft,
    required int rating,
    required List<String> pros,
    required List<String> cons,
  }) {
    return _mutate(_api.patch('/v1/items/$asin/review', {
      'reviewDraft': reviewDraft,
      'rating': rating,
      'pros': pros,
      'cons': cons,
    }));
  }

  /// File d'avis IA : demande, annulation, consigne ponctuelle ou retouche du texte généré.
  Future<VineItem> updateAiReview({
    required String asin,
    bool? requested,
    String? prompt,
    String? aiReview,
  }) {
    return _mutate(_api.patch('/v1/items/$asin/ai-review', {
      'requested': ?requested,
      'prompt': ?prompt,
      'aiReview': ?aiReview,
    }), affectsCounts: true);
  }

  /// Génère directement un avis IA côté serveur (API Gemini) à partir des notes,
  /// points forts/faibles, photos et consignes de l'article.
  Future<VineItem> generateAiReview({
    required String asin,
    String? prompt,
  }) {
    return _mutate(
      _api.post(
        '/v1/items/$asin/ai-review/generate',
        body: {'prompt': ?prompt},
        timeout: const Duration(seconds: 75),
      ),
      affectsCounts: true,
    );
  }

  /// Diffuse un article modifié ailleurs que par ce service (envoi ou retrait d'une photo).
  static void notify(VineItem item, {bool affectsCounts = false}) =>
      _changes.add(ItemMutation(item, affectsCounts: affectsCounts));

  Future<VineItem> _mutate(Future<dynamic> request, {bool affectsCounts = false}) async {
    final item = VineItem.fromJson(await request as Map<String, dynamic>);
    notify(item, affectsCounts: affectsCounts);
    return item;
  }
}

/// Bat toutes les vingt secondes tant qu'un écran l'écoute : relit les compteurs
/// du foyer, dont le repère dit si des articles ont changé sur le serveur
/// (import de l'extension, autre appareil, agent).
class ServerPulse {
  ServerPulse({ItemsSource? source, this.interval = const Duration(seconds: 20)})
      : _source = source ?? ItemsService();
  static final ServerPulse instance = ServerPulse();

  final ItemsSource _source;
  final Duration interval;
  Timer? _timer;
  bool _paused = false;
  bool _checking = false;
  late final StreamController<StatusCounts> _controller = StreamController<StatusCounts>.broadcast(
    onListen: _schedule,
    onCancel: () => _timer?.cancel(),
  );

  final _failures = StreamController<ApiException>.broadcast();

  /// Compteurs relus à chaque battement. Ce flux ne porte jamais d'erreur.
  Stream<StatusCounts> get stream => _controller.stream;

  /// Refus du serveur pendant un battement (une simple coupure n'en est pas un).
  /// Seul l'écran qui affiche cette panne s'y abonne.
  Stream<ApiException> get failures => _failures.stream;

  /// Application en arrière-plan : aucune requête tant qu'elle n'est pas revenue.
  void pause() {
    _paused = true;
    _timer?.cancel();
  }

  void resume() {
    if (!_paused) return;
    _paused = false;
    if (_controller.hasListener) unawaited(check());
  }

  /// Relit tout de suite, puis reprend le rythme.
  Future<void> check() async {
    if (_checking) return;
    _checking = true;
    try {
      final counts = await _source.getStatusCounts();
      if (!_controller.isClosed) _controller.add(counts);
    } on ApiException catch (error) {
      // Serveur momentanément injoignable : le prochain battement réessaiera.
      if (!error.unreachable) _failures.add(error);
    } finally {
      _checking = false;
      _schedule();
    }
  }

  void _schedule() {
    _timer?.cancel();
    if (_paused || !_controller.hasListener) return;
    _timer = Timer(interval, () => unawaited(check()));
  }
}
