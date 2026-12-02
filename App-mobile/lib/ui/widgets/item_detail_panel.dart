import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../models/vine_item.dart';
import '../../core/api/api_client.dart';
import '../../core/services/items_service.dart';
import '../../core/utils/image_utils.dart';
import 'ai_review_section.dart';
import 'review_editor.dart';
import 'photo_gallery.dart';
import 'product_disposition_editor.dart';

/// Fiche d'un article, tenue à jour tant qu'elle est ouverte : une modification
/// faite sur cet appareil s'affiche tout de suite, et la fiche est relue quand
/// le serveur signale un changement (extension, autre appareil, agent).
class LiveItemDetailPanel extends StatefulWidget {
  final VineItem item;
  final VoidCallback? onBackMobile;
  const LiveItemDetailPanel({super.key, required this.item, this.onBackMobile});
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
    return ItemDetailPanel(item: item, onBackMobile: widget.onBackMobile);
  }
}

class ItemDetailPanel extends StatelessWidget {
  static final DateFormat _dateFormat = _initDateFormat();

  static DateFormat _initDateFormat() {
    try {
      return DateFormat('dd MMMM yyyy', 'fr_FR');
    } catch (_) {
      return DateFormat('dd/MM/yyyy');
    }
  }

  final VineItem item;
  final VoidCallback? onBackMobile;

  const ItemDetailPanel({
    super.key,
    required this.item,
    this.onBackMobile,
  });

  @override
  Widget build(BuildContext context) {
    final itemsService = ItemsService();

    return Container(
      color: const Color(0xFF0F172A),
      child: Column(
        children: [
          // En-tête avec bouton retour si mobile
          if (onBackMobile != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: const BoxDecoration(
                border: Border(bottom: BorderSide(color: Color(0xFF1E293B))),
              ),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
                    onPressed: onBackMobile,
                  ),
                  const SizedBox(width: 8),
                  const Text(
                    "Retour à la liste",
                    style: TextStyle(color: Colors.white70, fontSize: 14),
                  ),
                ],
              ),
            ),

          // Contenu déroulant
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Bloc Produit : Miniature, Titre, ASIN, Date
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Miniature Amazon
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          width: 80,
                          height: 80,
                          color: Colors.white,
                          child: item.imageUrl.isNotEmpty
                              ? CachedNetworkImage(
                                  imageUrl: getOptimizedAmazonImageUrl(item.imageUrl, size: 320),
                                  fit: BoxFit.contain,
                                  memCacheWidth: (80 * MediaQuery.devicePixelRatioOf(context)).round(),
                                  placeholder: (_, _) => const Center(
                                    child: SizedBox(
                                      width: 20,
                                      height: 20,
                                      child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF10B981)),
                                    ),
                                  ),
                                  errorWidget: (_, _, _) =>
                                      const Icon(Icons.shopping_bag_outlined, color: Colors.black26, size: 36),
                                )
                              : const Icon(Icons.shopping_bag_outlined, color: Colors.black26, size: 36),
                        ),
                      ),
                      const SizedBox(width: 16),

                      // Infos Produit
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.title,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                height: 1.3,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                // Badge ASIN
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF1E293B),
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(color: const Color(0xFF334155)),
                                  ),
                                  child: Text(
                                    "ASIN: ${item.asin}",
                                    style: const TextStyle(
                                      color: Color(0xFF10B981),
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      letterSpacing: 0.5,
                                    ),
                                  ),
                                ),
                                // Badge Prix / Juste valeur marchande
                                if (item.price.isNotEmpty)
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF10B981).withValues(alpha: 0.15),
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(color: const Color(0xFF10B981).withValues(alpha: 0.4)),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(Icons.euro_rounded, size: 13, color: Color(0xFF34D399)),
                                        const SizedBox(width: 4),
                                        Text(
                                          item.price,
                                          style: const TextStyle(
                                            color: Color(0xFF34D399),
                                            fontSize: 11,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                // Date de commande
                                Text(
                                  "Commandé le ${_dateFormat.format(item.orderDate)}",
                                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                                ),
                                // Statut commentaire Amazon
                                if (item.reviewStatusText.isNotEmpty)
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                    decoration: BoxDecoration(
                                      color: _amazonStatusColors(item.reviewStatusText).$1.withValues(alpha: 0.15),
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(
                                        color: _amazonStatusColors(item.reviewStatusText).$1.withValues(alpha: 0.4),
                                      ),
                                    ),
                                    child: Text(
                                      "Amazon : ${item.reviewStatusText}",
                                      style: TextStyle(
                                        color: _amazonStatusColors(item.reviewStatusText).$2,
                                        fontSize: 11,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                // Note qualité Vine
                                if (item.qualityRating.isNotEmpty)
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF38BDF8).withValues(alpha: 0.15),
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(color: const Color(0xFF38BDF8).withValues(alpha: 0.4)),
                                    ),
                                    child: Text(
                                      "Qualité : ${item.qualityRating}",
                                      style: const TextStyle(
                                        color: Color(0xFF38BDF8),
                                        fontSize: 11,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),

                  // Sélecteur de statut de test
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1E293B),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFF334155)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          "Statut du workflow :",
                          style: TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w500),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: VineStatus.values.map((status) {
                            final isCurrent = item.status == status;
                            return ChoiceChip(
                              label: Text(status.label),
                              selected: isCurrent,
                              selectedColor: const Color(0xFF10B981),
                              backgroundColor: const Color(0xFF0F172A),
                              labelStyle: TextStyle(
                                color: isCurrent ? Colors.white : Colors.white60,
                                fontSize: 12,
                                fontWeight: isCurrent ? FontWeight.bold : FontWeight.normal,
                              ),
                              side: BorderSide(
                                color: isCurrent ? const Color(0xFF10B981) : const Color(0xFF334155),
                              ),
                              onSelected: (selected) async {
                                if (!selected || isCurrent) return;
                                try {
                                  await itemsService.updateItemStatus(item.id, status);
                                } catch (_) {
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(content: Text('Statut non enregistré. Réessayez.'), backgroundColor: Colors.redAccent));
                                  }
                                }
                              },
                            );
                          }).toList(),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Devenir du produit (Conservé, Vendu, Donné)
                  ProductDispositionEditor(item: item),
                  const SizedBox(height: 24),

                  // Photos du test, enregistrées sur le serveur
                  PhotoGallery(item: item),
                  const SizedBox(height: 24),

                  // Section Rédaction de l'avis
                  const Row(
                    children: [
                      Icon(Icons.edit_note_rounded, size: 22, color: Color(0xFF10B981)),
                      SizedBox(width: 8),
                      Text(
                        "Rédaction de l'avis Vine",
                        style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  ReviewEditor(
                    item: item,
                    onSave: (review, rating, pros, cons) {
                      return itemsService.updateReview(
                        asin: item.id,
                        reviewDraft: review,
                        rating: rating,
                        pros: pros,
                        cons: cons,
                      );
                    },
                  ),
                  const SizedBox(height: 20),

                  // Avis rédigé par l'IA (file d'attente + texte séparé des notes)
                  AiReviewSection(item: item),
                  const SizedBox(height: 40),
                ],
              ),
            ),
          ),
        ],
      ),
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
