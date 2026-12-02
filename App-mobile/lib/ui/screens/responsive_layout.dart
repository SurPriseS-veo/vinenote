import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../models/app_user.dart';
import '../../models/vine_item.dart';
import '../../models/household.dart';
import '../../core/api/api_client.dart';
import '../../core/services/auth_service.dart';
import '../../core/services/items_service.dart';
import '../../core/utils/web_back_guard.dart';
import '../widgets/icon_text.dart';
import '../widgets/item_card.dart';
import '../widgets/item_detail_panel.dart';
import 'settings_screen.dart';

class ResponsiveMainScreen extends StatefulWidget {
  final AppUser user;

  /// Session de l'application, transmise aux réglages ; celle par défaut si absente.
  final AuthService? auth;

  const ResponsiveMainScreen({super.key, required this.user, this.auth});

  @override
  State<ResponsiveMainScreen> createState() => _ResponsiveMainScreenState();
}

enum PricePeriod {
  allTime,
  year,
  month;

  PricePeriod get next {
    switch (this) {
      case PricePeriod.allTime:
        return PricePeriod.year;
      case PricePeriod.year:
        return PricePeriod.month;
      case PricePeriod.month:
        return PricePeriod.allTime;
    }
  }
}

enum VineFilter {
  all,
  pendingReview,
  aiReviewReady,
  ordered,
  received,
  testing,
  reviewed,
  validated,
  sold,
  donated;

  String get label {
    switch (this) {
      case VineFilter.all:
        return 'Tous';
      case VineFilter.pendingReview:
        return 'Avis à faire';
      case VineFilter.aiReviewReady:
        return 'Avis IA prêts';
      case VineFilter.ordered:
        return 'Commandé';
      case VineFilter.received:
        return 'Reçu';
      case VineFilter.testing:
        return 'En test';
      case VineFilter.reviewed:
        return 'Avis rédigé';
      case VineFilter.validated:
        return 'Validé';
      case VineFilter.sold:
        return 'Vendu';
      case VineFilter.donated:
        return 'Donné';
    }
  }

  VineStatus? get status {
    switch (this) {
      case VineFilter.ordered:
        return VineStatus.ordered;
      case VineFilter.received:
        return VineStatus.received;
      case VineFilter.testing:
        return VineStatus.testing;
      case VineFilter.reviewed:
        return VineStatus.reviewed;
      case VineFilter.validated:
        return VineStatus.validated;
      default:
        return null;
    }
  }
}

class _ResponsiveMainScreenState extends State<ResponsiveMainScreen> with WidgetsBindingObserver {
  static final NumberFormat _currencyFormat = NumberFormat.currency(
    locale: 'fr_FR',
    symbol: '€',
    decimalDigits: 2,
  );

  final ItemsService _itemsService = ItemsService();
  final TextEditingController _searchController = TextEditingController();

  Household? _household;
  StreamSubscription<StatusCounts>? _pulseSub;
  StreamSubscription<ApiException>? _pulseFailureSub;
  String? _serverMarker;
  VineFilter _selectedFilter = VineFilter.all;
  String? _selectedItemId;
  String _searchQuery = '';
  PricePeriod _selectedPricePeriod = PricePeriod.allTime;

  // Pagination dynamique
  int _currentLimit = 50;
  ItemsFeed? _feed;
  final ItemsFeedCache<VineFilter> _feeds = ItemsFeedCache();
  StreamSubscription<ItemMutation>? _mutationSub;
  Timer? _countsTimer;
  Timer? _searchDebounce;
  DateTime? _lastBackPress;
  bool _countsLoading = false;
  bool _loadingPages = false;
  String? _countsError;
  Map<VineStatus?, int> _statusCounts = {};
  int _aiReviewReadyCount = 0;
  Stream<List<VineItem>>? _itemsStream;
  bool _isRefreshing = false;

  Future<void> _refreshData() async {
    if (_isRefreshing) return;
    setState(() => _isRefreshing = true);
    try {
      await Future.wait([_loadCounts(), _loadHousehold()]);
      if (mounted) setState(() => _updateItemsStream(reset: true));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Row(
              children: [
                Icon(
                  Icons.check_circle_rounded,
                  color: Color(0xFF10B981),
                  size: 18,
                ),
                SizedBox(width: 8),
                Text("Commandes et compteurs actualisés !"),
              ],
            ),
            backgroundColor: Color(0xFF1E293B),
            duration: Duration(seconds: 2),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Actualisation impossible. Réessayez.")),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isRefreshing = false);
      }
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _updateItemsStream();
    _loadHousehold().catchError((Object _) {
      // Nom du foyer et statut Vine indisponibles : la liste reste utilisable, « Actualiser » réessaie.
    });
    _loadCounts();
    // Le serveur est relu toutes les vingt secondes : compteurs à jour, et repère que
    // suivent les listes pour ne relire que les articles changés.
    _pulseSub = ServerPulse.instance.stream.listen((counts) {
      if (!mounted) return;
      final changed = _serverMarker != null && counts.marker != _serverMarker;
      _serverMarker = counts.marker;
      setState(() {
        _statusCounts = counts.counts;
        _aiReviewReadyCount = counts.aiReviewReady;
        _countsError = null;
      });
      // Un import de l'extension peut aussi avoir relevé le statut du compte Vine.
      if (changed) {
        _loadHousehold().catchError((Object _) {
          // Sans gravité : le prochain changement ou « Actualiser » le relira.
        });
      }
    });
    _pulseFailureSub = ServerPulse.instance.failures.listen((_) {
      if (mounted) setState(() => _countsError = 'Compteurs indisponibles. Actualisez pour réessayer.');
    });
    // Modification faite sur cet appareil : les listes l'appliquent d'elles-mêmes, seuls les compteurs sont à relire.
    _mutationSub = ItemsService.changes.listen((change) {
      if (change.affectsCounts) {
        _countsTimer?.cancel();
        _countsTimer = Timer(const Duration(seconds: 1), _loadCounts);
      }
    });
  }

