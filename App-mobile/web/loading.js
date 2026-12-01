// Retire l'indicateur de chargement dès que Flutter a posé sa vue dans la page.
const observer = new MutationObserver(() => {
  const flutterView = document.querySelector('flutter-view') || document.querySelector('flt-glass-pane');
  if (flutterView) {
    const loading = document.getElementById('loading');
    if (loading) loading.remove();
    observer.disconnect();
  }
});
observer.observe(document.body, { childList: true, subtree: true });
