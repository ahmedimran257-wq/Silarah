// The fragment link opens an in-page view without JavaScript. Use a native\n// dialog when available to support Escape and restore keyboard focus.
const closeup = document.querySelector('dialog.closeup');
if (closeup && typeof closeup.showModal === 'function') {
  for (const link of document.querySelectorAll('.tour a.shot')) {
    link.setAttribute('aria-haspopup', 'dialog');
    link.addEventListener('click', event => {
      if (event.metaKey || event.ctrlKey || event.altKey || event.shiftKey || event.button) return;
      event.preventDefault();
      const image = link.querySelector('img');
      const full = new Image(image.width, image.height);
      full.alt = image.alt;
      full.src = image.src;
      closeup.append(full);
      closeup.showModal();
      closeup.scrollTop = 0;
    });
  }
  closeup.addEventListener('click', event => {
    if (event.target === closeup) closeup.close();
  });
  closeup.addEventListener('close', () => closeup.querySelector('img')?.remove());
}