  // Application en arrière-plan : plus aucune requête jusqu'à son retour.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      ServerPulse.instance.resume();
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      ServerPulse.instance.pause();
    }
  }

  @override
  void didUpdateWidget(covariant ResponsiveMainScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.user.id != widget.user.id) {
      _household = null;
      _statusCounts = {};
      _aiReviewReadyCount = 0;
      _selectedItemId = null;
      _countsTimer?.cancel();
      _updateItemsStream(reset: true);
      _loadCounts();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pulseSub?.cancel();
    _pulseFailureSub?.cancel();
    _mutationSub?.cancel();
    _countsTimer?.cancel();
    _searchDebounce?.cancel();
    unawaited(_feeds.clear());
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged(String val) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 250), () {
      if (mounted && _searchQuery != val) {
        setState(() => _searchQuery = val);
      }
    });
  }

  void _clearSearch() {
    _searchDebounce?.cancel();
    _searchController.clear();
    if (_searchQuery.isNotEmpty) {
      setState(() => _searchQuery = '');
    }
  }

  /// Retour du téléphone sur l'écran principal : on vide la recherche, puis on
  /// revient à « Tous », et seulement ensuite on quitte (après un second appui).
  void _handleBack() {
    if (_searchController.text.isNotEmpty || _searchQuery.isNotEmpty) {
      FocusManager.instance.primaryFocus?.unfocus();
      _clearSearch();
      return;
    }
    if (_selectedFilter != VineFilter.all) {
      _onFilterSelected(VineFilter.all);
      return;
    }
    if (WebBackGuard.isActive) {
      // PWA : le navigateur fera quitter au second retour dans les 2 s.
      WebBackGuard.holdForExit(const Duration(seconds: 2));
    } else {
      final now = DateTime.now();
      final last = _lastBackPress;
      if (last != null && now.difference(last) < const Duration(seconds: 2)) {
        SystemNavigator.pop();
        return;
      }
      _lastBackPress = now;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(
        content: Text('Appuyez à nouveau sur retour pour quitter'),
        duration: Duration(seconds: 2),
      ));
  }

  void _updateItemsStream({bool reset = false}) {
    _feed?.suspend();
    _feed = null;
    if (reset) {
      unawaited(_feeds.clear());
    }
    _feed = _feeds.activate(_selectedFilter, () => _itemsService.openItems(
      filterStatus: _selectedFilter.status,
      pendingOnly: _selectedFilter == VineFilter.pendingReview,
      aiReviewReadyOnly: _selectedFilter == VineFilter.aiReviewReady,
      pageSize: _currentLimit,
      disposition: _selectedFilter == VineFilter.sold
          ? ProductDisposition.sold
          : _selectedFilter == VineFilter.donated
          ? ProductDisposition.donated
          : null,
    ));
    final activeFeed = _feed!;
    String? previousSignature;
    _itemsStream = _feed!.stream.map((items) {
      // Les pages ajoutées ne changent pas les compteurs du foyer.
      final signature = items
          .take(_currentLimit)
          .map((item) => '${item.id}:${item.status.name}')
          .join('|');
      if (identical(_feed, activeFeed) &&
          previousSignature != null && signature != previousSignature) {
        _countsTimer?.cancel();
        _countsTimer = Timer(const Duration(seconds: 2), _loadCounts);
      }
      previousSignature = signature;
      return items;
    });
  }

  Future<void> _loadCounts() async {
    if (_countsLoading) return;
    _countsLoading = true;
    try {
      final counts = await _itemsService.getStatusCounts();
      if (mounted) {
        setState(() {
          _statusCounts = counts.counts;
          _aiReviewReadyCount = counts.aiReviewReady;
          _countsError = null;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _countsError =
              'Compteurs indisponibles. Actualisez pour réessayer.',
        );
      }
    } finally {
      _countsLoading = false;
    }
  }

  void _onFilterSelected(VineFilter filter) {
    if (_selectedFilter == filter) return;
    setState(() {
      _selectedFilter = filter;
      _selectedItemId = null;
      _updateItemsStream();
    });
  }

  int get _mobileNavigationIndex => switch (_selectedFilter) {
    VineFilter.all => 0,
    VineFilter.pendingReview => 1,
    VineFilter.validated => 2,
    _ => 3,
  };

  void _showMobileFilters() {
    const filters = <(VineFilter, String, IconData)>[
      (VineFilter.aiReviewReady, 'Avis IA prêts', Icons.auto_awesome_rounded),
      (VineFilter.ordered, 'Commandé', Icons.shopping_bag_outlined),
      (VineFilter.received, 'Reçu', Icons.inventory_2_outlined),
      (VineFilter.testing, 'En test', Icons.science_outlined),
      (VineFilter.reviewed, 'Avis rédigé', Icons.edit_note_rounded),
      (VineFilter.sold, 'Vendu', Icons.sell_outlined),
      (VineFilter.donated, 'Donné', Icons.card_giftcard_outlined),
    ];
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      backgroundColor: const Color(0xFF1E293B),
      builder: (sheetContext) => SafeArea(
        child: SizedBox(
          height: math.min(MediaQuery.sizeOf(sheetContext).height * 0.7, 520),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Text(
                  'Filtrer les articles',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                ),
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: filters.length,
                  itemBuilder: (context, index) {
                    final (filter, label, icon) = filters[index];
                    return ListTile(
                      leading: Icon(icon, color: const Color(0xFF34D399)),
                      title: Text(label),
                      trailing: _selectedFilter == filter
                          ? const Icon(
                              Icons.check_rounded,
                              color: Color(0xFF34D399),
                            )
                          : null,
                      onTap: () {
                        Navigator.of(sheetContext).pop();
                        _onFilterSelected(filter);
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMobileNavigation() => NavigationBar(
    selectedIndex: _mobileNavigationIndex,
    backgroundColor: const Color(0xFF0F172A),
    indicatorColor: const Color(0xFF10B981).withValues(alpha: 0.22),
    onDestinationSelected: (index) {
      if (index == 3) {
        _showMobileFilters();
      } else {
        _onFilterSelected(
          [
            VineFilter.all,
            VineFilter.pendingReview,
            VineFilter.validated,
          ][index],
        );
      }
    },
    destinations: const [
      NavigationDestination(
        icon: Icon(Icons.inventory_2_outlined),
        selectedIcon: Icon(Icons.inventory_2_rounded),
        label: 'Articles',
      ),
      NavigationDestination(
        icon: Icon(Icons.rate_review_outlined),
        selectedIcon: Icon(Icons.rate_review_rounded),
        label: 'À faire',
      ),
      NavigationDestination(
        icon: Icon(Icons.verified_outlined),
        selectedIcon: Icon(Icons.verified_rounded),
        label: 'Validés',
      ),
      NavigationDestination(icon: Icon(Icons.tune_rounded), label: 'Filtres'),
    ],
  );

  void _onLimitChanged(int newLimit) {
    if (_currentLimit == newLimit) return;
    setState(() {
      _currentLimit = newLimit;
      _updateItemsStream(reset: true);
    });
  }

  Future<void> _loadMoreItems([int count = 150]) async {
    if (_loadingPages || _feed == null) return;
    setState(() => _loadingPages = true);
    try {
      await _feed!.loadMore();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Chargement interrompu. Réessayez.')),
        );
      }
    } finally {
      if (mounted) setState(() => _loadingPages = false);
    }
  }

  Future<void> _loadAllItems() async {
    if (_loadingPages || _feed == null) return;
    setState(() => _loadingPages = true);
    try {
      await _feed!.loadAll(maxPages: 100);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Chargement interrompu. Les pages déjà reçues sont conservées.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _loadingPages = false);
    }
  }

  Future<void> _loadHousehold() async {
    final household = await _itemsService.getHousehold();
    if (mounted) setState(() => _household = household);
  }

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SettingsScreen(
          user: widget.user,
          auth: widget.auth,
          household: _household,
          onHouseholdUpdated: (updated) {
            if (mounted) setState(() => _household = updated);
          },
        ),
      ),
    );
  }

  List<VineItem> _filterItems(List<VineItem> items) {
    return items.where((item) {
      final matchesSearch =
          _searchQuery.isEmpty ||
          item.title.toLowerCase().contains(_searchQuery.toLowerCase()) ||
          item.asin.toLowerCase().contains(_searchQuery.toLowerCase());

      final bool matchesFilter;
      switch (_selectedFilter) {
        case VineFilter.all:
          matchesFilter = true;
          break;
        case VineFilter.pendingReview:
          // "Avis à faire" : articles sans avis envoyé, comme la liste Amazon pending_review
          matchesFilter = item.status.awaitsReview;
          break;
        case VineFilter.aiReviewReady:
          matchesFilter = item.isAiReviewReadyToPost;
          break;
        case VineFilter.ordered:
          matchesFilter = item.status == VineStatus.ordered;
          break;
        case VineFilter.received:
          matchesFilter = item.status == VineStatus.received;
          break;
        case VineFilter.testing:
          matchesFilter = item.status == VineStatus.testing;
          break;
        case VineFilter.reviewed:
          matchesFilter = item.status == VineStatus.reviewed;
          break;
        case VineFilter.validated:
          matchesFilter = item.status == VineStatus.validated;
          break;
        case VineFilter.sold:
          matchesFilter = item.isSold;
          break;
        case VineFilter.donated:
          matchesFilter = item.isDonated;
          break;
      }

      return matchesSearch && matchesFilter;
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final nativeAndroidPhone =
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android &&
        MediaQuery.sizeOf(context).width < 600;
    // Sans ce PopScope, le retour du téléphone sur l'écran principal appelle
    // SystemNavigator.pop : la PWA se ferme au lieu de revenir en arrière.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _handleBack();
      },
      child: Scaffold(
      backgroundColor: const Color(0xFF0B1120),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0F172A),
        elevation: 0,
        title: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: Image.asset(
                'assets/images/logo_icon.png',
                width: 28,
                height: 28,
                fit: BoxFit.contain,
              ),
            ),
            const SizedBox(width: 10),
            const Flexible(
              child: Text(
                'VineNote',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 18,
                ),
              ),
            ),
          ],
        ),
        actions: [
          // Badge Statut Vine (Or / Argent) si synchronisé
          if (MediaQuery.sizeOf(context).width >= 600 &&
              _household?.accountStats != null &&
              _household!.accountStats!.tier != 'Inconnu') ...[
            InkWell(
              onTap: () =>
                  _showVineAccountDialog(context, _household!.accountStats!),
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: _household!.accountStats!.isGold
                      ? const Color(0xFFF59E0B).withValues(alpha: 0.18)
                      : const Color(0xFF94A3B8).withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: _household!.accountStats!.isGold
                        ? const Color(0xFFF59E0B).withValues(alpha: 0.5)
                        : const Color(0xFF94A3B8).withValues(alpha: 0.5),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.workspace_premium_rounded,
                      size: 16,
                      color: _household!.accountStats!.isGold ? const Color(0xFFFBBF24) : const Color(0xFFCBD5E1),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      _household!.accountStats!.tier.toUpperCase(),
                      style: TextStyle(
                        color: _household!.accountStats!.isGold
                            ? const Color(0xFFFCD34D)
                            : const Color(0xFFE2E8F0),
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                    if (_household!.accountStats!.daysRemaining != null) ...[
                      const SizedBox(width: 5),
                      Text(
                        "• ${_household!.accountStats!.daysRemaining}j",
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),
          ],

          // Actualiser compteurs et données
          IconButton(
            icon: _isRefreshing
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Color(0xFF10B981),
                    ),
                  )
                : const Icon(
                    Icons.refresh_rounded,
                    color: Colors.white70,
                    size: 20,
                  ),
            tooltip: "Actualiser les commandes et compteurs",
            onPressed: _isRefreshing ? null : _refreshData,
          ),
          const SizedBox(width: 4),

          // Paramètres du compte et du foyer
          if (MediaQuery.sizeOf(context).width < 500)
            IconButton(
              onPressed: _openSettings,
              tooltip: 'Paramètres',
              icon: const Icon(
                Icons.settings_rounded,
                color: Color(0xFF10B981),
              ),
            )
          else
            TextButton.icon(
              onPressed: _openSettings,
              icon: const Icon(
                Icons.settings_rounded,
                color: Color(0xFF10B981),
                size: 18,
              ),
              label: Text(
                'Paramètres',
                style: const TextStyle(
                  color: Color(0xFF10B981),
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
              style: TextButton.styleFrom(
                backgroundColor: const Color(0xFF1E293B),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
          const SizedBox(width: 8),

          const SizedBox(width: 8),
        ],
      ),
      bottomNavigationBar: _countsError == null && !nativeAndroidPhone
          ? null
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_countsError != null)
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text(
                      _countsError!,
                      style: const TextStyle(color: Colors.amber),
                    ),
                  ),
                if (nativeAndroidPhone) _buildMobileNavigation(),
              ],
            ),
      body: StreamBuilder<List<VineItem>>(
        stream: _itemsStream,
        initialData: _feed?.currentItems,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting &&
              !snapshot.hasData) {
            return const Center(
              child: CircularProgressIndicator(color: Color(0xFF10B981)),
            );
          }

          if (snapshot.hasError) {
            return Center(
              child: TextButton(
                onPressed: _refreshData,
                child: const Text('Chargement impossible. Réessayer'),
              ),
            );
          }
          final allItems = snapshot.data ?? [];
          final filteredItems = _filterItems(allItems);

          // Si aucun article sélectionné sur desktop, on sélectionne le premier par défaut
          if (_selectedItemId == null && filteredItems.isNotEmpty) {
            _selectedItemId = filteredItems.first.id;
          }

          VineItem? selectedItem;
          if (_selectedItemId != null) {
            try {
              selectedItem = allItems.firstWhere(
                (it) => it.id == _selectedItemId,
              );
            } catch (_) {
              selectedItem = filteredItems.isNotEmpty
                  ? filteredItems.first
                  : null;
            }
          }

          return LayoutBuilder(
            builder: (context, constraints) {
              final isDesktop = constraints.maxWidth >= 840;

              if (isDesktop) {
                // DESKTOP & WEB PWA (2 COLONNES)
                return Row(
                  children: [
                    // Colonne Gauche : Liste & Filtres (Largeur fixe 380px)
                    Container(
                      width: 380,
                      decoration: const BoxDecoration(
                        color: Color(0xFF0F172A),
                        border: Border(
                          right: BorderSide(color: Color(0xFF1E293B)),
                        ),
                      ),
                      child: Column(
                        children: [
                          _buildFilterHeader(allItems),
                          Expanded(
                            child: _buildItemsListView(
                              filteredItems,
                              isDesktop: true,
                            ),
                          ),
                        ],
                      ),
                    ),

                    // Panneau Droit : Détail, Édition & Photos
                    Expanded(
                      child: selectedItem != null
                          ? LiveItemDetailPanel(
                              key: ValueKey(selectedItem.id),
                              item: selectedItem,
                            )
                          : const Center(
                              child: Text(
                                "Sélectionnez un article pour afficher les détails",
                                style: TextStyle(color: Colors.white38),
                              ),
                            ),
                    ),
                  ],
                );
              } else {
                // MOBILE (Android & PWA Mobile - PILE UNIQUE)
                return Column(
                  children: [
                    _buildFilterHeader(allItems),
                    Expanded(
                      child: nativeAndroidPhone
                          ? RefreshIndicator(
                              onRefresh: _refreshData,
                              color: const Color(0xFF10B981),
                              child: _buildItemsListView(
                                filteredItems,
                                isDesktop: false,
                              ),
                            )
                          : _buildItemsListView(
                              filteredItems,
                              isDesktop: false,
                            ),
                    ),
                  ],
                );
              }
            },
          );
        },
      ),
    ),
    );
  }

  String _getMonthNameShort(int month) {
    const months = [
      'Janv.',
      'Févr.',
      'Mars',
      'Avr.',
      'Mai',
      'Juin',
      'Juil.',
      'Août',
      'Sept.',
      'Oct.',
      'Nov.',
      'Déc.',
    ];
    if (month >= 1 && month <= 12) return months[month - 1];
    return '';
  }

  String _getMonthName(int month) {
    const months = [
      'Janvier',
      'Février',
      'Mars',
      'Avril',
      'Mai',
      'Juin',
      'Juillet',
      'Août',
      'Septembre',
      'Octobre',
      'Novembre',
      'Décembre',
    ];
    if (month >= 1 && month <= 12) return months[month - 1];
    return '';
  }

  Widget _buildFilterHeader(List<VineItem> allItems) {
    final now = DateTime.now();
    final currentYear = now.year;
    final currentMonth = now.month;

    double allTimeValue = 0.0;
    double yearValue = 0.0;
    double monthValue = 0.0;
    int fallbackValidated = 0;
    int fallbackReceived = 0;
    int fallbackTesting = 0;
    int fallbackReviewed = 0;
    int fallbackOrdered = 0;
    int soldCount = 0;
    int donatedCount = 0;

    final hasValidatedCount = _statusCounts.containsKey(VineStatus.validated);
    final hasReceivedCount = _statusCounts.containsKey(VineStatus.received);
    final hasTestingCount = _statusCounts.containsKey(VineStatus.testing);
    final hasReviewedCount = _statusCounts.containsKey(VineStatus.reviewed);
    final hasOrderedCount = _statusCounts.containsKey(VineStatus.ordered);

    for (int i = 0; i < allItems.length; i++) {
      final it = allItems[i];
      final price = it.numericPrice;
      allTimeValue += price;

      final itemYear = it.orderDate.year;
      if (itemYear == currentYear) {
        yearValue += price;
        if (it.orderDate.month == currentMonth) {
          monthValue += price;
        }
      }

      if (it.isSold) soldCount++;
      if (it.isDonated) donatedCount++;

      if (!hasValidatedCount && it.status == VineStatus.validated) fallbackValidated++;
      if (!hasReceivedCount && it.status == VineStatus.received) fallbackReceived++;
      if (!hasTestingCount && it.status == VineStatus.testing) fallbackTesting++;
      if (!hasReviewedCount && it.status == VineStatus.reviewed) fallbackReviewed++;
      if (!hasOrderedCount && it.status == VineStatus.ordered) fallbackOrdered++;
    }

    final totalCount = _statusCounts[null] ?? allItems.length;
    final validatedCount = _statusCounts[VineStatus.validated] ?? fallbackValidated;
    final notValidatedCount = (totalCount - validatedCount).clamp(0, totalCount);

    final receivedCount = _statusCounts[VineStatus.received] ?? fallbackReceived;
    final testingCount = _statusCounts[VineStatus.testing] ?? fallbackTesting;
    final reviewedCount = _statusCounts[VineStatus.reviewed] ?? fallbackReviewed;
    // Reçu + En test : le même total que la liste Amazon « avis à rédiger ».
    final pendingCount = receivedCount + testingCount;
    final orderedCount = _statusCounts[VineStatus.ordered] ?? fallbackOrdered;
    final effectiveOrderedCount = math.max(
      orderedCount,
      (notValidatedCount - receivedCount - testingCount - reviewedCount).clamp(
        0,
        totalCount,
      ),
    );
    final isPartial = _currentLimit > 0 && totalCount > allItems.length;

    final String periodLabel;
    final double displayValue;
    switch (_selectedPricePeriod) {
      case PricePeriod.month:
        periodLabel = "MOIS (${_getMonthNameShort(now.month)})";
        displayValue = monthValue;
        break;
      case PricePeriod.year:
        periodLabel = "ANNÉE ${now.year}";
        displayValue = yearValue;
        break;
      case PricePeriod.allTime:
        periodLabel = isPartial
            ? "VALEUR (${allItems.length}/$totalCount)"
            : "VALEUR TOTALE";
        displayValue = allTimeValue;
        break;
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
      decoration: const BoxDecoration(
        color: Color(0xFF0F172A),
        border: Border(bottom: BorderSide(color: Color(0xFF1E293B))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Champ de recherche & Valeur Totale interactive. Les badges passent
          // sous le champ quand la colonne est étroite : sinon le champ est
          // écrasé jusqu'à ne plus montrer que ses icônes.
          LayoutBuilder(
            builder: (context, constraints) => Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: constraints.maxWidth >= 640
                    ? constraints.maxWidth - 320
                    : constraints.maxWidth,
                child: TextField(
                  controller: _searchController,
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                  decoration: InputDecoration(
                    hintText: "Rechercher dans les pages chargées...",
                    hintStyle: const TextStyle(
                      color: Colors.white38,
                      fontSize: 12,
                    ),
                    prefixIcon: const Icon(
                      Icons.search_rounded,
                      size: 18,
                      color: Colors.white38,
                    ),
                    suffixIcon: _searchQuery.isNotEmpty
                        ? IconButton(
                            icon: const Icon(
                              Icons.clear_rounded,
                              size: 16,
                              color: Colors.white38,
                            ),
                            onPressed: _clearSearch,
                          )
                        : null,
                    filled: true,
                    fillColor: const Color(0xFF1E293B),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      vertical: 8,
                      horizontal: 12,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide.none,
                    ),
                  ),
                  onChanged: _onSearchChanged,
                ),
              ),
              if (allTimeValue > 0) ...[
                Tooltip(
                  message: isPartial
                      ? "Calculé sur les ${allItems.length} commandes chargées sur $totalCount.\nCliquer pour changer : Total / Année / Mois\nClic long pour statistiques détaillées"
                      : "Cliquer pour changer : Total / Année / Mois\nClic long pour statistiques détaillées",
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      onTap: () {
                        setState(
                          () =>
                              _selectedPricePeriod = _selectedPricePeriod.next,
                        );
                      },
                      onLongPress: () => _showStatsDialog(allItems),
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF10B981)
                              .withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: const Color(0xFF10B981)
                                .withValues(alpha: 0.3),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      periodLabel,
                                      style: const TextStyle(
                                        color: Color(0xFF10B981),
                                        fontSize: 9,
                                        fontWeight: FontWeight.bold,
                                        letterSpacing: 0.5,
                                      ),
                                    ),
                                    const SizedBox(width: 3),
                                    const Icon(
                                      Icons.sync_alt_rounded,
                                      size: 9,
                                      color: Color(0xFF10B981),
                                    ),
                                  ],
                                ),
                                Text(
                                  '${_currencyFormat.format(displayValue)} (chargé)',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(width: 6),
                            IconButton(
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(
                                minWidth: 20,
                                minHeight: 20,
                              ),
                              icon: const Icon(
                                Icons.insights_rounded,
                                size: 16,
                                color: Color(0xFF38BDF8),
                              ),
                              tooltip: "Voir les statistiques détaillées",
                              onPressed: () => _showStatsDialog(allItems),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
              // Badge Statut Vine dans la barre d'outils
              if (_household?.accountStats != null &&
                  _household!.accountStats!.tier != 'Inconnu') ...[
                Tooltip(
                  message:
                      "Statut Vine : ${_household!.accountStats!.tier}\n${_household!.accountStats!.evaluationPeriod}\nCliquer pour voir le détail de votre compte",
                  child: InkWell(
                    onTap: () => _showVineAccountDialog(
                      context,
                      _household!.accountStats!,
                    ),
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: _household!.accountStats!.isGold
                            ? const Color(0xFFF59E0B).withValues(alpha: 0.15)
                            : const Color(0xFF94A3B8).withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: _household!.accountStats!.isGold
                              ? const Color(0xFFF59E0B).withValues(alpha: 0.4)
                              : const Color(0xFF94A3B8).withValues(alpha: 0.4),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.workspace_premium_rounded,
                            size: 16,
                            color: _household!.accountStats!.isGold ? const Color(0xFFFBBF24) : const Color(0xFFCBD5E1),
                          ),
                          const SizedBox(width: 5),
                          Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                "STATUT ${_household!.accountStats!.tier.toUpperCase()}",
                                style: TextStyle(
                                  color: _household!.accountStats!.isGold
                                      ? const Color(0xFFFCD34D)
                                      : const Color(0xFFCBD5E1),
                                  fontSize: 9,
                                  fontWeight: FontWeight.bold,
                                  letterSpacing: 0.5,
                                ),
                              ),
                              Text(
                                _household!.accountStats!.daysRemaining != null
                                    ? "${_household!.accountStats!.daysRemaining}j restants"
                                    : "Période active",
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
          ),
          const SizedBox(height: 10),

          // Filtres par statut horizontaux & Sélecteur de Limite
          if (kIsWeb ||
              defaultTargetPlatform != TargetPlatform.android ||
              MediaQuery.sizeOf(context).width >= 600)
            // Sur PC la souris ne fait pas défiler une ligne horizontale :
            // les filtres passent à la ligne. Sur téléphone, on garde le
            // défilement au doigt pour économiser la hauteur.
            _filterStrip(
              wrap: MediaQuery.sizeOf(context).width >= 600,
              children: [
                  _buildFilterChip(VineFilter.all, "Tous ($totalCount)"),
                  _buildFilterChip(
                    VineFilter.pendingReview,
                    "Avis à faire ($pendingCount)",
                    isHighlight: true,
                    icon: Icons.edit_note_rounded,
                  ),
                  _buildFilterChip(
                    VineFilter.aiReviewReady,
                    "Avis IA prêts ($_aiReviewReadyCount)",
                    icon: Icons.auto_awesome_rounded,
                    customColor: const Color(0xFF8B5CF6),
                  ),
                  _buildFilterChip(
                    VineFilter.ordered,
                    "Commandé ($effectiveOrderedCount)",
                  ),
                  _buildFilterChip(
                    VineFilter.received,
                    "Reçu ($receivedCount)",
                  ),
                  _buildFilterChip(
                    VineFilter.testing,
                    "En test ($testingCount)",
                  ),
                  _buildFilterChip(
                    VineFilter.reviewed,
                    "Avis rédigé ($reviewedCount)",
                  ),
                  _buildFilterChip(
                    VineFilter.validated,
                    "Validé ($validatedCount)",
                    icon: Icons.check_rounded,
                  ),
                  _buildFilterChip(
                    VineFilter.sold,
                    "Vendu ($soldCount chargés)",
                    icon: Icons.sell_rounded,
                    customColor: const Color(0xFF8B5CF6),
                  ),
                  _buildFilterChip(
                    VineFilter.donated,
                    "Donné ($donatedCount chargés)",
                    icon: Icons.card_giftcard_rounded,
                    customColor: const Color(0xFFEC4899),
                  ),
                  _buildLimitSelector(),
              ],
            ),
        ],
      ),
    );
  }

  void _showVineAccountDialog(BuildContext context, VineAccountStats stats) {
    showDialog(
      context: context,
      builder: (context) {
        final progressReviews =
            (stats.totalReviews /
                    (stats.reviewsTarget > 0 ? stats.reviewsTarget : 80))
                .clamp(0.0, 1.0);
        final ratioNumber =
            double.tryParse(stats.reviewRatio.replaceAll('%', '').trim()) ??
            0.0;
        final progressRatio = (ratioNumber / 90.0).clamp(0.0, 1.0);

        return Dialog(
          backgroundColor: const Color(0xFF0F172A),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(
              color: stats.isGold
                  ? const Color(0xFFF59E0B).withValues(alpha: 0.5)
                  : const Color(0xFF334155),
              width: 1.5,
            ),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // En-tête
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: stats.isGold
                                  ? const Color(0xFFF59E0B)
                                        .withValues(alpha: 0.2)
                                  : const Color(0xFF94A3B8)
                                        .withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Icon(
                              Icons.workspace_premium_rounded,
                              size: 26,
                              color: stats.isGold ? const Color(0xFFFBBF24) : const Color(0xFFCBD5E1),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                "Statut Vine : ${stats.tier.toUpperCase()}",
                                style: TextStyle(
                                  color: stats.isGold
                                      ? const Color(0xFFFCD34D)
                                      : Colors.white,
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              if (stats.sinceDate.isNotEmpty)
                                Text(
                                  "Membre depuis : ${stats.sinceDate}",
                                  style: const TextStyle(
                                    color: Colors.white54,
                                    fontSize: 11,
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                      IconButton(
                        icon: const Icon(
                          Icons.close,
                          color: Colors.white60,
                          size: 20,
                        ),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),

                  // Période d'évaluation
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1E293B),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: const Color(0xFF334155)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Row(
                          children: [
                            Icon(
                              Icons.event_repeat_rounded,
                              size: 16,
                              color: Color(0xFF38BDF8),
                            ),
                            SizedBox(width: 8),
                            Text(
                              "Période d'évaluation en cours",
                              style: TextStyle(
                                color: Color(0xFF38BDF8),
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          stats.evaluationPeriod,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (stats.daysRemaining != null) ...[
                          const SizedBox(height: 4),
                          IconText(
                            Icons.hourglass_bottom_rounded,
                            "Il vous reste ${stats.daysRemaining} jours pour valider vos objectifs.",
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Objectifs Gold (Progression)
                  const Text(
                    "OBJECTIFS STATUT GOLD",
                    style: TextStyle(
                      color: Colors.white54,
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 0.5,
                    ),
                  ),
                  const SizedBox(height: 10),

                  // Barre 1 : Commentaires rédigés
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0B1120),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFF1E293B)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text(
                              "Avis rédigés sur la période",
                              style: TextStyle(
                                color: Colors.white70,
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            Text(
                              "${stats.totalReviews} / ${stats.reviewsTarget}",
                              style: const TextStyle(
                                color: Color(0xFF10B981),
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: LinearProgressIndicator(
                            value: progressReviews,
                            backgroundColor: const Color(0xFF1E293B),
                            valueColor: AlwaysStoppedAnimation<Color>(
                              progressReviews >= 1.0
                                  ? const Color(0xFF10B981)
                                  : const Color(0xFFF59E0B),
                            ),
                            minHeight: 7,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          "Objectif : au moins ${stats.reviewsTarget} avis pour conserver le statut Gold.",
                          style: const TextStyle(
                            color: Colors.white38,
                            fontSize: 10,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),

                  // Barre 2 : Ratio commentaire / commande
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0B1120),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFF1E293B)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text(
                              "Ratio avis / commandes",
                              style: TextStyle(
                                color: Colors.white70,
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            Text(
                              "${stats.reviewRatio} (Obj. ${stats.reviewRatioTarget})",
                              style: TextStyle(
                                color: ratioNumber >= 90
                                    ? const Color(0xFF10B981)
                                    : const Color(0xFFF59E0B),
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: LinearProgressIndicator(
                            value: progressRatio,
                            backgroundColor: const Color(0xFF1E293B),
                            valueColor: AlwaysStoppedAnimation<Color>(
                              ratioNumber >= 90
                                  ? const Color(0xFF10B981)
                                  : const Color(0xFFF59E0B),
                            ),
                            minHeight: 7,
                          ),
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          "Objectif : maintenir un taux d'au moins 90% d'avis rédigés.",
                          style: TextStyle(color: Colors.white38, fontSize: 10),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Grille 2x2 Métriques supplémentaires
                  Row(
                    children: [
                      // Score perspicacité
                      Expanded(
                        child: Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1E293B),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                "Score perspicacité",
                                style: TextStyle(
                                  color: Colors.white54,
                                  fontSize: 10,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                stats.insightScore.isNotEmpty
                                    ? stats.insightScore
                                    : "Non évalué",
                                style: const TextStyle(
                                  color: Color(0xFF34D399),
                                  fontSize: 13,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),

                      // Avis avec médias
                      Expanded(
                        child: Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1E293B),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                "Avis avec médias",
                                style: TextStyle(
                                  color: Colors.white54,
                                  fontSize: 10,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                stats.mediaPercentage.isNotEmpty
                                    ? stats.mediaPercentage
                                    : "0%",
                                style: const TextStyle(
                                  color: Color(0xFF38BDF8),
                                  fontSize: 13,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (stats.taxAmount.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1E293B),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Row(
                            children: [
                              const Icon(
                                Icons.receipt_long_rounded,
                                size: 16,
                                color: Colors.white60,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                "Valeur imposable ${stats.taxYear} :",
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                          Text(
                            stats.taxAmount,
                            style: const TextStyle(
                              color: Colors.amberAccent,
                              fontSize: 13,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  const Center(
                    child: IconText(
                      Icons.lightbulb_outline_rounded,
                      "Données synchronisées automatiquement lors de vos visites sur /vine/account",
                      style: TextStyle(color: Colors.white38, fontSize: 11),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  void _showStatsDialog(List<VineItem> allItems) {
    if (MediaQuery.sizeOf(context).width < 600) {
      _showMobileStatsDialog(allItems);
      return;
    }
    final currencyFormat = NumberFormat.currency(
      locale: 'fr_FR',
      symbol: '€',
      decimalDigits: 2,
    );
    final now = DateTime.now();

    final allTimeValue = allItems.fold<double>(
      0.0,
      (sum, it) => sum + it.numericPrice,
    );
    final allTimeCount = allItems.length;
    final allTimeAvg = allTimeCount > 0 ? (allTimeValue / allTimeCount) : 0.0;

    final yearItems = allItems
        .where((it) => it.orderDate.year == now.year)
        .toList();
    final yearValue = yearItems.fold<double>(
      0.0,
      (sum, it) => sum + it.numericPrice,
    );
    final yearCount = yearItems.length;
    final yearAvg = yearCount > 0 ? (yearValue / yearCount) : 0.0;

    final monthItems = allItems
        .where(
          (it) =>
              it.orderDate.year == now.year && it.orderDate.month == now.month,
        )
        .toList();
    final monthValue = monthItems.fold<double>(
      0.0,
      (sum, it) => sum + it.numericPrice,
    );
    final monthCount = monthItems.length;
    final monthAvg = monthCount > 0 ? (monthValue / monthCount) : 0.0;

    // Statistiques de revente et de dons
    final soldItems = allItems.where((it) => it.isSold).toList();
    final totalResaleValue = soldItems.fold<double>(
      0.0,
      (sum, it) => sum + (it.resalePrice ?? 0.0),
    );
    final donatedItems = allItems.where((it) => it.isDonated).toList();

    // Regroupement par mois pour l'historique
    final Map<String, List<VineItem>> monthlyGroups = {};
    final Map<String, List<VineItem>> yearlyGroups = {};
    for (final it in allItems) {
      final mKey =
          "${it.orderDate.year}-${it.orderDate.month.toString().padLeft(2, '0')}";
      monthlyGroups.putIfAbsent(mKey, () => []).add(it);

      final yKey = "${it.orderDate.year}";
      yearlyGroups.putIfAbsent(yKey, () => []).add(it);
    }
    final sortedMonths = monthlyGroups.keys.toList()
      ..sort((a, b) => b.compareTo(a));
    final sortedYears = yearlyGroups.keys.toList()
      ..sort((a, b) => b.compareTo(a));

    bool showByYear = false;

    showDialog(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return Dialog(
              backgroundColor: const Color(0xFF0F172A),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: const BorderSide(color: Color(0xFF1E293B)),
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: 540,
                  maxHeight: 620,
                ),
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // En-tête dialog
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF10B981)
                                      .withValues(alpha: 0.15),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: const Icon(
                                  Icons.insights_rounded,
                                  color: Color(0xFF10B981),
                                  size: 22,
                                ),
                              ),
                              const SizedBox(width: 12),
                              const Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    "Valeur des commandes Vine",
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 16,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  Text(
                                    "Juste valeur marchande (ETV)",
                                    style: TextStyle(
                                      color: Colors.white54,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                          IconButton(
                            icon: const Icon(
                              Icons.close_rounded,
                              color: Colors.white54,
                            ),
                            onPressed: () => Navigator.of(context).pop(),
                          ),
                        ],
                      ),
                      if ((_feed?.hasMore ?? false) ||
                          _selectedFilter != VineFilter.all) ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF59E0B)
                                .withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: const Color(0xFFF59E0B)
                                  .withValues(alpha: 0.3),
                            ),
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.info_outline_rounded,
                                color: Color(0xFFF59E0B),
                                size: 16,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  "Statistiques sur ${allItems.length} commandes du filtre actuel. Les autres pages et catégories sont exclues.",
                                  style: const TextStyle(
                                    color: Color(0xFFFCD34D),
                                    fontSize: 11,
                                  ),
                                ),
                              ),
                              TextButton(
                                style: TextButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 4,
                                  ),
                                  minimumSize: Size.zero,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                ),
                                onPressed: () {
                                  Navigator.of(context).pop();
                                  _loadAllItems();
                                },
                                child: const Text(
                                  "Tout charger",
                                  style: TextStyle(
                                    color: Color(0xFF10B981),
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),

                      // 3 Cartes de synthèse (Mois / Année / Total)
                      Row(
                        children: [
                          Expanded(
                            child: _buildStatSummaryCard(
                              icon: Icons.date_range_rounded,
                              title: "Ce mois-ci",
                              subtitle: _getMonthName(now.month),
                              amount: currencyFormat.format(monthValue),
                              itemsCount: monthCount,
                              avg: currencyFormat.format(monthAvg),
                              color: const Color(0xFF38BDF8),
                              isSelected:
                                  _selectedPricePeriod == PricePeriod.month,
                              onTap: () {
                                setState(
                                  () =>
                                      _selectedPricePeriod = PricePeriod.month,
                                );
                                Navigator.of(context).pop();
                              },
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _buildStatSummaryCard(
                              icon: Icons.calendar_today_rounded,
                              title: "Cette année",
                              subtitle: "${now.year}",
                              amount: currencyFormat.format(yearValue),
                              itemsCount: yearCount,
                              avg: currencyFormat.format(yearAvg),
                              color: const Color(0xFF818CF8),
                              isSelected:
                                  _selectedPricePeriod == PricePeriod.year,
                              onTap: () {
                                setState(
                                  () => _selectedPricePeriod = PricePeriod.year,
                                );
                                Navigator.of(context).pop();
                              },
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _buildStatSummaryCard(
                              icon: Icons.all_inclusive_rounded,
                              title: "Total cumulé",
                              subtitle: "Depuis le début",
                              amount: currencyFormat.format(allTimeValue),
                              itemsCount: allTimeCount,
                              avg: currencyFormat.format(allTimeAvg),
                              color: const Color(0xFF10B981),
                              isSelected:
                                  _selectedPricePeriod == PricePeriod.allTime,
                              onTap: () {
                                setState(
                                  () => _selectedPricePeriod =
                                      PricePeriod.allTime,
                                );
                                Navigator.of(context).pop();
                              },
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),

                      // Bilan Reventes & Dons
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1E293B),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: const Color(0xFF334155)),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Row(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.all(6),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF8B5CF6)
                                          .withValues(alpha: 0.15),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: const Icon(
                                      Icons.sell_rounded,
                                      size: 16,
                                      color: Color(0xFFA78BFA),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      const Text(
                                        "Total Reventes",
                                        style: TextStyle(
                                          color: Colors.white60,
                                          fontSize: 10,
                                        ),
                                      ),
                                      Text(
                                        currencyFormat.format(totalResaleValue),
                                        style: const TextStyle(
                                          color: Color(0xFFA78BFA),
                                          fontSize: 13,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      Text(
                                        "${soldItems.length} article${soldItems.length > 1 ? 's' : ''} vendu${soldItems.length > 1 ? 's' : ''}",
                                        style: const TextStyle(
                                          color: Colors.white38,
                                          fontSize: 10,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            Container(
                              width: 1,
                              height: 36,
                              color: const Color(0xFF334155),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Row(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.all(6),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFEC4899)
                                          .withValues(alpha: 0.15),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: const Icon(
                                      Icons.card_giftcard_rounded,
                                      size: 16,
                                      color: Color(0xFFF472B6),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      const Text(
                                        "Articles Donnés",
                                        style: TextStyle(
                                          color: Colors.white60,
                                          fontSize: 10,
                                        ),
                                      ),
                                      Text(
                                        "${donatedItems.length} article${donatedItems.length > 1 ? 's' : ''}",
                                        style: const TextStyle(
                                          color: Color(0xFFF472B6),
                                          fontSize: 13,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      const Text(
                                        "Cadeaux / Dons",
                                        style: TextStyle(
                                          color: Colors.white38,
                                          fontSize: 10,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),

                      // En-tête Historique avec Sélecteur Par Mois / Par Année
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            showByYear
                                ? "Historique par années"
                                : "Historique par mois",
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 13,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          Container(
                            decoration: BoxDecoration(
                              color: const Color(0xFF1E293B),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: const Color(0xFF334155),
                              ),
                            ),
                            child: Row(
                              children: [
                                InkWell(
                                  onTap: () =>
                                      setDialogState(() => showByYear = false),
                                  borderRadius: const BorderRadius.horizontal(
                                    left: Radius.circular(7),
                                  ),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: !showByYear
                                          ? const Color(0xFF10B981)
                                          : Colors.transparent,
                                      borderRadius:
                                          const BorderRadius.horizontal(
                                            left: Radius.circular(7),
                                          ),
                                    ),
                                    child: Text(
                                      "Par mois",
                                      style: TextStyle(
                                        color: !showByYear
                                            ? Colors.black
                                            : Colors.white70,
                                        fontSize: 11,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                ),
                                InkWell(
                                  onTap: () =>
                                      setDialogState(() => showByYear = true),
                                  borderRadius: const BorderRadius.horizontal(
                                    right: Radius.circular(7),
                                  ),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: showByYear
                                          ? const Color(0xFF10B981)
                                          : Colors.transparent,
                                      borderRadius:
                                          const BorderRadius.horizontal(
                                            right: Radius.circular(7),
                                          ),
                                    ),
                                    child: Text(
                                      "Par année",
                                      style: TextStyle(
                                        color: showByYear
                                            ? Colors.black
                                            : Colors.white70,
                                        fontSize: 11,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),

                      // Liste scrollable (Mois ou Années)
                      Flexible(
                        child: Container(
                          decoration: BoxDecoration(
                            color: const Color(0xFF0B1120),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: const Color(0xFF1E293B)),
                          ),
                          child: showByYear
                              ? ListView.separated(
                                  shrinkWrap: true,
                                  itemCount: sortedYears.length,
                                  separatorBuilder: (_, _) => const Divider(
                                    color: Color(0xFF1E293B),
                                    height: 1,
                                  ),
                                  itemBuilder: (context, idx) {
                                    final year = sortedYears[idx];
                                    final items = yearlyGroups[year]!;
                                    final sum = items.fold<double>(
                                      0.0,
                                      (s, it) => s + it.numericPrice,
                                    );

                                    return Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 12,
                                      ),
                                      child: Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.spaceBetween,
                                        children: [
                                          Row(
                                            children: [
                                              const Icon(
                                                Icons.calendar_today_rounded,
                                                size: 16,
                                                color: Color(0xFF818CF8),
                                              ),
                                              const SizedBox(width: 10),
                                              Text(
                                                "Année $year",
                                                style: const TextStyle(
                                                  color: Colors.white,
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              Text(
                                                "(${items.length} article${items.length > 1 ? 's' : ''})",
                                                style: const TextStyle(
                                                  color: Colors.white38,
                                                  fontSize: 11,
                                                ),
                                              ),
                                            ],
                                          ),
                                          Text(
                                            currencyFormat.format(sum),
                                            style: const TextStyle(
                                              color: Color(0xFF34D399),
                                              fontSize: 14,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ],
                                      ),
                                    );
                                  },
                                )
                              : ListView.separated(
                                  shrinkWrap: true,
                                  itemCount: sortedMonths.length,
                                  separatorBuilder: (_, _) => const Divider(
                                    color: Color(0xFF1E293B),
                                    height: 1,
                                  ),
                                  itemBuilder: (context, idx) {
                                    final key = sortedMonths[idx];
                                    final items = monthlyGroups[key]!;
                                    final sum = items.fold<double>(
                                      0.0,
                                      (s, it) => s + it.numericPrice,
                                    );
                                    final parts = key.split('-');
                                    final y = parts[0];
                                    final m = int.tryParse(parts[1]) ?? 1;
                                    final monthLabel = "${_getMonthName(m)} $y";

                                    return Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 10,
                                      ),
                                      child: Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.spaceBetween,
                                        children: [
                                          Row(
                                            children: [
                                              const Icon(
                                                Icons.calendar_month_outlined,
                                                size: 16,
                                                color: Colors.white38,
                                              ),
                                              const SizedBox(width: 8),
                                              Text(
                                                monthLabel,
                                                style: const TextStyle(
                                                  color: Colors.white,
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.w500,
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              Text(
                                                "(${items.length} article${items.length > 1 ? 's' : ''})",
                                                style: const TextStyle(
                                                  color: Colors.white38,
                                                  fontSize: 11,
                                                ),
                                              ),
                                            ],
                                          ),
                                          Text(
                                            currencyFormat.format(sum),
                                            style: const TextStyle(
                                              color: Color(0xFF34D399),
                                              fontSize: 13,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ],
                                      ),
                                    );
                                  },
                                ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      const Center(
                        child: IconText(
                          Icons.lightbulb_outline_rounded,
                          "Cliquez sur une carte pour l'épingler sur le tableau de bord",
                          style: TextStyle(color: Colors.white38, fontSize: 11),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _showMobileStatsDialog(List<VineItem> items) {
    final format = NumberFormat.currency(
      locale: 'fr_FR',
      symbol: '€',
      decimalDigits: 2,
    );
    final now = DateTime.now();
    final groups = <String, List<VineItem>>{};
    for (final item in items) {
      final key =
          '${item.orderDate.year}-${item.orderDate.month.toString().padLeft(2, '0')}';
      groups.putIfAbsent(key, () => []).add(item);
    }
    final months = groups.keys.toList()..sort((a, b) => b.compareTo(a));
    final sold = items.where((item) => item.isSold).toList();
    final donated = items.where((item) => item.isDonated).length;

    Widget summary(String label, List<VineItem> values, Color color) {
      final total = values.fold<double>(
        0,
        (sum, item) => sum + item.numericPrice,
      );
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.45)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: TextStyle(color: color, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 5),
            Text(
              format.format(total),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 22,
                fontWeight: FontWeight.bold,
              ),
            ),
            Text(
              '${values.length} commandes • moyenne ${format.format(values.isEmpty ? 0 : total / values.length)}',
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
          ],
        ),
      );
    }

    showDialog<void>(
      context: context,
      builder: (dialogContext) => Dialog.fullscreen(
        backgroundColor: const Color(0xFF0F172A),
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Valeur des commandes Vine',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(dialogContext).pop(),
                      icon: const Icon(
                        Icons.close_rounded,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  children: [
                    if ((_feed?.hasMore ?? false) ||
                        _selectedFilter != VineFilter.all) ...[
                      const Text(
                        'Valeurs calculées sur les commandes chargées du filtre actuel.',
                        style: TextStyle(
                          color: Color(0xFFFCD34D),
                          fontSize: 12,
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () {
                          Navigator.of(dialogContext).pop();
                          _loadAllItems();
                        },
                        icon: const Icon(Icons.download_rounded),
                        label: const Text('Charger les autres pages'),
                      ),
                      const SizedBox(height: 8),
                    ],
                    summary(
                      'Ce mois-ci',
                      items
                          .where(
                            (item) =>
                                item.orderDate.year == now.year &&
                                item.orderDate.month == now.month,
                          )
                          .toList(),
                      const Color(0xFF38BDF8),
                    ),
                    const SizedBox(height: 10),
                    summary(
                      'Cette année',
                      items
                          .where((item) => item.orderDate.year == now.year)
                          .toList(),
                      const Color(0xFF818CF8),
                    ),
                    const SizedBox(height: 10),
                    summary('Depuis le début', items, const Color(0xFF10B981)),
                    const SizedBox(height: 18),
                    Text(
                      'Reventes : ${format.format(sold.fold<double>(0, (sum, item) => sum + (item.resalePrice ?? 0)))}'
                      ' • ${sold.length} articles',
                      style: const TextStyle(color: Colors.white70),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Dons : $donated articles',
                      style: const TextStyle(color: Colors.white70),
                    ),
                    const SizedBox(height: 20),
                    const Text(
                      'Historique par mois',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    for (final key in months)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          '${_getMonthName(int.parse(key.substring(5)))} ${key.substring(0, 4)}',
                          style: const TextStyle(color: Colors.white),
                        ),
                        subtitle: Text(
                          '${groups[key]!.length} articles • '
                          '${format.format(groups[key]!.fold<double>(0, (sum, item) => sum + item.numericPrice))}',
                          style: const TextStyle(
                            color: Color(0xFF34D399),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStatSummaryCard({
    required IconData icon,
    required String title,
    required String subtitle,
    required String amount,
    required int itemsCount,
    required String avg,
    required Color color,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: isSelected
              ? color.withValues(alpha: 0.12)
              : const Color(0xFF1E293B),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected ? color : const Color(0xFF334155),
            width: isSelected ? 1.5 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Icon(icon, color: color, size: 18),
                if (isSelected)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      "Actif",
                      style: TextStyle(
                        color: color,
                        fontSize: 9,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              title,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
            ),
            Text(
              subtitle,
              style: const TextStyle(color: Colors.white38, fontSize: 10),
            ),
            const SizedBox(height: 6),
            Text(
              amount,
              style: TextStyle(
                color: color,
                fontSize: 13,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              "$itemsCount cmd\n$avg/art.",
              style: const TextStyle(
                color: Colors.white54,
                fontSize: 10,
                height: 1.2,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _filterStrip({required bool wrap, required List<Widget> children}) {
    if (wrap) {
      return Wrap(
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: children,
      );
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: children),
    );
  }

  Widget _buildFilterChip(
    VineFilter filter,
    String label, {
    bool isHighlight = false,
    IconData? icon,
    Color? customColor,
  }) {
    final isSelected = _selectedFilter == filter;
    final activeColor =
        customColor ??
        (isHighlight ? const Color(0xFFF59E0B) : const Color(0xFF10B981));
    final borderColor = isSelected
        ? activeColor
        : (customColor != null
              ? customColor.withValues(alpha: 0.4)
              : (isHighlight
                    ? const Color(0xFFF59E0B).withValues(alpha: 0.4)
                    : const Color(0xFF334155)));

    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: ChoiceChip(
        avatar: icon != null
            ? Icon(
                icon,
                size: 14,
                color: isSelected
                    ? Colors.white
                    : (customColor ??
                          (isHighlight
                              ? const Color(0xFFFCD34D)
                              : Colors.white60)),
              )
            : null,
        label: Text(label),
        selected: isSelected,
        // La coche Material recouvrait l'icône d'un rond sombre.
        showCheckmark: false,
        selectedColor: activeColor,
        backgroundColor: customColor != null
            ? customColor.withValues(alpha: 0.1)
            : (isHighlight
                  ? const Color(0xFFF59E0B).withValues(alpha: 0.1)
                  : const Color(0xFF1E293B)),
        labelStyle: TextStyle(
          color: isSelected
              ? Colors.white
              : (customColor ??
                    (isHighlight ? const Color(0xFFFCD34D) : Colors.white70)),
          fontSize: 11,
          fontWeight: (isSelected || isHighlight || customColor != null)
              ? FontWeight.bold
              : FontWeight.normal,
        ),
        side: BorderSide(
          color: borderColor,
          width: (isSelected || isHighlight || customColor != null) ? 1.0 : 0.8,
        ),
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        onSelected: (_) => _onFilterSelected(filter),
      ),
    );
  }

  Widget _buildLimitSelector() {
    return PopupMenuButton<int>(
      tooltip: "Commandes chargées par page",
      color: const Color(0xFF1E293B),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: const BorderSide(color: Color(0xFF334155)),
      ),
      onSelected: _onLimitChanged,
      itemBuilder: (context) => [
        _buildLimitMenuItem(50, "50 commandes par page (recommandé)"),
        _buildLimitMenuItem(100, "100 commandes par page"),
        _buildLimitMenuItem(150, "150 commandes par page"),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: const Color(0xFF1E293B),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0xFF334155)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.tune_rounded, size: 13, color: Color(0xFF38BDF8)),
            const SizedBox(width: 4),
            Text(
              "$_currentLimit/page",
              style: const TextStyle(
                color: Color(0xFF38BDF8),
                fontSize: 11,
                fontWeight: FontWeight.bold,
              ),
            ),
            const Icon(
              Icons.arrow_drop_down_rounded,
              size: 16,
              color: Color(0xFF38BDF8),
            ),
          ],
        ),
      ),
    );
  }

  PopupMenuItem<int> _buildLimitMenuItem(int value, String text) {
    final isSelected = _currentLimit == value;
    return PopupMenuItem<int>(
      value: value,
      child: Row(
        children: [
          Icon(
            isSelected ? Icons.check_circle_rounded : Icons.circle_outlined,
            size: 15,
            color: isSelected ? const Color(0xFF10B981) : Colors.white38,
          ),
          const SizedBox(width: 8),
          Text(
            text,
            style: TextStyle(
              color: isSelected ? const Color(0xFF10B981) : Colors.white,
              fontSize: 12,
              fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildItemsListView(List<VineItem> items, {required bool isDesktop}) {
    final totalCount = _statusCounts[null] ?? items.length;
    final int totalForFilter;
    switch (_selectedFilter) {
      case VineFilter.all:
        totalForFilter = totalCount;
        break;
      case VineFilter.pendingReview:
        totalForFilter = (_statusCounts[VineStatus.received] ??
                items.where((it) => it.status == VineStatus.received).length) +
            (_statusCounts[VineStatus.testing] ??
                items.where((it) => it.status == VineStatus.testing).length);
        break;
      case VineFilter.aiReviewReady:
        totalForFilter = _aiReviewReadyCount > 0 ? _aiReviewReadyCount : items.length;
        break;
      case VineFilter.ordered:
        final ordered = _statusCounts[VineStatus.ordered];
        if (ordered != null) {
          totalForFilter = ordered;
        } else {
          final validated = _statusCounts[VineStatus.validated] ??
              items.where((it) => it.status == VineStatus.validated).length;
          final pending = (totalCount - validated).clamp(0, totalCount);
          final received = _statusCounts[VineStatus.received] ??
              items.where((it) => it.status == VineStatus.received).length;
          final testing = _statusCounts[VineStatus.testing] ??
              items.where((it) => it.status == VineStatus.testing).length;
          final reviewed = _statusCounts[VineStatus.reviewed] ??
              items.where((it) => it.status == VineStatus.reviewed).length;
          totalForFilter = math.max(0, pending - received - testing - reviewed);
        }
        break;
      case VineFilter.received:
        totalForFilter = _statusCounts[VineStatus.received] ??
            items.where((it) => it.status == VineStatus.received).length;
        break;
      case VineFilter.testing:
        totalForFilter = _statusCounts[VineStatus.testing] ??
            items.where((it) => it.status == VineStatus.testing).length;
        break;
      case VineFilter.reviewed:
        totalForFilter = _statusCounts[VineStatus.reviewed] ??
            items.where((it) => it.status == VineStatus.reviewed).length;
        break;
      case VineFilter.validated:
        totalForFilter = _statusCounts[VineStatus.validated] ??
            items.where((it) => it.status == VineStatus.validated).length;
        break;
      case VineFilter.sold:
        totalForFilter = items.where((it) => it.isSold).length;
        break;
      case VineFilter.donated:
        totalForFilter = items.where((it) => it.isDonated).length;
        break;
    }

    if (items.isEmpty) {
      final hasLoadedPartial = _feed?.hasMore ?? false;
      final isPending = _selectedFilter == VineFilter.pendingReview;
      final isAiReady = _selectedFilter == VineFilter.aiReviewReady;
      final isSold = _selectedFilter == VineFilter.sold;
      final isDonated = _selectedFilter == VineFilter.donated;

      IconData emptyIcon = Icons.inbox_rounded;
      Color emptyColor = Colors.white24;
      String emptyTitle = "Aucune commande dans cette catégorie";
      String emptySubtitle =
          "Importez vos commandes avec l'extension de navigateur : elle se connecte à ce serveur avec un jeton d'accès, à créer dans les paramètres.";

      if (isPending) {
        emptyIcon = Icons.verified_rounded;
        emptyColor = const Color(0xFF10B981);
        emptyTitle = "Félicitations ! Aucun avis à rédiger";
        emptySubtitle =
            "Tous vos articles ont reçu un avis sur Amazon Vine. Les avis en attente d'approbation sont dans « Avis rédigé ».";
      } else if (isAiReady) {
        emptyIcon = Icons.auto_awesome_rounded;
        emptyColor = const Color(0xFF8B5CF6);
        emptyTitle = "Aucun avis IA en attente de publication";
        emptySubtitle =
            "Les avis rédigés par l’IA apparaissent ici tant que vous ne les avez pas marqués comme postés sur Amazon.";
      } else if (isSold) {
        emptyIcon = Icons.sell_rounded;
        emptyColor = const Color(0xFF8B5CF6);
        emptyTitle = "Aucun article noté comme vendu";
        emptySubtitle = "Sélectionnez un article pour renseigner son prix de vente et la plateforme.";
      } else if (isDonated) {
        emptyIcon = Icons.card_giftcard_rounded;
        emptyColor = const Color(0xFFEC4899);
        emptyTitle = "Aucun article noté comme donné";
        emptySubtitle = "Sélectionnez un article pour indiquer son bénéficiaire (famille, amis, association...).";
      }

      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(emptyIcon, size: 48, color: emptyColor),
              const SizedBox(height: 12),
              Text(
                _searchQuery.isNotEmpty
                    ? "Aucun résultat pour \"$_searchQuery\""
                    : emptyTitle,
                style: const TextStyle(
                  color: Colors.white60,
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 6),
              Text(
                _searchQuery.isNotEmpty
                    ? (hasLoadedPartial
                          ? "La recherche s'effectue sur les commandes chargées.\nVous pouvez charger l'ensemble des commandes pour rechercher plus loin."
                          : "Essayez avec d'autres mots-clés ou l'ASIN.")
                    : emptySubtitle,
                style: const TextStyle(color: Colors.white38, fontSize: 12),
                textAlign: TextAlign.center,
              ),
              if (_searchQuery.isNotEmpty && hasLoadedPartial) ...[
                const SizedBox(height: 14),
                ElevatedButton.icon(
                  icon: const Icon(Icons.download_rounded, size: 16),
                  label: Text("Tout charger ($totalForFilter commandes)"),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF10B981),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  onPressed: _loadingPages ? null : _loadAllItems,
                ),
              ],
            ],
          ),
        ),
      );
    }

    final hasMoreToLoad = _feed?.hasMore ?? false;

    return ListView.builder(
      key: PageStorageKey((_selectedFilter, _currentLimit)),
      padding: const EdgeInsets.all(12),
      itemCount: items.length + 1,
      itemBuilder: (context, index) {
        if (index == items.length) {
          return _buildPaginationFooter(
            items.length,
            totalForFilter,
            hasMoreToLoad,
          );
        }

        final item = items[index];
        final isSelected = isDesktop && item.id == _selectedItemId;

        return ItemCard(
          key: ValueKey(item.id),
          item: item,
          isSelected: isSelected,
          onTap: () {
            if (isDesktop) {
              setState(() => _selectedItemId = item.id);
            } else {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (context) => Scaffold(
                    body: SafeArea(
                      child: LiveItemDetailPanel(
                        item: item,
                        onBackMobile: () => Navigator.of(context).pop(),
                      ),
                    ),
                  ),
                ),
              );
            }
          },
        );
      },
    );
  }

  Widget _buildPaginationFooter(
    int displayedCount,
    int totalCount,
    bool hasMore,
  ) {
    final isPendingReview = _selectedFilter == VineFilter.pendingReview;

    if (!hasMore) {
      if (totalCount == 0) return const SizedBox.shrink();
      return Container(
        margin: const EdgeInsets.symmetric(vertical: 14, horizontal: 4),
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 14),
        decoration: BoxDecoration(
          color: const Color(0xFF1E293B).withValues(alpha: 0.4),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: const Color(0xFF334155).withValues(alpha: 0.5),
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(
              Icons.check_circle_outline_rounded,
              size: 16,
              color: Color(0xFF10B981),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                "$displayedCount résultats affichés (filtre et recherche actifs)",
                style: const TextStyle(color: Colors.white70, fontSize: 12),
                textAlign: TextAlign.center,
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 14, horizontal: 4),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B).withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isPendingReview
              ? const Color(0xFFF59E0B).withValues(alpha: 0.4)
              : const Color(0xFF38BDF8).withValues(alpha: 0.3),
        ),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                isPendingReview
                    ? Icons.rate_review_rounded
                    : Icons.speed_rounded,
                size: 16,
                color: isPendingReview
                    ? const Color(0xFFF59E0B)
                    : const Color(0xFF38BDF8),
              ),
              const SizedBox(width: 6),
              Text(
                "$displayedCount résultats chargés · d’autres pages disponibles",
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            isPendingReview
                ? "Articles en attente de test ou de validation de l'avis Amazon Vine"
                : "Recherche et montants limités aux pages chargées",
            style: const TextStyle(color: Colors.white38, fontSize: 10),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 12),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                icon: const Icon(Icons.add_rounded, size: 15),
                label: const Text("Charger 150 de plus"),
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFF38BDF8),
                  side: const BorderSide(color: Color(0xFF38BDF8)),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                  textStyle: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                onPressed: _loadingPages ? null : () => _loadMoreItems(150),
              ),
              const SizedBox(width: 10),
              ElevatedButton.icon(
                icon: const Icon(Icons.download_rounded, size: 15),
                label: Text("Tout charger ($totalCount)"),
                style: ElevatedButton.styleFrom(
                  backgroundColor: isPendingReview
                      ? const Color(0xFFF59E0B)
                      : const Color(0xFF10B981),
                  foregroundColor: isPendingReview
                      ? const Color(0xFF0F172A)
                      : Colors.white,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                  textStyle: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                onPressed: _loadingPages ? null : _loadAllItems,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
