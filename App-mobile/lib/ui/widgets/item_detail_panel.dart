import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/api/api_client.dart';
import '../../core/services/items_service.dart';
import '../../core/utils/image_utils.dart';
import '../../models/vine_item.dart';
import 'ai_review_section.dart';
import 'item_card.dart';
import 'photo_gallery.dart';
import 'product_disposition_editor.dart';
import 'review_editor.dart';

/// Fiche d'un article, tenue à jour tant qu'elle est ouverte : une modification
/// faite sur cet appareil s'affiche tout de suite, et la fiche est relue quand
/// le serveur signale un changement (extension, autre appareil, agent).
class LiveItemDetailPanel extends StatefulWidget {
  final VineItem item;
  final VoidCallback? onBackMobile;
  final bool directAiEnabled;
  const LiveItemDetailPanel({
    super.key,
    required this.item,
    this.onBackMobile,
    this.directAiEnabled = false,
  });
  @override
  State<LiveItemDetailPanel> createState() => _LiveItemDetailPanelState();
}

class _LiveItemDetailPanelState extends State<LiveItemDetailPanel> {
  final ItemsService _service = ItemsService();
  StreamSubscription<ItemMutation>? _mutations;
  StreamSubscription<StatusCounts>? _pulse;
  VineItem? _item;
  String? _marker;
  bool _unavailable = false;

  @override
  void initState() {
    super.initState();
    _item = widget.item;
    _mutations = ItemsService.changes.listen((mutation) {
      if (mounted && mutation.item.id == widget.item.id) setState(() => _item = mutation.item);
    });
    _pulse = ServerPulse.instance.stream.listen((counts) {
      final changed = _marker != null && counts.marker != _marker;
      _marker = counts.marker;
      if (changed) unawaited(_reload());
    });
    unawaited(_reload());
  }

  @override
  void didUpdateWidget(covariant LiveItemDetailPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id != widget.item.id) {
      _item = widget.item;
      _unavailable = false;
      unawaited(_reload());
    }
  }

  @override
  void dispose() {
    _mutations?.cancel();
    _pulse?.cancel();
    super.dispose();
  }

  Future<void> _reload() async {
    final id = widget.item.id;
    try {
      final item = await _service.getItem(id);
      if (mounted && widget.item.id == id) {
        setState(() {
          _item = item;
          _unavailable = false;
        });
      }
    } on ApiException {
      // La fiche déjà affichée reste lisible ; l'erreur n'apparaît que s'il n'y a rien à montrer.
      if (mounted && widget.item.id == id && _item == null) setState(() => _unavailable = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_unavailable) return const Center(child: Text('Article inaccessible. Revenez à la liste.'));
    final item = _item;
    if (item == null) return const Center(child: Text('Cet article a été supprimé.'));
    return ItemDetailPanel(
      item: item,
      onBackMobile: widget.onBackMobile,
      directAiEnabled: widget.directAiEnabled,
    );
  }
}

enum _DetailTab { review, photos, disposition }

/// URL canonique de la fiche produit Amazon à partir de l'ASIN validé.
Uri? amazonProductUri(String asin) {
  final normalized = asin.trim().toUpperCase();
  if (!RegExp(r'^[A-Z0-9]{10}$').hasMatch(normalized)) return null;
  return Uri.https('www.amazon.fr', '/dp/$normalized');
}

class ItemDetailPanel extends StatefulWidget {
  final VineItem item;
  final VoidCallback? onBackMobile;
  final Future<bool> Function(Uri uri)? onOpenProductUrl;
  final bool directAiEnabled;

  const ItemDetailPanel({
    super.key,
    required this.item,
    this.onBackMobile,
    this.onOpenProductUrl,
    this.directAiEnabled = false,
  });

  @override
  State<ItemDetailPanel> createState() => _ItemDetailPanelState();
}

class _ItemDetailPanelState extends State<ItemDetailPanel> {
  static final DateFormat _dateFormat = _initDateFormat();

