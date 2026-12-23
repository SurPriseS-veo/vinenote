/// Statistiques du compte Amazon Vine, relevées par l'extension.
class VineAccountStats {
  final String tier; // "Or" ou "Argent"
  final String sinceDate; // "24 juil. 2025"
  final String evaluationPeriod; // "19 juil. 2026 - 18 janv. 2027 (116 jours restants)"
  final int? daysRemaining; // 116
  final String periodStartDate; // "19 juil. 2026"
  final String periodEndDate; // "18 janv. 2027"
  final int totalReviews; // 47
  final int reviewsTarget; // 80
  final String reviewRatio; // "26%"
  final String reviewRatioTarget; // "90%"
  final String insightScore; // "Excellent"
  final String mediaPercentage; // "65.9%"
  final String taxYear; // "2026"
  final String taxAmount; // "22 389,73 €"
  final DateTime? updatedAt;

  VineAccountStats({
    this.tier = 'Inconnu',
    this.sinceDate = '',
    this.evaluationPeriod = '',
    this.daysRemaining,
    this.periodStartDate = '',
    this.periodEndDate = '',
    this.totalReviews = 0,
    this.reviewsTarget = 80,
    this.reviewRatio = '',
    this.reviewRatioTarget = '90%',
    this.insightScore = '',
    this.mediaPercentage = '',
    this.taxYear = '',
    this.taxAmount = '',
    this.updatedAt,
  });

  bool get isGold => tier.toLowerCase().contains('or') || tier.toLowerCase().contains('gold');

  factory VineAccountStats.fromMap(Map<String, dynamic> map) {
    return VineAccountStats(
      tier: map['tier'] as String? ?? 'Inconnu',
      sinceDate: map['sinceDate'] as String? ?? '',
      evaluationPeriod: map['evaluationPeriod'] as String? ?? '',
      daysRemaining: (map['daysRemaining'] as num?)?.toInt(),
      periodStartDate: map['periodStartDate'] as String? ?? '',
      periodEndDate: map['periodEndDate'] as String? ?? '',
      totalReviews: (map['totalReviews'] as num?)?.toInt() ?? 0,
      reviewsTarget: (map['reviewsTarget'] as num?)?.toInt() ?? 80,
      reviewRatio: map['reviewRatio'] as String? ?? '',
      reviewRatioTarget: map['reviewRatioTarget'] as String? ?? '90%',
      insightScore: map['insightScore'] as String? ?? '',
      mediaPercentage: map['mediaPercentage'] as String? ?? '',
      taxYear: map['taxYear'] as String? ?? '',
      taxAmount: map['taxAmount'] as String? ?? '',
      updatedAt: DateTime.tryParse(map['updatedAt'] as String? ?? '')?.toLocal(),
    );
  }
}

/// Le foyer de l'instance : une instance VineNote n'en a qu'un.
class Household {
  final String name;
  final String aiReviewPrompt;
  final bool geminiConfigured;
  final String geminiModel;
  final String geminiKeyHint;
  final VineAccountStats? accountStats;

  const Household({
    required this.name,
    this.aiReviewPrompt = '',
    this.geminiConfigured = false,
    this.geminiModel = 'gemini-2.5-flash',
    this.geminiKeyHint = '',
    this.accountStats,
  });

  factory Household.fromJson(Map<String, dynamic> json) {
    final stats = json['accountStats'];
    final model = (json['geminiModel'] as String? ?? '').trim();
    return Household(
      name: json['name'] as String? ?? 'Mon foyer',
      aiReviewPrompt: json['aiReviewPrompt'] as String? ?? '',
      geminiConfigured: json['geminiConfigured'] as bool? ?? false,
      geminiModel: model.isNotEmpty ? model : 'gemini-2.5-flash',
      geminiKeyHint: json['geminiKeyHint'] as String? ?? '',
      accountStats: stats is Map<String, dynamic> ? VineAccountStats.fromMap(stats) : null,
    );
  }
}
