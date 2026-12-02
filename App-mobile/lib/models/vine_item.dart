enum VineStatus {
  ordered,
  received,
  testing,
  reviewed,
  validated;

  /// « Avis à faire » : même périmètre que la liste Amazon pending_review,
  /// soit les articles livrés sans avis. Les commandes non livrées restent
  /// « Commandé » ; les avis en attente ou refusés sont « Avis rédigé ».
  bool get awaitsReview => this == VineStatus.received || this == VineStatus.testing;

  String get label {
    switch (this) {
      case VineStatus.ordered:
        return 'Commandé';
      case VineStatus.received:
        return 'Reçu';
      case VineStatus.testing:
        return 'En test';
      case VineStatus.reviewed:
        return 'Avis rédigé';
      case VineStatus.validated:
        return 'Validé';
    }
  }

  static VineStatus fromString(String? val) {
    return VineStatus.values.firstWhere(
      (e) => e.name == val,
      orElse: () => VineStatus.ordered,
    );
  }
}

enum ProductDisposition {
  kept,
  sold,
  donated;

  String get label {
    switch (this) {
      case ProductDisposition.kept:
        return 'Conservé';
      case ProductDisposition.sold:
        return 'Vendu';
      case ProductDisposition.donated:
        return 'Donné';
    }
  }

  static ProductDisposition fromString(String? val) {
    return ProductDisposition.values.firstWhere(
      (e) => e.name == val,
      orElse: () => ProductDisposition.kept,
    );
  }
}

const List<String> kFrenchMarketplaces = [
  'Vinted',
  'Leboncoin',
  'eBay',
  'Facebook Marketplace',
  'Rakuten',
  'Amazon',
  'En main propre / Direct',
  'Autre',
];

class VineItem {
  /// Identifiant de l'article : son ASIN.
  final String id;
  final String asin;
  final String title;
  final String imageUrl;
  final DateTime orderDate;
  final String price; // Ex: "15,79 €"
  final VineStatus status;
  final String qualityRating; // Ex: "En attente", "Excellent"
  final String reviewStatusText; // Ex: "En attente d'approbation", "Approuvé"
  final int rating; // 0 (non noté) à 5
  final List<String> pros;
  final List<String> cons;
  final String reviewDraft;
  final String aiReview;
  final DateTime? aiReviewRequestedAt;
  final String aiReviewPrompt;
  final DateTime? aiReviewUpdatedAt;

  /// Identifiants des photos enregistrées sur le serveur, de la plus ancienne à la plus récente.
  final List<String> photoIds;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? validatedAt;

  /// Date du nettoyage qui a retiré les photos de cet article ; nul s'il en a ou n'en a jamais eu.
  final DateTime? photosPurgedAt;

  // Devenir du produit (revente ou don)
  final ProductDisposition disposition;
  final double? resalePrice;
  final String resalePlatform;
  final DateTime? dispositionDate;
  final String dispositionRecipient;

  VineItem({
    required this.id,
    required this.asin,
    required this.title,
    required this.imageUrl,
    required this.orderDate,
    this.price = '',
    this.status = VineStatus.ordered,
    this.qualityRating = '',
    this.reviewStatusText = '',
    this.rating = 0,
    this.pros = const [],
    this.cons = const [],
    this.reviewDraft = '',
    this.aiReview = '',
    this.aiReviewRequestedAt,
    this.aiReviewPrompt = '',
    this.aiReviewUpdatedAt,
    this.photoIds = const [],
    required this.createdAt,
    required this.updatedAt,
    this.validatedAt,
    this.photosPurgedAt,
    this.disposition = ProductDisposition.kept,
    this.resalePrice,
    this.resalePlatform = '',
    this.dispositionDate,
    this.dispositionRecipient = '',
  });

  /// Montant numérique nettoyé et mis en cache pour calculs et statistiques (ex: 15.79)
  late final double numericPrice = _parseNumericPrice(price);

  /// Même lecture que le serveur : le dernier séparateur est celui des décimales
  /// s'il est suivi d'un ou deux chiffres, les autres groupent les milliers.
  static double _parseNumericPrice(String raw) {
    final digits = raw.replaceAll(RegExp(r'[^\d,\.]'), '');
    final comma = digits.lastIndexOf(','), dot = digits.lastIndexOf('.');
    final last = comma > dot ? comma : dot;
    final decimals = digits.length - last - 1;
    if (last < 0 || decimals < 1 || decimals > 2) {
      return (int.tryParse(digits.replaceAll(RegExp(r'[,\.]'), '')) ?? 0).toDouble();
    }
    final whole = digits.substring(0, last).replaceAll(RegExp(r'[,\.]'), '');
    return double.tryParse('${whole.isEmpty ? '0' : whole}.${digits.substring(last + 1)}') ?? 0.0;
  }

