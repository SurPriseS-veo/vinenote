import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../models/vine_item.dart';
import '../../core/utils/image_utils.dart';

class ItemCard extends StatelessWidget {
  static final DateFormat _dateFormat = DateFormat('dd/MM/yyyy');

  final VineItem item;
  final bool isSelected;
  final VoidCallback onTap;

  const ItemCard({
    super.key,
    required this.item,
    required this.isSelected,
    required this.onTap,
  });

  Color _getStatusColor(VineStatus status) {
    switch (status) {
      case VineStatus.ordered:
        return Colors.blue;
      case VineStatus.received:
        return Colors.cyan;
      case VineStatus.testing:
        return Colors.orange;
      case VineStatus.reviewed:
        return const Color(0xFF10B981); // Emerald
      case VineStatus.validated:
        return const Color(0xFF8B5CF6); // Violet
    }
  }

  @override
  Widget build(BuildContext context) {
    final statusColor = _getStatusColor(item.status);

    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 8),
      color: isSelected ? const Color(0xFF1E293B) : const Color(0xFF0F172A),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(
          color: isSelected ? const Color(0xFF10B981) : const Color(0xFF1E293B),
          width: isSelected ? 1.5 : 1,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Miniature Amazon
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: Container(
                  width: 54,
                  height: 54,
                  color: Colors.white,
                  child: item.imageUrl.isNotEmpty
                      ? CachedNetworkImage(
                          imageUrl: getOptimizedAmazonImageUrl(item.imageUrl, size: 160),
                          fit: BoxFit.contain,
                          memCacheWidth: (54 * MediaQuery.devicePixelRatioOf(context)).round(),
                          placeholder: (_, _) => const Center(
                            child: SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 1.5, color: Color(0xFF10B981)),
                            ),
                          ),
                          errorWidget: (_, _, _) => const Icon(Icons.shopping_bag_outlined, color: Colors.black26),
                        )
                      : const Icon(Icons.shopping_bag_outlined, color: Colors.black26),
                ),
              ),
              const SizedBox(width: 12),

              // Contenu
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Titre
                    Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        height: 1.25,
                      ),
                    ),
                    const SizedBox(height: 6),

                    // Badges ASIN + Statut + Prix + Qualité
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        // ASIN
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: const Color(0xFF334155),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            item.asin,
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 0.5,
                            ),
                          ),
                        ),

                        // Statut
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: statusColor.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(color: statusColor.withValues(alpha: 0.4), width: 0.8),
                          ),
                          child: Text(
                            item.status.label,
                            style: TextStyle(
                              color: statusColor,
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),

                        // Prix / Juste valeur marchande
                        if (item.price.isNotEmpty)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: const Color(0xFF10B981).withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(color: const Color(0xFF10B981).withValues(alpha: 0.4), width: 0.8),
                            ),
                            child: Text(
                              item.price,
                              style: const TextStyle(
                                color: Color(0xFF34D399),
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),

                        // Badge Avis IA (en attente ou prêt)
                        if (item.hasAiReviewRequest)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF59E0B).withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(color: const Color(0xFFF59E0B).withValues(alpha: 0.5), width: 0.8),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.schedule_rounded, size: 10, color: Color(0xFFFBBF24)),
                                SizedBox(width: 3),
                                Text(
                                  'IA en attente',
                                  style: TextStyle(
                                    color: Color(0xFFFBBF24),
                                    fontSize: 10,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          )
                        else if (item.isAiReviewReadyToPost)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: const Color(0xFF8B5CF6).withValues(alpha: 0.18),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(color: const Color(0xFF8B5CF6).withValues(alpha: 0.55), width: 0.8),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.auto_awesome_rounded, size: 10, color: Color(0xFFA78BFA)),
                                SizedBox(width: 3),
                                Text(
                                  'Avis IA prêt',
                                  style: TextStyle(
                                    color: Color(0xFFA78BFA),
                                    fontSize: 10,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),

                        // Badge Revente (si vendu)
                        if (item.isSold)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: const Color(0xFF8B5CF6).withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(color: const Color(0xFF8B5CF6).withValues(alpha: 0.6), width: 0.8),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.sell_rounded, size: 10, color: Color(0xFFA78BFA)),
                                const SizedBox(width: 3),
                                Text(
                                  "Vendu ${item.formattedResalePrice.isNotEmpty ? item.formattedResalePrice : ''}${item.resalePlatform.isNotEmpty ? ' (${item.resalePlatform})' : ''}",
                                  style: const TextStyle(
                                    color: Color(0xFFA78BFA),
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ),

                        // Badge Don (si donné)
                        if (item.isDonated)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: const Color(0xFFEC4899).withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(color: const Color(0xFFEC4899).withValues(alpha: 0.6), width: 0.8),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.card_giftcard_rounded, size: 10, color: Color(0xFFF472B6)),
                                const SizedBox(width: 3),
                                Text(
                                  "Donné${item.dispositionRecipient.isNotEmpty ? ' (${item.dispositionRecipient})' : ''}",
                                  style: const TextStyle(
                                    color: Color(0xFFF472B6),
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ),

                        // Évaluation de la note de qualité Vine (si présente)
                        if (item.qualityRating.isNotEmpty)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: item.qualityRating.toLowerCase().contains('excellent')
                                  ? const Color(0xFF10B981).withValues(alpha: 0.15)
                                  : const Color(0xFF38BDF8).withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(
                                color: item.qualityRating.toLowerCase().contains('excellent')
                                    ? const Color(0xFF10B981).withValues(alpha: 0.4)
                                    : const Color(0xFF38BDF8).withValues(alpha: 0.4),
                                width: 0.8,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  item.qualityRating.toLowerCase().contains('excellent')
                                      ? Icons.star_rounded
                                      : Icons.hourglass_top_rounded,
                                  size: 11,
                                  color: item.qualityRating.toLowerCase().contains('excellent')
                                      ? const Color(0xFF34D399)
                                      : const Color(0xFF38BDF8),
                                ),
                                const SizedBox(width: 3),
                                Text(
                                  item.qualityRating,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: item.qualityRating.toLowerCase().contains('excellent')
                                        ? const Color(0xFF34D399)
                                        : const Color(0xFF38BDF8),
                                    fontSize: 10,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),

                    // Ligne basse : Date et indicateurs
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          _dateFormat.format(item.orderDate),
                          style: const TextStyle(color: Colors.white38, fontSize: 11),
                        ),
                        Row(
                          children: [
                            if (item.photoIds.isNotEmpty)
                              Row(
                                children: [
                                  const Icon(Icons.camera_alt_outlined, size: 12, color: Colors.white60),
                                  const SizedBox(width: 3),
                                  Text(
                                    "${item.photoIds.length}",
                                    style: const TextStyle(color: Colors.white60, fontSize: 11),
                                  ),
                                  const SizedBox(width: 8),
                                ],
                              ),
                            // Étoiles de note
                            Row(
                              children: List.generate(5, (i) {
                                final isFilled = item.rating > 0 && i < item.rating;
                                return Icon(
                                  isFilled ? Icons.star_rounded : Icons.star_outline_rounded,
                                  size: 13,
                                  color: isFilled ? Colors.amber : Colors.white24,
                                );
                              }),
                            ),
                          ],
                        ),
                      ],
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
}
