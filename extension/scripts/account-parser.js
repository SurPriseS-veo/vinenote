(function(root) {
  function extractAccountStatsFromDOM(doc) {
    const fullText = doc.body.innerText || '';

    // 1. Période d'évaluation et jours restants
    let evaluationPeriod = '';
    let daysRemaining = null;
    let periodStartDate = '';
    let periodEndDate = '';

    const periodMatch = fullText.match(/Période d'évaluation\s*[\^]?\s*([0-9]{1,2}\s+[a-zéû]+\.?\s+[0-9]{4}\s*-\s*[0-9]{1,2}\s+[a-zéû]+\.?\s+[0-9]{4})\s*\(([0-9]+)\s*jours restants\)/i);
    if (periodMatch) {
      evaluationPeriod = periodMatch[1].trim() + ` (${periodMatch[2]} jours restants)`;
      daysRemaining = parseInt(periodMatch[2], 10);
      const splitDates = periodMatch[1].split('-');
      if (splitDates.length === 2) {
        periodStartDate = splitDates[0].trim();
        periodEndDate = splitDates[1].trim();
      }
    } else {
      const fallbackMatch = fullText.match(/([0-9]{1,2}\s+[a-zéû]+\.?\s+[0-9]{4}\s*-\s*[0-9]{1,2}\s+[a-zéû]+\.?\s+[0-9]{4})/i);
      if (fallbackMatch) {
        evaluationPeriod = fallbackMatch[1].trim();
      }
      const daysMatch = fullText.match(/([0-9]+)\s*jours restants/i);
      if (daysMatch) {
        daysRemaining = parseInt(daysMatch[1], 10);
        evaluationPeriod += ` (${daysRemaining} jours restants)`;
      }
    }

    // 2. Statut / Niveau (Or / Argent / Gold / Silver)
    let tier = 'Inconnu';
    if (/Mon statut Vine\s*:?\s*(Or|Gold)\b/i.test(fullText)) {
      tier = 'Or';
    } else if (/Mon statut Vine\s*:?\s*(Argent|Silver)\b/i.test(fullText)) {
      tier = 'Argent';
    }

    // 3. Testeur depuis
    let sinceDate = '';
    const sinceMatch = fullText.match(/Testeur Vine depuis\s*:\s*([0-9]{1,2}\s+[a-zéû]+\.?\s+[0-9]{4})/i);
    if (sinceMatch) {
      sinceDate = sinceMatch[1].trim();
    }

    // 4. Nombre total de commentaires
    let totalReviews = null;
    const reviewsMatch = fullText.match(/Nombre total de commentaires\s*([0-9][0-9 \u00a0]*)/i);
    if (reviewsMatch) {
      totalReviews = parseInt(reviewsMatch[1].replace(/\s/g, ''), 10);
    }

    // 5. Ratio commentaire/commande
    let reviewRatio = '';
    const ratioMatch = fullText.match(/Ratio commentaire\/commande[^\d]*([0-9]+(?:[.,][0-9]+)?\s*%)/i);
    if (ratioMatch) {
      reviewRatio = ratioMatch[1].trim();
    }

    // 6. Score de perspicacité
    let insightScore = '';
    const insightMatch = fullText.match(/(?:Évaluer le score de perspicacité|score de perspicacité)[\s\S]*?(Excellent|Bien|Moyen|Insuffisant)/i);
    if (insightMatch) {
      insightScore = insightMatch[1].trim();
    }

    // 7. Commentaires avec des médias
    let mediaPercentage = '';
    const mediaMatch = fullText.match(/Commentaires avec des médias[^\d]*([0-9]+(?:[.,][0-9]+)?\s*%)/i);
    if (mediaMatch) {
      mediaPercentage = mediaMatch[1].trim();
    }

    // 8. Valeur imposable / fiscale
    let taxYear = '';
    let taxAmount = '';
    const taxMatch = fullText.match(/(20[0-9]{2})\s*([0-9\s,\.]+€)\s*\(estimation\)/i);
    if (taxMatch) {
      taxYear = taxMatch[1].trim();
      taxAmount = taxMatch[2].trim();
    }

    const stats = {
      tier,
      sinceDate,
      evaluationPeriod,
      daysRemaining,
      periodStartDate,
      periodEndDate,
      totalReviews,
      reviewRatio,
      insightScore,
      mediaPercentage,
      taxYear,
      taxAmount
    };
    return Object.fromEntries(Object.entries(stats).filter(([, value]) => value !== null && value !== '' && value !== 'Inconnu'));
  }

  root.VineAccountParser = { extractAccountStatsFromDOM };
  if (typeof module === 'object') module.exports = root.VineAccountParser;
})(globalThis);