  bool get photosPurged => photosPurgedAt != null;
  bool get hasAiReviewRequest => aiReviewRequestedAt != null;
  bool get hasAiReview => aiReview.trim().isNotEmpty;
  bool get isAiReviewReadyToPost => hasAiReview && status != VineStatus.reviewed && status != VineStatus.validated;
  bool get isSold => disposition == ProductDisposition.sold;
  bool get isDonated => disposition == ProductDisposition.donated;
  bool get isKept => disposition == ProductDisposition.kept;
  String get formattedResalePrice =>
      resalePrice != null ? "${resalePrice!.toStringAsFixed(2).replaceAll('.', ',')} €" : '';

  /// Article tel que le serveur le renvoie (dates ISO 8601 en UTC).
  factory VineItem.fromJson(Map<String, dynamic> json) {
    final asin = json['asin'] as String? ?? '';
    return VineItem(
      id: asin,
      asin: asin,
      title: json['title'] as String? ?? 'Article sans titre',
      imageUrl: json['imageUrl'] as String? ?? '',
      orderDate: _date(json['orderDate']) ?? DateTime.now(),
      price: json['price'] as String? ?? '',
      status: VineStatus.fromString(json['status'] as String?),
      qualityRating: json['qualityRating'] as String? ?? '',
      reviewStatusText: json['reviewStatusText'] as String? ?? '',
      rating: (json['rating'] as num?)?.toInt() ?? 0,
      pros: _strings(json['pros']),
      cons: _strings(json['cons']),
      reviewDraft: json['reviewDraft'] as String? ?? '',
      aiReview: json['aiReview'] as String? ?? '',
      aiReviewRequestedAt: _date(json['aiReviewRequestedAt']),
      aiReviewPrompt: json['aiReviewPrompt'] as String? ?? '',
      aiReviewUpdatedAt: _date(json['aiReviewUpdatedAt']),
      photoIds: [
        for (final photo in (json['photos'] as List<dynamic>? ?? const []))
          if (photo is Map && photo['id'] is String) photo['id'] as String,
      ],
      createdAt: _date(json['createdAt']) ?? DateTime.now(),
      updatedAt: _date(json['updatedAt']) ?? DateTime.now(),
      validatedAt: _date(json['validatedAt']),
      photosPurgedAt: _date(json['photosPurgedAt']),
      disposition: ProductDisposition.fromString(json['disposition'] as String?),
      resalePrice: (json['resalePrice'] as num?)?.toDouble(),
      resalePlatform: json['resalePlatform'] as String? ?? '',
      dispositionDate: _date(json['dispositionDate']),
      dispositionRecipient: json['dispositionRecipient'] as String? ?? '',
    );
  }

  static List<String> _strings(dynamic value) =>
      (value as List<dynamic>?)?.map((e) => e.toString()).toList() ?? [];

  static DateTime? _date(dynamic value) =>
      value is String ? DateTime.tryParse(value)?.toLocal() : null;

  VineItem copyWith({
    String? id,
    String? asin,
    String? title,
    String? imageUrl,
    DateTime? orderDate,
    String? price,
    VineStatus? status,
    String? qualityRating,
    String? reviewStatusText,
    int? rating,
    List<String>? pros,
    List<String>? cons,
    String? reviewDraft,
    String? aiReview,
    DateTime? aiReviewRequestedAt,
    String? aiReviewPrompt,
    DateTime? aiReviewUpdatedAt,
    List<String>? photoIds,
    DateTime? createdAt,
    DateTime? updatedAt,
    DateTime? validatedAt,
    DateTime? photosPurgedAt,
    ProductDisposition? disposition,
    double? resalePrice,
    String? resalePlatform,
    DateTime? dispositionDate,
    String? dispositionRecipient,
  }) {
    return VineItem(
      id: id ?? this.id,
      asin: asin ?? this.asin,
      title: title ?? this.title,
      imageUrl: imageUrl ?? this.imageUrl,
      orderDate: orderDate ?? this.orderDate,
      price: price ?? this.price,
      status: status ?? this.status,
      qualityRating: qualityRating ?? this.qualityRating,
      reviewStatusText: reviewStatusText ?? this.reviewStatusText,
      rating: rating ?? this.rating,
      pros: pros ?? this.pros,
      cons: cons ?? this.cons,
      reviewDraft: reviewDraft ?? this.reviewDraft,
      aiReview: aiReview ?? this.aiReview,
      aiReviewRequestedAt: aiReviewRequestedAt ?? this.aiReviewRequestedAt,
      aiReviewPrompt: aiReviewPrompt ?? this.aiReviewPrompt,
      aiReviewUpdatedAt: aiReviewUpdatedAt ?? this.aiReviewUpdatedAt,
      photoIds: photoIds ?? this.photoIds,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      validatedAt: validatedAt ?? this.validatedAt,
      photosPurgedAt: photosPurgedAt ?? this.photosPurgedAt,
      disposition: disposition ?? this.disposition,
      resalePrice: resalePrice ?? this.resalePrice,
      resalePlatform: resalePlatform ?? this.resalePlatform,
      dispositionDate: dispositionDate ?? this.dispositionDate,
      dispositionRecipient: dispositionRecipient ?? this.dispositionRecipient,
    );
  }
}
