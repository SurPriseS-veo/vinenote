import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../core/api/api_client.dart';
import '../../core/services/auth_service.dart';
import '../../core/services/items_service.dart';
import '../../core/utils/web_back_guard.dart';
import '../../models/app_user.dart';
import '../../models/household.dart';
import '../../models/vine_item.dart';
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

enum PrimaryTab {
  pending,
  aiReady,
  all;

  String get label {
    switch (this) {
      case PrimaryTab.pending:
        return 'À faire';
      case PrimaryTab.aiReady:
        return 'IA prêts';
      case PrimaryTab.all:
        return 'Tous';
    }
  }
}

typedef _FeedKey = ({
  PrimaryTab tab,
  VineStatus? status,
  ProductDisposition? disposition,
});

class _ResponsiveMainScreenState extends State<ResponsiveMainScreen>
    with WidgetsBindingObserver {
  static final NumberFormat _currencyFormat = NumberFormat.currency(
    locale: 'fr_FR',
    symbol: '€',
    decimalDigits: 2,
  );
  static final NumberFormat _compactCurrencyFormat = NumberFormat.currency(
    locale: 'fr_FR',
    symbol: '€',
    decimalDigits: 0,
  );

  final ItemsService _itemsService = ItemsService();
  final TextEditingController _searchController = TextEditingController();

  Household? _household;
  StreamSubscription<StatusCounts>? _pulseSub;
  StreamSubscription<ApiException>? _pulseFailureSub;
  String? _serverMarker;

  PrimaryTab _primaryTab = PrimaryTab.pending;
  VineStatus? _statusFilter;
  ProductDisposition? _dispositionFilter;
  String? _selectedItemId;
  String _searchQuery = '';
  PricePeriod _selectedPricePeriod = PricePeriod.allTime;

  // Pagination dynamique
  int _currentLimit = 50;
  ItemsFeed? _feed;
  final ItemsFeedCache<_FeedKey> _feeds = ItemsFeedCache();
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

  bool get _hasSecondaryFilter =>
      _statusFilter != null || _dispositionFilter != null;

  _FeedKey get _currentFeedKey => (
    tab: _statusFilter != null ? PrimaryTab.all : _primaryTab,
    status: _statusFilter,
    disposition: _dispositionFilter,
  );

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
                Text('Commandes et compteurs actualisés !'),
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
          const SnackBar(content: Text('Actualisation impossible. Réessayez.')),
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
      // Nom du foyer et statut Vine indisponibles : la liste reste utilisable.
    });
    _loadCounts();
    _pulseSub = ServerPulse.instance.stream.listen((counts) {
      if (!mounted) return;
      final changed = _serverMarker != null && counts.marker != _serverMarker;
      _serverMarker = counts.marker;
      setState(() {
        _statusCounts = counts.counts;
        _aiReviewReadyCount = counts.aiReviewReady;
        _countsError = null;
      });
      if (changed) {
        _loadHousehold().catchError((Object _) {
          // Sans gravité : le prochain changement ou « Actualiser » le relira.
        });
      }
    });
    _pulseFailureSub = ServerPulse.instance.failures.listen((_) {
      if (mounted) {
        setState(
          () => _countsError =
              'Compteurs indisponibles. Actualisez pour réessayer.',
        );
      }
    });
    _mutationSub = ItemsService.changes.listen((change) {
      if (change.affectsCounts) {
        _countsTimer?.cancel();
        _countsTimer = Timer(const Duration(seconds: 1), _loadCounts);
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      ServerPulse.instance.resume();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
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

  /// Retour du téléphone sur l'écran principal : vide la recherche, puis les
  /// filtres secondaires, puis revient à « À faire », puis quitte au 2e appui.
  void _handleBack() {
    if (_searchController.text.isNotEmpty || _searchQuery.isNotEmpty) {
      FocusManager.instance.primaryFocus?.unfocus();
      _clearSearch();
      return;
    }
    if (_hasSecondaryFilter) {
      _resetSecondaryFilters();
      return;
    }
    if (_primaryTab != PrimaryTab.pending) {
      _selectPrimaryTab(PrimaryTab.pending);
      return;
    }
    if (WebBackGuard.isActive) {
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
      ..showSnackBar(
        const SnackBar(
          content: Text('Appuyez à nouveau sur retour pour quitter'),
          duration: Duration(seconds: 2),
        ),
      );
  }

  void _updateItemsStream({bool reset = false}) {
    _feed?.suspend();
    _feed = null;
    if (reset) {
      unawaited(_feeds.clear());
    }
    final key = _currentFeedKey;
    _feed = _feeds.activate(
      key,
      () => _itemsService.openItems(
        filterStatus: key.status,
        pendingOnly: key.status == null && key.tab == PrimaryTab.pending,
        aiReviewReadyOnly: key.status == null && key.tab == PrimaryTab.aiReady,
        disposition: key.disposition,
        pageSize: _currentLimit,
      ),
    );
    final activeFeed = _feed!;
    String? previousSignature;
    _itemsStream = _feed!.stream.map((items) {
      final signature = items
          .take(_currentLimit)
          .map((item) => '${item.id}:${item.status.name}')
          .join('|');
      if (identical(_feed, activeFeed) &&
          previousSignature != null &&
          signature != previousSignature) {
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

  void _selectPrimaryTab(PrimaryTab tab) {
    if (_primaryTab == tab && _statusFilter == null) return;
    setState(() {
      _primaryTab = tab;
      _statusFilter = null;
      _selectedItemId = null;
      _updateItemsStream();
    });
  }

  void _toggleStatusFilter(VineStatus? status) {
    final next = _statusFilter == status ? null : status;
    setState(() {
      _statusFilter = next;
      if (next != null) _primaryTab = PrimaryTab.all;
      _selectedItemId = null;
      _updateItemsStream();
    });
  }

  void _toggleDispositionFilter(ProductDisposition? disposition) {
    final next = _dispositionFilter == disposition ? null : disposition;
    setState(() {
      _dispositionFilter = next;
      if (next != null && _primaryTab != PrimaryTab.all) {
        _primaryTab = PrimaryTab.all;
      }
      _selectedItemId = null;
      _updateItemsStream();
    });
  }

  void _resetSecondaryFilters() {
    if (!_hasSecondaryFilter) return;
    setState(() {
      _statusFilter = null;
      _dispositionFilter = null;
      _selectedItemId = null;
      _updateItemsStream();
    });
  }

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
    final query = _searchQuery.trim().toLowerCase();
    return items.where((item) {
      final matchesSearch =
          query.isEmpty ||
          item.title.toLowerCase().contains(query) ||
          item.asin.toLowerCase().contains(query);
      if (!matchesSearch) return false;

      if (_statusFilter != null) {
        if (item.status != _statusFilter) return false;
      } else {
        switch (_primaryTab) {
          case PrimaryTab.pending:
            if (!item.status.awaitsReview) return false;
            break;
          case PrimaryTab.aiReady:
            if (!item.isAiReviewReadyToPost) return false;
            break;
          case PrimaryTab.all:
            break;
        }
      }

      if (_dispositionFilter != null &&
          item.disposition != _dispositionFilter) {
        return false;
      }
      return true;
    }).toList();
  }

  int get _mobileNavigationIndex {
    if (_hasSecondaryFilter) return 3;
    return switch (_primaryTab) {
      PrimaryTab.pending => 0,
      PrimaryTab.aiReady => 1,
      PrimaryTab.all => 2,
    };
  }

  Widget _buildMobileNavigation(int pendingCount) => NavigationBar(
    selectedIndex: _mobileNavigationIndex,
    backgroundColor: const Color(0xFF0F172A),
    indicatorColor: const Color(0xFF10B981).withValues(alpha: 0.22),
    onDestinationSelected: (index) {
      if (index == 3) {
        _showFiltersDialog();
      } else {
        _selectPrimaryTab(PrimaryTab.values[index]);
      }
    },
    destinations: [
      NavigationDestination(
        icon: Badge(
          isLabelVisible: pendingCount > 0,
          label: Text('$pendingCount'),
          backgroundColor: const Color(0xFFF59E0B),
          textColor: const Color(0xFF0F172A),
          child: const Icon(Icons.rate_review_outlined),
        ),
        selectedIcon: const Icon(Icons.rate_review_rounded),
        label: 'À faire',
      ),
      NavigationDestination(
        icon: Badge(
          isLabelVisible: _aiReviewReadyCount > 0,
          label: Text('$_aiReviewReadyCount'),
          backgroundColor: const Color(0xFF8B5CF6),
          textColor: Colors.white,
          child: const Icon(Icons.auto_awesome_outlined),
        ),
        selectedIcon: const Icon(Icons.auto_awesome_rounded),
        label: 'IA prêts',
      ),
      const NavigationDestination(
        icon: Icon(Icons.inventory_2_outlined),
        selectedIcon: Icon(Icons.inventory_2_rounded),
        label: 'Tous',
      ),
      NavigationDestination(
        icon: Badge(
          isLabelVisible: _hasSecondaryFilter,
          backgroundColor: const Color(0xFF10B981),
          child: const Icon(Icons.tune_rounded),
        ),
        label: 'Filtres',
      ),
    ],
  );

  void _showFiltersDialog() {
    final isWide = MediaQuery.sizeOf(context).width >= 600;
    final content = _buildFiltersPanelContent(
      onClose: () => Navigator.of(context).pop(),
    );

    if (isWide) {
      showDialog<void>(
        context: context,
        builder: (dialogContext) => Dialog(
          backgroundColor: const Color(0xFF0F172A),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: const BorderSide(color: Color(0xFF334155)),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: content,
            ),
          ),
        ),
      );
    } else {
      showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        backgroundColor: const Color(0xFF0F172A),
        builder: (sheetContext) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
            child: SingleChildScrollView(child: content),
          ),
        ),
      );
    }
  }

  Widget _buildFiltersPanelContent({required VoidCallback onClose}) {
    final totalCount = _statusCounts[null] ?? 0;
    final validatedCount = _statusCounts[VineStatus.validated] ?? 0;
    final receivedCount = _statusCounts[VineStatus.received] ?? 0;
    final testingCount = _statusCounts[VineStatus.testing] ?? 0;
    final reviewedCount = _statusCounts[VineStatus.reviewed] ?? 0;
    final orderedCount = _statusCounts[VineStatus.ordered] ?? 0;
    final notValidated = (totalCount - validatedCount).clamp(0, totalCount);
    final effectiveOrdered = math.max(
      orderedCount,
      (notValidated - receivedCount - testingCount - reviewedCount).clamp(
        0,
        totalCount,
      ),
    );

    int statusCount(VineStatus status) => switch (status) {
      VineStatus.ordered => effectiveOrdered,
      VineStatus.received => receivedCount,
      VineStatus.testing => testingCount,
      VineStatus.reviewed => reviewedCount,
      VineStatus.validated => validatedCount,
    };

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              'Affiner la liste',
              style: TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
            if (_hasSecondaryFilter)
              TextButton(
                onPressed: () {
                  onClose();
                  _resetSecondaryFilters();
                },
                style: TextButton.styleFrom(
                  foregroundColor: const Color(0xFF34D399),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                child: const Text('Réinitialiser', style: TextStyle(fontSize: 12)),
              ),
          ],
        ),
        const SizedBox(height: 14),
        const Text(
          'Étape précise',
          style: TextStyle(
            color: Colors.white54,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: VineStatus.values.map((status) {
            final isSelected = _statusFilter == status;
            final color = ItemCard.statusColor(status);
            final count = statusCount(status);
            return InkWell(
              onTap: () {
                onClose();
                _toggleStatusFilter(status);
              },
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                decoration: BoxDecoration(
                  color: isSelected
                      ? const Color(0xFF10B981).withValues(alpha: 0.16)
                      : const Color(0xFF1E293B),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: isSelected
                        ? const Color(0xFF10B981)
                        : const Color(0xFF334155),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 7),
                    Text(
                      status.label,
                      style: TextStyle(
                        color: isSelected ? const Color(0xFF34D399) : Colors.white,
                        fontSize: 12,
                        fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                      ),
                    ),
                    if (_statusCounts.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Text(
                        '$count',
                        style: const TextStyle(color: Colors.white38, fontSize: 11),
                      ),
                    ],
                  ],
                ),
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 18),
        const Divider(color: Color(0xFF1E293B), height: 1),
        const SizedBox(height: 14),
        const Text(
          'Devenir du produit',
          style: TextStyle(
            color: Colors.white54,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _dispositionChoice(
              disposition: ProductDisposition.kept,
              label: 'Conservé',
              icon: Icons.home_rounded,
              color: const Color(0xFF10B981),
              onClose: onClose,
            ),
            _dispositionChoice(
              disposition: ProductDisposition.sold,
              label: 'Vendu',
              icon: Icons.sell_rounded,
              color: const Color(0xFF8B5CF6),
              onClose: onClose,
            ),
            _dispositionChoice(
              disposition: ProductDisposition.donated,
              label: 'Donné',
              icon: Icons.card_giftcard_rounded,
              color: const Color(0xFFEC4899),
              onClose: onClose,
            ),
          ],
        ),
      ],
    );
  }

  Widget _dispositionChoice({
    required ProductDisposition disposition,
    required String label,
    required IconData icon,
    required Color color,
    required VoidCallback onClose,
  }) {
    final isSelected = _dispositionFilter == disposition;
    return InkWell(
      onTap: () {
        onClose();
        _toggleDispositionFilter(disposition);
      },
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: isSelected
              ? color.withValues(alpha: 0.18)
              : const Color(0xFF1E293B),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: isSelected ? color : const Color(0xFF334155),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: isSelected ? color : Colors.white60),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                color: isSelected ? Colors.white : Colors.white70,
                fontSize: 12,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }

  double _displayValueForPeriod(List<VineItem> allItems) {
    final now = DateTime.now();
    double sum = 0.0;
    for (final it in allItems) {
      switch (_selectedPricePeriod) {
        case PricePeriod.month:
          if (it.orderDate.year == now.year &&
              it.orderDate.month == now.month) {
            sum += it.numericPrice;
          }
          break;
        case PricePeriod.year:
          if (it.orderDate.year == now.year) sum += it.numericPrice;
          break;
        case PricePeriod.allTime:
          sum += it.numericPrice;
          break;
      }
    }
    return sum;
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final nativeAndroidPhone =
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android &&
        width < 600;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _handleBack();
      },
      child: StreamBuilder<List<VineItem>>(
        stream: _itemsStream,
        initialData: _feed?.currentItems,
        builder: (context, snapshot) {
          final allItems = snapshot.data ?? const <VineItem>[];
          final filteredItems = _filterItems(allItems);

          final totalCount = _statusCounts[null] ?? allItems.length;
          final receivedCount =
              _statusCounts[VineStatus.received] ??
              allItems.where((it) => it.status == VineStatus.received).length;
          final testingCount =
              _statusCounts[VineStatus.testing] ??
              allItems.where((it) => it.status == VineStatus.testing).length;
          final pendingCount = receivedCount + testingCount;

          final allTimeValue = allItems.fold<double>(
            0.0,
            (sum, it) => sum + it.numericPrice,
          );
          final periodValue = _displayValueForPeriod(allItems);

          // Sélection automatique du premier article sur desktop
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

          return Scaffold(
            backgroundColor: const Color(0xFF0B1120),
            appBar: _buildAppBar(
              context: context,
              width: width,
              allItems: allItems,
              allTimeValue: allTimeValue,
              periodValue: periodValue,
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
                            style: const TextStyle(
                              color: Colors.amber,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      if (nativeAndroidPhone)
                        _buildMobileNavigation(pendingCount),
                    ],
                  ),
            body: _buildBody(
              snapshot: snapshot,
              allItems: allItems,
              filteredItems: filteredItems,
              selectedItem: selectedItem,
              totalCount: totalCount,
              pendingCount: pendingCount,
              nativeAndroidPhone: nativeAndroidPhone,
            ),
          );
        },
      ),
    );
  }

  PreferredSizeWidget _buildAppBar({
    required BuildContext context,
    required double width,
    required List<VineItem> allItems,
    required double allTimeValue,
    required double periodValue,
  }) {
    final stats = _household?.accountStats;
    final hasVineTier = stats != null && stats.tier != 'Inconnu';

    return AppBar(
      backgroundColor: const Color(0xFF0F172A),
      elevation: 0,
      surfaceTintColor: Colors.transparent,
      bottom: const PreferredSize(
        preferredSize: Size.fromHeight(1),
        child: Divider(height: 1, color: Color(0xFF1E293B)),
      ),
      title: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Image.asset(
              'assets/images/logo_icon.png',
              width: 26,
              height: 26,
              fit: BoxFit.contain,
            ),
          ),
          const SizedBox(width: 9),
          const Flexible(
            child: Text(
              'VineNote',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
                fontSize: 17,
              ),
            ),
          ),
        ],
      ),
      actions: [
        // 1. Statut Vine (un seul endroit dans toute l'application)
        if (hasVineTier) ...[
          Tooltip(
            message: 'Voir le détail du statut Vine (${stats.tier})',
            child: InkWell(
              onTap: () => _showVineAccountDialog(context, stats),
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                decoration: BoxDecoration(
                  color: stats.isGold
                      ? const Color(0xFFF59E0B).withValues(alpha: 0.16)
                      : const Color(0xFF94A3B8).withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: stats.isGold
                        ? const Color(0xFFF59E0B).withValues(alpha: 0.45)
                        : const Color(0xFF94A3B8).withValues(alpha: 0.45),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.workspace_premium_rounded,
                      size: 15,
                      color: stats.isGold
                          ? const Color(0xFFFBBF24)
                          : const Color(0xFFCBD5E1),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      stats.tier.toUpperCase(),
                      style: TextStyle(
                        color: stats.isGold
                            ? const Color(0xFFFCD34D)
                            : const Color(0xFFE2E8F0),
                        fontWeight: FontWeight.bold,
                        fontSize: 11,
                      ),
                    ),
                    if (width >= 520 && stats.daysRemaining != null) ...[
                      const SizedBox(width: 4),
                      Text(
                        '· ${stats.daysRemaining}j',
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
          ),
          const SizedBox(width: 6),
        ],

        // 2. Statistiques & Valeur ETV (déplacé hors de la colonne de filtres)
        if (allTimeValue > 0) ...[
          Tooltip(
            message: 'Statistiques, valeur (ETV), reventes et dons',
            child: InkWell(
              onTap: () => _showStatsDialog(allItems),
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding: EdgeInsets.symmetric(
                  horizontal: width >= 460 ? 9 : 7,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E293B),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFF334155)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.insights_rounded,
                      size: 15,
                      color: Color(0xFF10B981),
                    ),
                    if (width >= 460) ...[
                      const SizedBox(width: 5),
                      Text(
                        _compactCurrencyFormat.format(periodValue),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
        ],

        // 3. Actualiser
        IconButton(
          icon: _isRefreshing
              ? const SizedBox(
                  width: 17,
                  height: 17,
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
          tooltip: 'Actualiser les commandes et compteurs',
          onPressed: _isRefreshing ? null : _refreshData,
        ),

        // 4. Paramètres
        IconButton(
          onPressed: _openSettings,
          tooltip: 'Paramètres',
          icon: const Icon(
            Icons.settings_rounded,
            color: Color(0xFF10B981),
            size: 20,
          ),
        ),
        const SizedBox(width: 6),
      ],
    );
  }

  Widget _buildBody({
    required AsyncSnapshot<List<VineItem>> snapshot,
    required List<VineItem> allItems,
    required List<VineItem> filteredItems,
    required VineItem? selectedItem,
    required int totalCount,
    required int pendingCount,
    required bool nativeAndroidPhone,
  }) {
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

    return LayoutBuilder(
      builder: (context, constraints) {
        final isDesktop = constraints.maxWidth >= 840;
        final listColumn = Column(
          children: [
            _buildListHeader(
              totalCount: totalCount,
              pendingCount: pendingCount,
              showPrimaryTabs: !nativeAndroidPhone,
            ),
            Expanded(
              child: nativeAndroidPhone
                  ? RefreshIndicator(
                      onRefresh: _refreshData,
                      color: const Color(0xFF10B981),
                      child: _buildItemsListView(
                        filteredItems,
                        totalCount: totalCount,
                        isDesktop: false,
                      ),
                    )
                  : _buildItemsListView(
                      filteredItems,
                      totalCount: totalCount,
                      isDesktop: isDesktop,
                    ),
            ),
            _buildListFooterBar(
              displayedCount: filteredItems.length,
              totalCount: totalCount,
            ),
          ],
        );

        if (isDesktop) {
          return Row(
            children: [
              Container(
                width: 370,
                decoration: const BoxDecoration(
                  color: Color(0xFF0F172A),
                  border: Border(right: BorderSide(color: Color(0xFF1E293B))),
                ),
                child: listColumn,
              ),
              Expanded(
                child: selectedItem != null
                    ? LiveItemDetailPanel(
                        key: ValueKey(selectedItem.id),
                        item: selectedItem,
                        directAiEnabled: _household?.geminiConfigured ?? false,
                      )
                    : const Center(
                        child: Text(
                          'Sélectionnez un article pour afficher les détails',
                          style: TextStyle(color: Colors.white38),
                        ),
                      ),
              ),
            ],
          );
        }

        return listColumn;
      },
    );
  }

  Widget _buildListHeader({
    required int totalCount,
    required int pendingCount,
    required bool showPrimaryTabs,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: const BoxDecoration(
        color: Color(0xFF0F172A),
        border: Border(bottom: BorderSide(color: Color(0xFF1E293B))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showPrimaryTabs) ...[
            Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: const Color(0xFF0B1120),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFF1E293B)),
              ),
              child: Row(
                children: [
                  _buildPrimaryTabButton(
                    tab: PrimaryTab.pending,
                    count: pendingCount,
                    badgeColor: const Color(0xFFF59E0B),
                  ),
                  _buildPrimaryTabButton(
                    tab: PrimaryTab.aiReady,
                    count: _aiReviewReadyCount,
                    badgeColor: const Color(0xFF8B5CF6),
                  ),
                  _buildPrimaryTabButton(
                    tab: PrimaryTab.all,
                    count: totalCount,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
          ],

          // Une seule ligne : Recherche + Bouton Filtres
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchController,
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                  decoration: InputDecoration(
                    hintText: 'Rechercher titre ou ASIN...',
                    hintStyle: const TextStyle(
                      color: Colors.white38,
                      fontSize: 12,
                    ),
                    prefixIcon: const Icon(
                      Icons.search_rounded,
                      size: 17,
                      color: Colors.white38,
                    ),
                    prefixIconConstraints: const BoxConstraints(
                      minWidth: 34,
                      minHeight: 34,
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
                      vertical: 9,
                      horizontal: 10,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide.none,
                    ),
                  ),
                  onChanged: _onSearchChanged,
                ),
              ),
              const SizedBox(width: 8),
              InkWell(
                onTap: _showFiltersDialog,
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: _hasSecondaryFilter
                        ? const Color(0xFF10B981).withValues(alpha: 0.14)
                        : const Color(0xFF1E293B),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: _hasSecondaryFilter
                          ? const Color(0xFF10B981)
                          : const Color(0xFF334155),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.tune_rounded,
                        size: 15,
                        color: _hasSecondaryFilter
                            ? const Color(0xFF34D399)
                            : Colors.white70,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        'Filtres',
                        style: TextStyle(
                          color: _hasSecondaryFilter
                              ? const Color(0xFF34D399)
                              : Colors.white70,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (_hasSecondaryFilter) ...[
                        const SizedBox(width: 5),
                        Container(
                          width: 6,
                          height: 6,
                          decoration: const BoxDecoration(
                            color: Color(0xFF10B981),
                            shape: BoxShape.circle,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),

          // Pilules des filtres secondaires actifs (uniquement si un filtre secondaire est posé)
          if (_hasSecondaryFilter) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (_statusFilter != null)
                  _activeFilterPill(
                    label: _statusFilter!.label,
                    color: ItemCard.statusColor(_statusFilter!),
                    onRemove: () => _toggleStatusFilter(_statusFilter),
                  ),
                if (_dispositionFilter != null)
                  _activeFilterPill(
                    label: _dispositionFilter!.label,
                    color: _dispositionFilter == ProductDisposition.sold
                        ? const Color(0xFF8B5CF6)
                        : _dispositionFilter == ProductDisposition.donated
                        ? const Color(0xFFEC4899)
                        : const Color(0xFF10B981),
                    onRemove: () =>
                        _toggleDispositionFilter(_dispositionFilter),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPrimaryTabButton({
    required PrimaryTab tab,
    required int count,
    Color? badgeColor,
  }) {
    final isSelected = _statusFilter == null && _primaryTab == tab;
    return Expanded(
      child: InkWell(
        onTap: () => _selectPrimaryTab(tab),
        borderRadius: BorderRadius.circular(7),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
          decoration: BoxDecoration(
            color: isSelected ? const Color(0xFF1E293B) : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
            border: isSelected
                ? Border.all(color: const Color(0xFF334155))
                : null,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: Text(
                  tab.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isSelected ? Colors.white : Colors.white60,
                    fontSize: 12,
                    fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: 5),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: badgeColor != null && count > 0
                      ? badgeColor.withValues(alpha: 0.18)
                      : const Color(0xFF0F172A),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(
                  '$count',
                  style: TextStyle(
                    color: badgeColor != null && count > 0
                        ? badgeColor
                        : Colors.white54,
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _activeFilterPill({
    required String label,
    required Color color,
    required VoidCallback onRemove,
  }) {
    return InkWell(
      onTap: onRemove,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.15),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: color.withValues(alpha: 0.45)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                color: color,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 4),
            Icon(Icons.close_rounded, size: 13, color: color),
          ],
        ),
      ),
    );
  }

  Widget _buildListFooterBar({
    required int displayedCount,
    required int totalCount,
  }) {
    final label = displayedCount == 1
        ? '1 article'
        : '$displayedCount articles';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: const BoxDecoration(
        color: Color(0xFF0F172A),
        border: Border(top: BorderSide(color: Color(0xFF1E293B))),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: const TextStyle(color: Colors.white38, fontSize: 11),
          ),
          _buildLimitSelector(),
        ],
      ),
    );
  }

  Widget _buildLimitSelector() {
    return PopupMenuButton<int>(
      tooltip: 'Commandes chargées par page',
      color: const Color(0xFF1E293B),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: const BorderSide(color: Color(0xFF334155)),
      ),
      onSelected: _onLimitChanged,
      itemBuilder: (context) => [
        _buildLimitMenuItem(50, '50 commandes par page (recommandé)'),
        _buildLimitMenuItem(100, '100 commandes par page'),
        _buildLimitMenuItem(150, '150 commandes par page'),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '$_currentLimit/page',
              style: const TextStyle(
                color: Colors.white54,
                fontSize: 11,
                fontWeight: FontWeight.w500,
              ),
            ),
            const Icon(
              Icons.arrow_drop_down_rounded,
              size: 16,
              color: Colors.white54,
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

  int _totalForCurrentFilter(List<VineItem> items, int totalCount) {
    if (_dispositionFilter != null) return items.length;
    if (_statusFilter != null) {
      return _statusCounts[_statusFilter] ?? items.length;
    }
    return switch (_primaryTab) {
      PrimaryTab.all => totalCount,
      PrimaryTab.pending =>
        (_statusCounts[VineStatus.received] ??
                items.where((it) => it.status == VineStatus.received).length) +
            (_statusCounts[VineStatus.testing] ??
                items.where((it) => it.status == VineStatus.testing).length),
      PrimaryTab.aiReady =>
        _aiReviewReadyCount > 0 ? _aiReviewReadyCount : items.length,
    };
  }

  Widget _buildItemsListView(
    List<VineItem> items, {
    required int totalCount,
    required bool isDesktop,
  }) {
    final totalForFilter = _totalForCurrentFilter(items, totalCount);

    if (items.isEmpty) {
      final hasLoadedPartial = _feed?.hasMore ?? false;
      final isPending =
          !_hasSecondaryFilter && _primaryTab == PrimaryTab.pending;
      final isAiReady =
          !_hasSecondaryFilter && _primaryTab == PrimaryTab.aiReady;
      final isSold = _dispositionFilter == ProductDisposition.sold;
      final isDonated = _dispositionFilter == ProductDisposition.donated;

      IconData emptyIcon = Icons.inbox_rounded;
      Color emptyColor = Colors.white24;
      String emptyTitle = 'Aucun article dans cette vue';
      String emptySubtitle =
          "Importez vos commandes avec l'extension de navigateur (jeton d'accès dans les paramètres).";

      if (isPending) {
        emptyIcon = Icons.verified_rounded;
        emptyColor = const Color(0xFF10B981);
        emptyTitle = 'Aucun avis à rédiger';
        emptySubtitle =
            "Tous vos articles reçus ont déjà un avis. Les avis en attente d'approbation sont dans Filtres → Avis rédigé.";
      } else if (isAiReady) {
        emptyIcon = Icons.auto_awesome_rounded;
        emptyColor = const Color(0xFF8B5CF6);
        emptyTitle = 'Aucun avis IA prêt à poster';
        emptySubtitle =
            'Les avis rédigés par l’IA apparaissent ici tant que vous ne les avez pas marqués comme postés.';
      } else if (isSold) {
        emptyIcon = Icons.sell_rounded;
        emptyColor = const Color(0xFF8B5CF6);
        emptyTitle = 'Aucun article noté comme vendu';
        emptySubtitle =
            "Ouvrez une fiche (onglet Devenir & Infos) pour renseigner une revente.";
      } else if (isDonated) {
        emptyIcon = Icons.card_giftcard_rounded;
        emptyColor = const Color(0xFFEC4899);
        emptyTitle = 'Aucun article noté comme donné';
        emptySubtitle =
            "Ouvrez une fiche (onglet Devenir & Infos) pour renseigner un don.";
      }

      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(emptyIcon, size: 42, color: emptyColor),
              const SizedBox(height: 10),
              Text(
                _searchQuery.isNotEmpty
                    ? 'Aucun résultat pour "$_searchQuery"'
                    : emptyTitle,
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 6),
              Text(
                _searchQuery.isNotEmpty
                    ? (hasLoadedPartial
                          ? "La recherche porte sur les pages chargées. Chargez davantage de commandes pour chercher plus loin."
                          : "Essayez avec d'autres mots-clés ou l'ASIN.")
                    : emptySubtitle,
                style: const TextStyle(color: Colors.white38, fontSize: 12),
                textAlign: TextAlign.center,
              ),
              if (_searchQuery.isNotEmpty && hasLoadedPartial) ...[
                const SizedBox(height: 14),
                ElevatedButton.icon(
                  icon: const Icon(Icons.download_rounded, size: 16),
                  label: Text('Tout charger ($totalForFilter commandes)'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF10B981),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  onPressed: _loadingPages ? null : _loadAllItems,
                ),
              ] else if (_searchQuery.isEmpty &&
                  (isPending || isAiReady) &&
                  totalCount > 0) ...[
                const SizedBox(height: 14),
                OutlinedButton(
                  onPressed: () => _selectPrimaryTab(PrimaryTab.all),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFF34D399),
                    side: const BorderSide(color: Color(0xFF334155)),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  child: Text('Voir tous les articles ($totalCount)'),
                ),
              ] else if (_hasSecondaryFilter) ...[
                const SizedBox(height: 14),
                OutlinedButton(
                  onPressed: _resetSecondaryFilters,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFF34D399),
                    side: const BorderSide(color: Color(0xFF334155)),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  child: const Text('Réinitialiser les filtres'),
                ),
              ],
            ],
          ),
        ),
      );
    }

    final hasMoreToLoad = _feed?.hasMore ?? false;

    return ListView.builder(
      key: PageStorageKey((_currentFeedKey, _currentLimit)),
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 12),
      itemCount: items.length + (hasMoreToLoad ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == items.length) {
          return _buildLoadMoreCard(items.length, totalForFilter);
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
                MaterialPageRoute<void>(
                  builder: (context) => Scaffold(
                    body: SafeArea(
                      child: LiveItemDetailPanel(
                        item: item,
                        onBackMobile: () => Navigator.of(context).pop(),
                        directAiEnabled: _household?.geminiConfigured ?? false,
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

  Widget _buildLoadMoreCard(int displayedCount, int totalCount) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 10, horizontal: 2),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B).withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF334155)),
      ),
      child: Column(
        children: [
          Text(
            '$displayedCount chargés · d’autres pages disponibles',
            style: const TextStyle(
              color: Colors.white70,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                icon: const Icon(Icons.add_rounded, size: 15),
                label: const Text('Charger 150 de plus'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFF38BDF8),
                  side: const BorderSide(color: Color(0xFF38BDF8)),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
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
              ElevatedButton.icon(
                icon: const Icon(Icons.download_rounded, size: 15),
                label: Text('Tout charger ($totalCount)'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF10B981),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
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

  void _showVineAccountDialog(BuildContext context, VineAccountStats stats) {
    showDialog<void>(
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
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: stats.isGold
                                  ? const Color(0xFFF59E0B).withValues(alpha: 0.2)
                                  : const Color(0xFF94A3B8).withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Icon(
                              Icons.workspace_premium_rounded,
                              size: 24,
                              color: stats.isGold
                                  ? const Color(0xFFFBBF24)
                                  : const Color(0xFFCBD5E1),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Statut Vine : ${stats.tier.toUpperCase()}',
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
                                  'Membre depuis : ${stats.sinceDate}',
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
                  const SizedBox(height: 16),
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
                            'Il vous reste ${stats.daysRemaining} jours pour valider vos objectifs.',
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
                  const Text(
                    'OBJECTIFS STATUT GOLD',
                    style: TextStyle(
                      color: Colors.white54,
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 0.5,
                    ),
                  ),
                  const SizedBox(height: 10),
                  _progressCard(
                    title: 'Avis rédigés sur la période',
                    valueText: '${stats.totalReviews} / ${stats.reviewsTarget}',
                    progress: progressReviews,
                    isGood: progressReviews >= 1.0,
                    caption:
                        'Objectif : au moins ${stats.reviewsTarget} avis pour conserver le statut Gold.',
                  ),
                  const SizedBox(height: 10),
                  _progressCard(
                    title: 'Ratio avis / commandes',
                    valueText:
                        '${stats.reviewRatio} (Obj. ${stats.reviewRatioTarget})',
                    progress: progressRatio,
                    isGood: ratioNumber >= 90,
                    caption:
                        "Objectif : maintenir un taux d'au moins 90% d'avis rédigés.",
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: _metricTile(
                          label: 'Score perspicacité',
                          value: stats.insightScore.isNotEmpty
                              ? stats.insightScore
                              : 'Non évalué',
                          color: const Color(0xFF34D399),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _metricTile(
                          label: 'Avis avec médias',
                          value: stats.mediaPercentage.isNotEmpty
                              ? stats.mediaPercentage
                              : '0%',
                          color: const Color(0xFF38BDF8),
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
                                'Valeur imposable ${stats.taxYear} :',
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
                  const SizedBox(height: 14),
                  const Center(
                    child: IconText(
                      Icons.lightbulb_outline_rounded,
                      'Données synchronisées automatiquement lors de vos visites sur /vine/account',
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

  Widget _progressCard({
    required String title,
    required String valueText,
    required double progress,
    required bool isGood,
    required String caption,
  }) {
    final accent = isGood ? const Color(0xFF10B981) : const Color(0xFFF59E0B);
    return Container(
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
              Text(
                title,
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
              Text(
                valueText,
                style: TextStyle(
                  color: accent,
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
              value: progress,
              backgroundColor: const Color(0xFF1E293B),
              valueColor: AlwaysStoppedAnimation<Color>(accent),
              minHeight: 7,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            caption,
            style: const TextStyle(color: Colors.white38, fontSize: 10),
          ),
        ],
      ),
    );
  }

  Widget _metricTile({
    required String label,
    required String value,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(color: Colors.white54, fontSize: 10)),
          const SizedBox(height: 4),
          Text(
            value,
            style: TextStyle(
              color: color,
              fontSize: 13,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  void _showStatsDialog(List<VineItem> allItems) {
    if (MediaQuery.sizeOf(context).width < 600) {
      _showMobileStatsDialog(allItems);
      return;
    }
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

    final soldItems = allItems.where((it) => it.isSold).toList();
    final totalResaleValue = soldItems.fold<double>(
      0.0,
      (sum, it) => sum + (it.resalePrice ?? 0.0),
    );
    final donatedItems = allItems.where((it) => it.isDonated).toList();

    final Map<String, List<VineItem>> monthlyGroups = {};
    final Map<String, List<VineItem>> yearlyGroups = {};
    for (final it in allItems) {
      final mKey =
          '${it.orderDate.year}-${it.orderDate.month.toString().padLeft(2, '0')}';
      monthlyGroups.putIfAbsent(mKey, () => []).add(it);
      final yKey = '${it.orderDate.year}';
      yearlyGroups.putIfAbsent(yKey, () => []).add(it);
    }
    final sortedMonths = monthlyGroups.keys.toList()
      ..sort((a, b) => b.compareTo(a));
    final sortedYears = yearlyGroups.keys.toList()
      ..sort((a, b) => b.compareTo(a));

    bool showByYear = false;
    final isSubset =
        (_feed?.hasMore ?? false) ||
        _primaryTab != PrimaryTab.all ||
        _hasSecondaryFilter;

    showDialog<void>(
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
                                    'Valeur des commandes Vine',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 16,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  Text(
                                    'Juste valeur marchande (ETV)',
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
                      if (isSubset) ...[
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
                                  'Calculé sur ${allItems.length} commandes du filtre actuel.',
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
                                  'Tout charger',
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
                      Row(
                        children: [
                          Expanded(
                            child: _buildStatSummaryCard(
                              icon: Icons.date_range_rounded,
                              title: 'Ce mois-ci',
                              subtitle: _getMonthName(now.month),
                              amount: _currencyFormat.format(monthValue),
                              itemsCount: monthCount,
                              avg: _currencyFormat.format(monthAvg),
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
                              title: 'Cette année',
                              subtitle: '${now.year}',
                              amount: _currencyFormat.format(yearValue),
                              itemsCount: yearCount,
                              avg: _currencyFormat.format(yearAvg),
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
                              title: 'Total cumulé',
                              subtitle: 'Depuis le début',
                              amount: _currencyFormat.format(allTimeValue),
                              itemsCount: allTimeCount,
                              avg: _currencyFormat.format(allTimeAvg),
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
                                  const Icon(
                                    Icons.sell_rounded,
                                    size: 16,
                                    color: Color(0xFFA78BFA),
                                  ),
                                  const SizedBox(width: 10),
                                  Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      const Text(
                                        'Total Reventes',
                                        style: TextStyle(
                                          color: Colors.white60,
                                          fontSize: 10,
                                        ),
                                      ),
                                      Text(
                                        _currencyFormat.format(totalResaleValue),
                                        style: const TextStyle(
                                          color: Color(0xFFA78BFA),
                                          fontSize: 13,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      Text(
                                        '${soldItems.length} article${soldItems.length > 1 ? 's' : ''}',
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
                                  const Icon(
                                    Icons.card_giftcard_rounded,
                                    size: 16,
                                    color: Color(0xFFF472B6),
                                  ),
                                  const SizedBox(width: 10),
                                  Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      const Text(
                                        'Articles Donnés',
                                        style: TextStyle(
                                          color: Colors.white60,
                                          fontSize: 10,
                                        ),
                                      ),
                                      Text(
                                        '${donatedItems.length} article${donatedItems.length > 1 ? 's' : ''}',
                                        style: const TextStyle(
                                          color: Color(0xFFF472B6),
                                          fontSize: 13,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      const Text(
                                        'Cadeaux / Dons',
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
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            showByYear
                                ? 'Historique par années'
                                : 'Historique par mois',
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
                                _periodToggle(
                                  label: 'Par mois',
                                  active: !showByYear,
                                  isLeft: true,
                                  onTap: () =>
                                      setDialogState(() => showByYear = false),
                                ),
                                _periodToggle(
                                  label: 'Par année',
                                  active: showByYear,
                                  isLeft: false,
                                  onTap: () =>
                                      setDialogState(() => showByYear = true),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Flexible(
                        child: Container(
                          decoration: BoxDecoration(
                            color: const Color(0xFF0B1120),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: const Color(0xFF1E293B)),
                          ),
                          child: ListView.separated(
                            shrinkWrap: true,
                            itemCount: showByYear
                                ? sortedYears.length
                                : sortedMonths.length,
                            separatorBuilder: (_, _) => const Divider(
                              color: Color(0xFF1E293B),
                              height: 1,
                            ),
                            itemBuilder: (context, idx) {
                              if (showByYear) {
                                final year = sortedYears[idx];
                                final items = yearlyGroups[year]!;
                                final sum = items.fold<double>(
                                  0.0,
                                  (s, it) => s + it.numericPrice,
                                );
                                return _historyRow(
                                  'Année $year',
                                  items.length,
                                  sum,
                                );
                              }
                              final key = sortedMonths[idx];
                              final items = monthlyGroups[key]!;
                              final sum = items.fold<double>(
                                0.0,
                                (s, it) => s + it.numericPrice,
                              );
                              final parts = key.split('-');
                              final monthLabel =
                                  '${_getMonthName(int.tryParse(parts[1]) ?? 1)} ${parts[0]}';
                              return _historyRow(monthLabel, items.length, sum);
                            },
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      const Center(
                        child: IconText(
                          Icons.lightbulb_outline_rounded,
                          'Cliquez sur une carte pour afficher sa période dans la barre supérieure',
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

  Widget _periodToggle({
    required String label,
    required bool active,
    required bool isLeft,
    required VoidCallback onTap,
  }) {
    final radius = isLeft
        ? const BorderRadius.horizontal(left: Radius.circular(7))
        : const BorderRadius.horizontal(right: Radius.circular(7));
    return InkWell(
      onTap: onTap,
      borderRadius: radius,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: active ? const Color(0xFF10B981) : Colors.transparent,
          borderRadius: radius,
        ),
        child: Text(
          label,
          style: TextStyle(
            color: active ? Colors.black : Colors.white70,
            fontSize: 11,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    );
  }

  Widget _historyRow(String label, int count, double sum) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '($count article${count > 1 ? 's' : ''})',
                style: const TextStyle(color: Colors.white38, fontSize: 11),
              ),
            ],
          ),
          Text(
            _currencyFormat.format(sum),
            style: const TextStyle(
              color: Color(0xFF34D399),
              fontSize: 13,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  void _showMobileStatsDialog(List<VineItem> items) {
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
    final isSubset =
        (_feed?.hasMore ?? false) ||
        _primaryTab != PrimaryTab.all ||
        _hasSecondaryFilter;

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
              _currencyFormat.format(total),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 22,
                fontWeight: FontWeight.bold,
              ),
            ),
            Text(
              '${values.length} commandes • moyenne ${_currencyFormat.format(values.isEmpty ? 0 : total / values.length)}',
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
                    if (isSubset) ...[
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
                      'Reventes : ${_currencyFormat.format(sold.fold<double>(0, (sum, item) => sum + (item.resalePrice ?? 0)))}'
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
                          '${_currencyFormat.format(groups[key]!.fold<double>(0, (sum, item) => sum + item.numericPrice))}',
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
                      'Actif',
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
              '$itemsCount cmd\n$avg/art.',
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
}
