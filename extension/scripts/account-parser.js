(function(root) {
  const frDate = '[0-9]{1,2}\\s+[a-zàâäéèêëîïôöùûüç]+\\.?\\s+[0-9]{4}';
  const cleanSpaces = value => String(value || '').replace(/\u00a0/g, ' ').replace(/\s+/g, ' ').trim();

  function extractAccountStatsFromDOM(doc) {
    const rawText = doc?.body?.innerText || doc?.body?.textContent || '';
    const fullText = rawText.replace(/\u00a0/g, ' ');

    // 1. Période d'évaluation et jours restants
    let evaluationPeriod = '';
    let daysRemaining = null;
    let periodStartDate = '';
    let periodEndDate = '';

    const periodRegex = new RegExp(`Période d['’]évaluation\\s*[\\^:]?\\s*(${frDate}\\s*-\\s*${frDate})(?:\\s*\\(([0-9]+)\\s*jours?\\s*restants?\\))?`, 'i');
    const periodMatch = fullText.match(periodRegex);
    if (periodMatch) {
      const range = cleanSpaces(periodMatch[1]);
      const splitDates = range.split('-');
      if (splitDates.length === 2) {
        periodStartDate = splitDates[0].trim();
        periodEndDate = splitDates[1].trim();
      }
      if (periodMatch[2] !== undefined) {
        daysRemaining = parseInt(periodMatch[2], 10);
        evaluationPeriod = `${range} (${daysRemaining} ${daysRemaining > 1 ? 'jours restants' : 'jour restant'})`;
      } else {
        evaluationPeriod = range;
      }
    } else {
      const fallbackMatch = fullText.match(new RegExp(`(${frDate}\\s*-\\s*${frDate})`, 'i'));
      if (fallbackMatch) {
        evaluationPeriod = cleanSpaces(fallbackMatch[1]);
        const splitDates = evaluationPeriod.split('-');
        if (splitDates.length === 2) {
          periodStartDate = splitDates[0].trim();
          periodEndDate = splitDates[1].trim();
        }
      }
    }
    if (daysRemaining === null) {
      const daysMatch = fullText.match(/([0-9]+)\s*jours?\s*restants?/i);
      if (daysMatch) {
        daysRemaining = parseInt(daysMatch[1], 10);
        if (evaluationPeriod && !evaluationPeriod.includes('restant')) {
          evaluationPeriod += ` (${daysRemaining} ${daysRemaining > 1 ? 'jours restants' : 'jour restant'})`;
        }
      }
    }

    // 2. Statut / Niveau (Or / Argent / Gold / Silver)
    let tier = 'Inconnu';
    const tierMatch = fullText.match(/(?:Mon statut Vine|Statut actuel|Statut du compte)\s*:?\s*(Or|Argent|Gold|Silver)\b/i);
    if (tierMatch) {
      tier = /^(?:or|gold)$/i.test(tierMatch[1]) ? 'Or' : 'Argent';
    } else if (doc?.querySelector) {
      const badgeText = cleanSpaces(doc.querySelector('#vvp-account-status, .vvp-account-status-badge, [data-testid="account-tier"]')?.textContent);
      if (/^(?:or|gold)$/i.test(badgeText)) tier = 'Or';
      else if (/^(?:argent|silver)$/i.test(badgeText)) tier = 'Argent';
    }

    // 3. Testeur depuis
    let sinceDate = '';
    const sinceMatch = fullText.match(new RegExp(`(?:Testeur|Membre)\\s+Vine\\s+depuis\\s*:?\\s*(${frDate})`, 'i'));
    if (sinceMatch) {
      sinceDate = cleanSpaces(sinceMatch[1]);
    }

    // 4. Nombre total de commentaires et cible éventuelle affichée par Amazon
    let totalReviews = null;
    const reviewsMatch = fullText.match(/Nombre total de commentaires\s*:?\s*([0-9][0-9 ]*)/i) ||
      fullText.match(/Vous avez évalué\s+([0-9][0-9 ]*)\s+articles?\s+Vine/i);
    if (reviewsMatch) {
      totalReviews = parseInt(reviewsMatch[1].replace(/\s/g, ''), 10);
    }
    let reviewsTarget = null;
    const reviewsTargetMatch = fullText.match(/Évaluez au moins\s+([0-9][0-9 ]*)\s+articles?\s+Vine/i);
    if (reviewsTargetMatch) {
      reviewsTarget = parseInt(reviewsTargetMatch[1].replace(/\s/g, ''), 10);
    }

    // 5. Ratio commentaire/commande et cible éventuelle affichée par Amazon
    let reviewRatio = '';
    const ratioMatch = fullText.match(/Ratio commentaire\/commande[^\d%]{0,40}([0-9]+(?:[.,][0-9]+)?\s*%)/i) ||
      fullText.match(/Vous avez évalué\s+([0-9]+(?:[.,][0-9]+)?\s*%)\s+de vos commandes/i);
    if (ratioMatch) {
      reviewRatio = cleanSpaces(ratioMatch[1]);
    }
    let reviewRatioTarget = '';
    const ratioTargetMatch = fullText.match(/(?:Évaluez|Conservez un taux[^.\n]{0,30})au moins\s+([0-9]+(?:[.,][0-9]+)?\s*%)\s+de vos commandes/i);
    if (ratioTargetMatch) {
      reviewRatioTarget = cleanSpaces(ratioTargetMatch[1]);
    }

    // 6. Score de perspicacité
    let insightScore = '';
    const insightMatch = fullText.match(/(?:Évaluer le score de perspicacité|score de perspicacité)[\s\S]{0,120}?(Excellent|Très bon|Bon|Bien|Moyen|Insuffisant)/i);
    if (insightMatch) {
      insightScore = cleanSpaces(insightMatch[1]);
    }

    // 7. Commentaires avec des médias
    let mediaPercentage = '';
    const mediaMatch = fullText.match(/Commentaires avec des médias[^\d%]{0,40}([0-9]+(?:[.,][0-9]+)?\s*%)/i);
    if (mediaMatch) {
      mediaPercentage = cleanSpaces(mediaMatch[1]);
    }

    // 8. Valeur imposable / fiscale (ETV)
    let taxYear = '';
    let taxAmount = '';
    const taxMatch = fullText.match(/(20[0-9]{2})\s*([0-9][0-9 ]*(?:[.,][0-9]{1,2})?\s*€)\s*\(estimation\)/i) ||
      fullText.match(/Valeur imposable[^\n]{0,80}?(20[0-9]{2})[^\d\n]{1,30}([0-9][0-9 ]*(?:[.,][0-9]{1,2})?\s*€)/i) ||
      fullText.match(/Montant total estimé pour\s+(20[0-9]{2})\s*:?\s*([0-9][0-9 ]*(?:[.,][0-9]{1,2})?\s*€)/i);
    if (taxMatch) {
      taxYear = taxMatch[1].trim();
      taxAmount = cleanSpaces(taxMatch[2]);
    }

    const stats = {
      tier,
      sinceDate,
      evaluationPeriod,
      daysRemaining,
      periodStartDate,
      periodEndDate,
      totalReviews,
      reviewsTarget,
      reviewRatio,
      reviewRatioTarget,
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