  static DateFormat _initDateFormat() {
    try {
      return DateFormat('dd MMM yyyy', 'fr_FR');
    } catch (_) {
      return DateFormat('dd/MM/yyyy');
    }
  }

  final ItemsService _itemsService = ItemsService();
  _DetailTab _activeTab = _DetailTab.review;

  @override
  void didUpdateWidget(covariant ItemDetailPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id != widget.item.id) {
      _activeTab = _DetailTab.review;
    }
  }

  Future<void> _updateStatus(VineStatus status) async {
    if (status == widget.item.status) return;
    try {
      await _itemsService.updateItemStatus(widget.item.id, status);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Statut non enregistré. Réessayez.'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    }
  }

  Future<void> _copyAsin() async {
    try {
      await Clipboard.setData(ClipboardData(text: widget.item.asin));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('ASIN ${widget.item.asin} copié'),
            backgroundColor: const Color(0xFF10B981),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } catch (_) {
      // Presse-papier indisponible.
    }
  }

  Future<void> _openAmazonProduct() async {
    final uri = amazonProductUri(widget.item.asin);
    if (uri == null) return;
    try {
      final opened = widget.onOpenProductUrl != null
          ? await widget.onOpenProductUrl!(uri)
          : await launchUrl(
              uri,
              mode: LaunchMode.externalApplication,
              webOnlyWindowName: '_blank',
            );
      if (!opened && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Impossible d’ouvrir la fiche Amazon.'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Impossible d’ouvrir la fiche Amazon.'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final hasAiPriority = item.hasAiReview || item.hasAiReviewRequest;

    return Container(
      color: const Color(0xFF0F172A),
      child: Column(
        children: [
          if (widget.onBackMobile != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              decoration: const BoxDecoration(
                border: Border(bottom: BorderSide(color: Color(0xFF1E293B))),
              ),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
                    onPressed: widget.onBackMobile,
                    tooltip: 'Retour à la liste',
                  ),
                  const Text(
                    'Retour à la liste',
                    style: TextStyle(color: Colors.white70, fontSize: 13, fontWeight: FontWeight.w500),
                  ),
                ],
              ),
            ),

          // En-tête produit compact et fixe
          _buildCompactHeader(context, item),

          // Barre d'onglets de la fiche (remplace le long défilement vertical)
          _buildTabBar(item),

          // Contenu de l'onglet actif
          Expanded(
            child: SingleChildScrollView(
              key: PageStorageKey(('detail', item.id, _activeTab)),
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 36),
              child: switch (_activeTab) {
                _DetailTab.review => _buildReviewTab(item, aiFirst: hasAiPriority),
                _DetailTab.photos => PhotoGallery(item: item),
                _DetailTab.disposition => _buildDispositionTab(item),
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCompactHeader(BuildContext context, VineItem item) {
    final dispColor = item.isSold
        ? const Color(0xFFA78BFA)
        : item.isDonated
        ? const Color(0xFFF472B6)
        : Colors.white70;
    final dispIcon = item.isSold
        ? Icons.sell_rounded
        : item.isDonated
        ? Icons.card_giftcard_rounded
        : Icons.home_rounded;
    final dispLabel = item.isSold
        ? (item.formattedResalePrice.isNotEmpty ? 'Vendu ${item.formattedResalePrice}' : 'Vendu')
        : item.isDonated
        ? 'Donné'
        : 'Conservé';

    return Container(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 12),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Color(0xFF1E293B))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Container(
                  width: 60,
                  height: 60,
                  color: Colors.white,
                  child: item.imageUrl.isNotEmpty
                      ? CachedNetworkImage(
                          imageUrl: getOptimizedAmazonImageUrl(item.imageUrl, size: 320),
                          fit: BoxFit.contain,
                          memCacheWidth: (60 * MediaQuery.devicePixelRatioOf(context)).round(),
                          placeholder: (_, _) => const Center(
                            child: SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF10B981)),
                            ),
                          ),
                          errorWidget: (_, _, _) =>
                              const Icon(Icons.shopping_bag_outlined, color: Colors.black26, size: 28),
                        )
                      : const Icon(Icons.shopping_bag_outlined, color: Colors.black26, size: 28),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        height: 1.3,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        InkWell(
                          onTap: _copyAsin,
                          borderRadius: BorderRadius.circular(4),
                          child: Text(
                            item.asin,
                            style: const TextStyle(
                              color: Colors.white54,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 0.4,
                            ),
                          ),
                        ),
                        if (item.price.isNotEmpty) ...[
                          const Text('·', style: TextStyle(color: Colors.white24, fontSize: 11)),
                          Text(
                            item.price,
                            style: const TextStyle(
                              color: Color(0xFF34D399),
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                        const Text('·', style: TextStyle(color: Colors.white24, fontSize: 11)),
                        Text(
                          _dateFormat.format(item.orderDate),
                          style: const TextStyle(color: Colors.white54, fontSize: 11),
                        ),
                        if (item.reviewStatusText.isNotEmpty) ...[
                          const Text('·', style: TextStyle(color: Colors.white24, fontSize: 11)),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: _amazonStatusColors(item.reviewStatusText).$1.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(5),
                              border: Border.all(
                                color: _amazonStatusColors(item.reviewStatusText).$1.withValues(alpha: 0.4),
                              ),
                            ),
                            child: Text(
                              'Amazon : ${item.reviewStatusText}',
                              style: TextStyle(
                                color: _amazonStatusColors(item.reviewStatusText).$2,
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Sélecteur d'étape compact + raccourci Devenir
          Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Étape :',
                    style: TextStyle(color: Colors.white54, fontSize: 12, fontWeight: FontWeight.w500),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1E293B),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: const Color(0xFF334155)),
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<VineStatus>(
                        value: item.status,
                        isDense: true,
                        dropdownColor: const Color(0xFF1E293B),
                        iconEnabledColor: Colors.white60,
                        style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
                        onChanged: (status) {
                          if (status != null) _updateStatus(status);
                        },
                        items: VineStatus.values.map((status) {
                          final color = ItemCard.statusColor(status);
                          return DropdownMenuItem<VineStatus>(
                            value: status,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                                ),
                                const SizedBox(width: 7),
                                Text(status.label),
                              ],
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                  ),
                ],
              ),
              InkWell(
                onTap: () => setState(() => _activeTab = _DetailTab.disposition),
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1E293B),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: const Color(0xFF334155)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(dispIcon, size: 13, color: dispColor),
                      const SizedBox(width: 6),
                      Text(
                        dispLabel,
                        style: TextStyle(color: dispColor, fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
              ),
              if (amazonProductUri(item.asin) != null)
                Tooltip(
                  message: 'Ouvrir la fiche produit sur Amazon',
                  child: InkWell(
                    onTap: _openAmazonProduct,
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1E293B),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: const Color(0xFF334155)),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.open_in_new_rounded, size: 13, color: Color(0xFF34D399)),
                          SizedBox(width: 6),
                          Text(
                            'Fiche Amazon',
                            style: TextStyle(
                              color: Color(0xFF34D399),
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildTabBar(VineItem item) {
    Widget tabButton({
      required _DetailTab tab,
      required String label,
      Widget? badge,
    }) {
      final isSelected = _activeTab == tab;
      return InkWell(
        onTap: () => setState(() => _activeTab = tab),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: isSelected ? const Color(0xFF10B981) : Colors.transparent,
                width: 2,
              ),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: isSelected ? Colors.white : Colors.white54,
                  fontSize: 13,
                  fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
              if (badge != null) ...[
                const SizedBox(width: 6),
                badge,
              ],
            ],
          ),
        ),
      );
    }

    Widget? reviewBadge;
    if (item.isAiReviewReadyToPost) {
      reviewBadge = Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        decoration: BoxDecoration(
          color: const Color(0xFF8B5CF6).withValues(alpha: 0.2),
          borderRadius: BorderRadius.circular(4),
        ),
        child: const Text(
          'IA prêt',
          style: TextStyle(color: Color(0xFFA78BFA), fontSize: 10, fontWeight: FontWeight.bold),
        ),
      );
    } else if (item.hasAiReviewRequest) {
      reviewBadge = Container(
        width: 7,
        height: 7,
        decoration: const BoxDecoration(color: Color(0xFFF59E0B), shape: BoxShape.circle),
      );
    }

    Widget? dispBadge;
    if (item.isSold || item.isDonated) {
      dispBadge = Container(
        width: 7,
        height: 7,
        decoration: BoxDecoration(
          color: item.isSold ? const Color(0xFF8B5CF6) : const Color(0xFFEC4899),
          shape: BoxShape.circle,
        ),
      );
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Color(0xFF1E293B))),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            tabButton(tab: _DetailTab.review, label: 'Avis & IA', badge: reviewBadge),
            const SizedBox(width: 22),
            tabButton(tab: _DetailTab.photos, label: 'Photos (${item.photoIds.length})'),
            const SizedBox(width: 22),
            tabButton(tab: _DetailTab.disposition, label: 'Devenir & Infos', badge: dispBadge),
          ],
        ),
      ),
    );
  }

  Widget _buildReviewTab(VineItem item, {required bool aiFirst}) {
    final editor = ReviewEditor(
      item: item,
      showPhotoDownload: false,
      onSave: (review, rating, pros, cons) {
        return _itemsService.updateReview(
          asin: item.id,
          reviewDraft: review,
          rating: rating,
          pros: pros,
          cons: cons,
        );
      },
    );
    final aiSection = AiReviewSection(
      item: item,
      collapsiblePrompt: true,
      directAiEnabled: widget.directAiEnabled,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: aiFirst
          ? [
              aiSection,
              const SizedBox(height: 18),
              editor,
            ]
          : [
              editor,
              const SizedBox(height: 18),
              aiSection,
            ],
    );
  }

  Widget _buildDispositionTab(VineItem item) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ProductDispositionEditor(item: item),
        const SizedBox(height: 16),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0xFF1E293B),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: const Color(0xFF334155)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Informations Amazon',
                style: TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 16,
                runSpacing: 8,
                children: [
                  _infoPair('ASIN', item.asin, highlight: const Color(0xFF34D399)),
                  if (item.price.isNotEmpty) _infoPair('Valeur (ETV)', item.price),
                  _infoPair('Commandé le', _dateFormat.format(item.orderDate)),
                  if (item.reviewStatusText.isNotEmpty)
                    _infoPair(
                      'Avis Amazon',
                      item.reviewStatusText,
                      highlight: _amazonStatusColors(item.reviewStatusText).$2,
                    ),
                  if (item.qualityRating.isNotEmpty)
                    _infoPair('Qualité Vine', item.qualityRating, highlight: const Color(0xFF38BDF8)),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _infoPair(String label, String value, {Color? highlight}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: const TextStyle(color: Colors.white38, fontSize: 10)),
        const SizedBox(height: 2),
        Text(
          value,
          style: TextStyle(
            color: highlight ?? Colors.white,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

/// Couleurs du badge « Amazon : … » : (fond/bordure, texte).
/// « Non approuvé » contient « approuvé » : le tester en premier.
(Color, Color) _amazonStatusColors(String status) {
  final text = status.toLowerCase();
  if (text.contains('non approuvé')) return (const Color(0xFFEF4444), const Color(0xFFF87171));
  if (text.contains('approuvé')) return (const Color(0xFF10B981), const Color(0xFF34D399));
  return (const Color(0xFFF59E0B), const Color(0xFFFBBF24));
}
