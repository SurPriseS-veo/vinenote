// Minimal DOM fixture adapter, no browser, dependencies or network. Its selectors
// expose product/status/date cells separately to exercise extraction decisions.
const productSelector = 'a[href*="/dp/"], a[href*="/gp/product/"], a[href*="asin="]';
function node(textContent = '', attributes = {}) {
  return { textContent, getAttribute: key => attributes[key] || null, querySelector: () => null, querySelectorAll: () => [] };
}
// Lien d'un produit. Avec « fullTitle », il imite la présentation réelle d'Amazon : le titre
// entier dans un élément hors écran (« a-truncate-full »), suivi de sa copie affichée, parfois coupée.
function productLink(data) {
  if (!data.fullTitle) return node(data.title || 'Article', { href: `/dp/${data.asin}` });
  const link = node(data.fullTitle + (data.cutTitle ?? data.fullTitle), { href: `/dp/${data.asin}` });
  link.querySelector = selector => selector === '.a-truncate-full' ? node(data.fullTitle) : null;
  return link;
}
function row(data) {
  const link = data.asin ? productLink(data) : null;
  const product = node(data.title); product.querySelector = selector => selector === productSelector ? link : null;
  const cells = [product, node(data.date), node(data.status), node(data.quality), node(data.price)];
  return {
    textContent: cells.map(cell => cell.textContent).join(' '),
    querySelectorAll: selector => selector === 'td, div[role="gridcell"], div[role="cell"]' ? cells : [],
    querySelector(selector) {
      if (selector === productSelector) return link;
      if (selector === 'th, [role="columnheader"]') return data.header ? node() : null;
      if (selector.startsWith('.vvp-reviews-table--review-status')) return data.status ? node(data.status) : null;
      if (selector.startsWith('a[href*="/gp/customer-reviews/"')) return data.reviewUrl ? node('Voir', { href: data.reviewUrl }) : null;
      return null;
    }
  };
}
function documentFixture(data) {
  const rows = data.rows.map(row);
  const table = { textContent: data.text || rows.map(r => r.textContent).join(' '), querySelectorAll: () => rows };
  return { querySelectorAll: selector => selector === 'ul.a-pagination li' ? (data.pages || []).map(n => node(String(n))) : [],
    querySelector(selector) {
    if (selector.startsWith('#vvp-')) return data.missingTable ? null : table;
    if (selector === 'ul.a-pagination li.a-selected') return data.selectedPage ? node(String(data.selectedPage)) : null;
    if (selector.includes(':not(')) return data.next ? node('Suivant', { href: data.next }) : null;
    if (selector.includes('a-last.a-disabled')) return data.last ? node('Suivant') : null;
    return null;
  }};
}
module.exports = { documentFixture, row };
