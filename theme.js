(() => {
  const root = document.documentElement;
  const key = 'mark-theme';
  try {
    if (localStorage.getItem(key) === 'love') root.dataset.theme = 'love';
  } catch { /* Storage can be disabled or unavailable on file URLs. */ }

  document.addEventListener('DOMContentLoaded', () => {
    const toggle = document.querySelector('.switch');
    function applyTheme(theme) {
      root.dataset.theme = theme;
      toggle.title = theme === 'love' ? 'Switch to Thunder theme' : 'Switch to Love theme';
      toggle.setAttribute('aria-label', toggle.title);
    }
    applyTheme(root.dataset.theme);
    toggle.addEventListener('click', () => {
      applyTheme(root.dataset.theme === 'love' ? 'thunder' : 'love');
      try { localStorage.setItem(key, root.dataset.theme); } catch { /* Keep the session theme. */ }
    });
    toggle.hidden = false;

    const menu = document.querySelector('.menu');
    const header = document.querySelector('header');
    function setOpen(open) {
      menu.setAttribute('aria-expanded', open);
      header.classList.toggle('open', open);
    }
    header.classList.add('collapsible');
    menu.hidden = false;
    menu.addEventListener('click', () => setOpen(!header.classList.contains('open')));
    document.addEventListener('click', event => {
      if (!header.contains(event.target) || event.target.closest('a')) setOpen(false);
    });
    document.addEventListener('keydown', event => {
      if (event.key === 'Escape' && header.classList.contains('open')) {
        setOpen(false);
        menu.focus();
      }
    });
  });
})();
