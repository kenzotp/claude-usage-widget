'use strict';
const box = document.getElementById('box');

function fit() { window.widget.resize({ w: box.offsetWidth, h: box.offsetHeight }); }

window.widget.onLines((l) => {
  document.getElementById('s').textContent = l.s;
  document.getElementById('w').textContent = l.w;
  box.classList.toggle('stale', !!l.stale);
  fit();
});

// Drag the widget with the left button; right-click opens the menu.
window.addEventListener('mousedown', (e) => {
  if (e.button !== 0) return;
  window.widget.dragStart({ x: e.screenX, y: e.screenY });
  const move = (m) => window.widget.dragMove({ x: m.screenX, y: m.screenY });
  const up = () => { window.removeEventListener('mousemove', move); window.removeEventListener('mouseup', up); window.widget.dragEnd(); };
  window.addEventListener('mousemove', move);
  window.addEventListener('mouseup', up);
});
window.addEventListener('contextmenu', (e) => { e.preventDefault(); window.widget.contextMenu(); });
fit();
