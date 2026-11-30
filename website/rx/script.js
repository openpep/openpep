// Progressive enhancement: screenshots remain directly linkable without scripts.
const tabs = [...document.querySelectorAll('[data-screen]')];
function selectTab(tab) {
  for (const item of tabs) {
    const active = item === tab;
    item.setAttribute('aria-selected', String(active));
    item.tabIndex = active ? 0 : -1;
    document.getElementById(item.getAttribute('aria-controls')).hidden = !active;
  }
}
for (const tab of tabs) {
  tab.addEventListener('click', () => selectTab(tab));
  tab.addEventListener('keydown', event => {
    const index = tabs.indexOf(tab);
    const targets = {ArrowRight: (index + 1) % tabs.length, ArrowLeft: (index + tabs.length - 1) % tabs.length, Home: 0, End: tabs.length - 1};
    if (!(event.key in targets)) return;
    event.preventDefault();
    const next = tabs[targets[event.key]];
    selectTab(next); next.focus();
  });
}

// A large central play button; native controls return once the film starts.
for (const frame of document.querySelectorAll('.film-frame')) {
  const video = frame.querySelector('video');
  const play = document.createElement('button');
  play.type = 'button';
  play.className = 'film-play';
  play.setAttribute('aria-label', 'Assistir ao filme');
  play.innerHTML = '<span><svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="m8 5 11 7-11 7Z"/></svg></span>';
  video.controls = false;
  video.addEventListener('play', () => { play.hidden = true; video.controls = true; });
  play.addEventListener('click', () => { play.hidden = true; video.controls = true; video.focus(); video.play().catch(() => {}); });
  frame.append(play);
}
