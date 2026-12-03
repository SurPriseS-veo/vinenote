import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../models/vine_item.dart';
import '../../core/utils/image_utils.dart';

class ItemCard extends StatelessWidget {
  static final DateFormat _shortDateFormat = DateFormat('dd/MM');

  final VineItem item;
  final bool isSelected;
  final VoidCallback onTap;

  const ItemCard({
    super.key,
    required this.item,
    required this.isSelected,
    required this.onTap,
  });

  static Color statusColor(VineStatus status) {
    switch (status) {
      case VineStatus.ordered:
        return const Color(0xFF3B82F6);
      case VineStatus.received:
        return const Color(0xFF06B6D4);
      case VineStatus.testing:
        return const Color(0xFFF97316);
      case VineStatus.reviewed:
        return const Color(0xFF10B981);
      case VineStatus.validated:
        return const Color(0xFF8B5CF6);
    }
  }

  Widget? _buildContextBadge() {
    if (item.hasAiReviewRequest) {
      return _pill(
        color: const Color(0xFFF59E0B),
        textColor: const Color(0xFFFBBF24),
        icon: Icons.schedule_rounded,
        label: 'IA en attente',
      );
    }
    if (item.isAiReviewReadyToPost) {
      return _pill(
        color: const Color(0xFF8B5CF6),
        textColor: const Color(0xFFA78BFA),
        icon: Icons.auto_awesome_rounded,
        label: 'Avis IA prêt',
      );
    }
    if (item.isSold) {
      final amount = item.formattedResalePrice;
      return _pill(
        color: const Color(0xFF8B5CF6),
        textColor: const Color(0xFFA78BFA),
        icon: Icons.sell_rounded,
        label: amount.isNotEmpty ? 'Vendu $amount' : 'Vendu',
      );
    }
    if (item.isDonated) {
      return _pill(
        color: const Color(0xFFEC4899),
        textColor: const Color(0xFFF472B6),
        icon: Icons.card_giftcard_rounded,
        label: 'Donné',
      );
    }
    return null;
  }

  Widget _pill({
    required Color color,
    required Color textColor,
    required IconData icon,
    required String label,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: color.withValues(alpha: 0.45), width: 0.8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 10, color: textColor),
          const SizedBox(width: 3),
          Text(
            label,
            style: TextStyle(
              color: textColor,
              fontSize: 10,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final color = statusColor(item.status);
    final contextBadge = _buildContextBadge();

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: isSelected ? const Color(0xFF1E293B) : const Color(0xFF0B1120).withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: isSelected ? const Color(0xFF10B981) : const Color(0xFF1E293B),
                width: isSelected ? 1.4 : 1,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Miniature Amazon 48x48
                ClipRRect(
                  borderRadius: BorderRadius.circular(7),
                  child: Container(
                    width: 48,
                    height: 48,
                    color: Colors.white,
                    child: item.imageUrl.isNotEmpty
                        ? CachedNetworkImage(
                            imageUrl: getOptimizedAmazonImageUrl(item.imageUrl, size: 160),
                            fit: BoxFit.contain,
                            memCacheWidth: (48 * MediaQuery.devicePixelRatioOf(context)).round(),
                            placeholder: (_, _) => const Center(
                              child: SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.5,
                                  color: Color(0xFF10B981),
                                ),
                              ),
                            ),
                            errorWidget: (_, _, _) =>
                                const Icon(Icons.shopping_bag_outlined, color: Colors.black26, size: 22),
                          )
                        : const Icon(Icons.shopping_bag_outlined, color: Colors.black26, size: 22),
                  ),
                ),
                const SizedBox(width: 10),

                // Contenu épuré
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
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
                      Row(
                        children: [
                          Expanded(
                            child: Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Container(
                                      width: 7,
                                      height: 7,
                                      decoration: BoxDecoration(
                                        color: color,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                    const SizedBox(width: 5),
                                    Text(
                                      item.status.label,
                                      style: const TextStyle(
                                        color: Color(0xFFCBD5E1),
                                        fontSize: 11,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ],
                                ),
                                ?contextBadge,
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _shortDateFormat.format(item.orderDate),
                                style: const TextStyle(
                                  color: Colors.white38,
                                  fontSize: 11,
                                ),
                              ),
                              if (item.photoIds.isNotEmpty) ...[
                                const SizedBox(width: 7),
                                const Icon(Icons.camera_alt_outlined, size: 12, color: Colors.white54),
                                const SizedBox(width: 2),
                                Text(
                                  '${item.photoIds.length}',
                                  style: const TextStyle(color: Colors.white54, fontSize: 11),
                                ),
                              ],
                              if (item.rating > 0) ...[
                                const SizedBox(width: 7),
                                const Icon(Icons.star_rounded, size: 13, color: Colors.amber),
                                const SizedBox(width: 1),
                                Text(
                                  '${item.rating}',
                                  style: const TextStyle(
                                    color: Colors.amber,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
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
      ),
    );
  }
}
