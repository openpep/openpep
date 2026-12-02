// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
const tabs = [...document.querySelectorAll('[role="tab"]')];
function selectTab(tab) {
  tabs.forEach(item => {
    const selected = item === tab;
    item.setAttribute('aria-selected', String(selected));
    item.tabIndex = selected ? 0 : -1;
    document.getElementById(item.getAttribute('aria-controls')).hidden = !selected;
  });
}
tabs.forEach((tab, index) => {
  tab.addEventListener('click', () => selectTab(tab));
  tab.addEventListener('keydown', event => {
    const targets = { ArrowRight: (index + 1) % tabs.length, ArrowLeft: (index + tabs.length - 1) % tabs.length, Home: 0, End: tabs.length - 1 };
    if (!(event.key in targets)) return;
    event.preventDefault();
    const next = tabs[targets[event.key]];
    selectTab(next); next.focus();
  });
});
const menuButton = document.getElementById('menu-toggle');
const menu = document.getElementById('mobile-menu');
function closeMenu() { menu.hidden = true; menuButton.setAttribute('aria-expanded', 'false'); menuButton.setAttribute('aria-label', 'Abrir menu'); }
menuButton.addEventListener('click', () => { const open = menu.hidden; menu.hidden = !open; menuButton.setAttribute('aria-expanded', String(open)); menuButton.setAttribute('aria-label', open ? 'Fechar menu' : 'Abrir menu'); });
menu.querySelectorAll('a').forEach(a => a.addEventListener('click', closeMenu));
document.addEventListener('keydown', e => { if(e.key === 'Escape' && !menu.hidden) { closeMenu(); menuButton.focus(); } });
matchMedia('(min-width: 768px)').addEventListener('change', event => { if(event.matches) closeMenu(); });
// The bem-te-vi crosses the hero once, then comes back to rest on twigs that
// grow only where the page has no text. Decorative: hidden from assistive
// technology, and the reduced-motion preference always wins.
const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)');
const flight = document.getElementById('flight');
const bemtevi = flight && flight.animate ? createBemtevi(flight) : null;
reducedMotion.addEventListener('change', event => { if (event.matches) bemtevi?.stop(); });
if (bemtevi) { if (document.readyState === 'complete') bemtevi.start(); else window.addEventListener('load', bemtevi.start, { once: true }); }

function createBemtevi(flight) {
  const DIR = 'assets/images/bemtevi/';
  const POSES = ['pousado', 'olha-cima', 'olha-baixo', 'olha-voce', 'agitado'];
  const RATIO = 345 / 400;            // perch images are 400 × 345
  const BODY = { x: .58, y: .46 };    // centre of the perched bird, as a fraction of the image
  const HEAD = { x: .66, y: .2 };
  const SPRITE = { x: .55, y: .53 };  // centre of the bird in the flight sprite
  // Where twig and bird actually are in the image: [x0, y0, x1, y1] fractions.
  const FOOTPRINT = [[.33, .1, .84, .9], [0, .72, .3, 1], [.25, .55, .55, .9], [.5, .3, .72, .68]];
  const BLOCKERS = 'a,button,summary,label,input,select,textarea,video,iframe,img,svg,figure,details,[role=img],[role=tab],.screen-frame,.film-frame,.file-browser,.folder-panel,.ips-preview,.waveform,.tree';
  const MAX_VISITS = 9;
  const layer = document.createElement('div');
  layer.className = 'bird-layer';
  layer.setAttribute('aria-hidden', 'true');
  document.body.append(layer);
  layer.append(flight);
  const finePointer = matchMedia('(hover: hover) and (pointer: fine)');
  let state = 'idle', perch = null, visits = 0, nextVisitAt = 0, pointer = null, pointerAt = 0, ready, settleTimer, lookTimer;
  const timers = new Set(), clicks = [];
  const alive = () => state !== 'off';
  const later = (fn, ms) => { const t = setTimeout(() => { timers.delete(t); if (alive()) fn(); }, ms); timers.add(t); return t; };
  const pause = ms => new Promise(resolve => later(resolve, ms));
  const rand = (a, b) => a + Math.random() * (b - a);
  const viewportWidth = () => document.documentElement.clientWidth;
  const ease = (t, p) => 1 - Math.pow(1 - t, p);

  function preload() {
    ready ||= Promise.all([...POSES, 'galho', 'pena'].map(name => { const image = new Image(); image.src = `${DIR}${name}.webp`; return image.decode(); }));
    return ready;
  }

  // Everything a perch must not cover: rendered text, controls and media.
  function obstacles() {
    const vh = innerHeight, vw = viewportWidth(), list = [], range = document.createRange();
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, { acceptNode: node => node.data.trim() && !layer.contains(node) ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_REJECT });
    for (let node; (node = walker.nextNode());) {
      const box = node.parentElement.getBoundingClientRect();
      if (!box.width || box.bottom < -40 || box.top > vh + 40) continue;
      range.selectNodeContents(node);
      for (const rect of range.getClientRects()) if (rect.width && rect.height) list.push(rect);
    }
    for (const element of document.querySelectorAll(BLOCKERS)) {
      if (layer.contains(element)) continue;
      const rect = element.getBoundingClientRect();
      // Full-bleed images and bands are backgrounds: the bird may rest over them.
      if (rect.width && rect.height && rect.bottom > 0 && rect.top < vh && rect.width < vw * .9) list.push(rect);
    }
    // A twig should not straddle the seam between two sections.
    for (const element of document.querySelectorAll('header,section,footer,.hero-strip')) {
      const rect = element.getBoundingClientRect();
      for (const y of [rect.top, rect.bottom]) if (y > -20 && y < vh + 20) list.push({ left: 0, right: vw, top: y - 1, bottom: y + 1 });
    }
    return list;
  }
  function footprint(side, top, width) {
    const height = width * RATIO, vw = viewportWidth(), margin = 14;
    return FOOTPRINT.map(([x0, y0, x1, y1]) => ({
      left: (side === 'left' ? x0 * width : vw - x1 * width) - margin,
      right: (side === 'left' ? x1 * width : vw - x0 * width) + margin,
      top: top + y0 * height - margin,
      bottom: top + y1 * height + margin,
    }));
  }
  const overlaps = (a, b) => a.left < b.right && b.left < a.right && a.top < b.bottom && b.top < a.bottom;
  const isClear = (boxes, list) => !boxes.some(box => list.some(rect => overlaps(box, rect)));
  function perchWidth() { return Math.round(Math.min(190, Math.max(130, innerWidth * .115))); }
  function findSpot(prefer, avoid) {
    const width = perchWidth(), height = width * RATIO, list = obstacles(), spots = [];
    for (const side of ['left', 'right']) {
      for (let top = 76; top + height < innerHeight - 12; top += 14) {
        if (avoid && side === avoid.side && Math.abs(top + scrollY - avoid.pageTop) < height * 1.4) continue;
        if (isClear(footprint(side, top, width), list)) spots.push({ side, top });
      }
    }
    if (!spots.length) return null;
    const pool = spots.some(spot => spot.side === prefer) ? spots.filter(spot => spot.side === prefer) : spots;
    const spot = pool[Math.floor(Math.random() * pool.length)];
    return { side: spot.side, width, pageTop: spot.top + scrollY };
  }

  function buildPerch(spot) {
    const element = document.createElement('div');
    element.className = `perch perch-${spot.side}`;
    element.style.width = `${spot.width}px`;
    element.style.top = `${spot.pageTop}px`;
    element.style.left = spot.side === 'left' ? '0' : `${viewportWidth() - spot.width}px`;
    element.innerHTML = `<div class="perch-art"><img class="perch-twig" src="${DIR}galho.webp" alt=""><div class="perch-bird">${POSES.map(pose => `<img src="${DIR}${pose}.webp" data-pose="${pose}" alt="">`).join('')}</div><span class="perch-hit"></span></div>`;
    layer.append(element);
    const result = { ...spot, element, twig: element.querySelector('.perch-twig'), bird: element.querySelector('.perch-bird'), pose: '' };
    element.querySelector('.perch-hit').addEventListener('click', () => startle(result));
    element.querySelector('.perch-hit').addEventListener('pointerenter', () => { if (state === 'perched' && perch === result) setPose('olha-voce'); });
    return result;
  }
  function point(target, fraction) {
    const x = target.side === 'left' ? fraction.x * target.width : viewportWidth() - fraction.x * target.width;
    return { x, y: target.pageTop + fraction.y * target.width * RATIO };
  }
  function setPose(pose) {
    if (!perch || perch.pose === pose) return;
    perch.pose = pose;
    for (const image of perch.bird.children) image.classList.toggle('is-shown', image.dataset.pose === pose);
  }
  function grow(target) {
    return target.twig.animate([{ clipPath: 'inset(0 100% 0 0)', opacity: 0 }, { opacity: 1, offset: .2 }, { clipPath: 'inset(0 0 0 0)', opacity: 1 }], { duration: 1600, easing: 'cubic-bezier(.25,.75,.3,1)', fill: 'both' }).finished;
  }
  function wither(target) {
    if (perch === target) perch = null;
    target.element.querySelector('.perch-hit').remove();
    target.twig.animate([{ clipPath: 'inset(0 0 0 0)', opacity: 1 }, { opacity: 1, offset: .6 }, { clipPath: 'inset(0 100% 0 0)', opacity: 0 }], { duration: 1800, easing: 'cubic-bezier(.5,0,.75,.4)', fill: 'both' })
      .finished.then(() => target.element.remove(), () => target.element.remove());
  }

  // Flight sprite along a quadratic curve; `progress` shapes the speed.
  // A quadratic curve whose speed is shaped by `progress`.
  function curve(from, control, to, progress) {
    return t => {
      const u = progress(t), v = 1 - u;
      return {
        x: v * v * from.x + 2 * v * u * control.x + u * u * to.x,
        y: v * v * from.y + 2 * v * u * control.y + u * u * to.y,
        dx: 2 * v * (control.x - from.x) + 2 * u * (to.x - control.x),
        dy: 2 * v * (control.y - from.y) + 2 * u * (to.y - control.y),
      };
    };
  }
  function fly(path, { duration, size, scale = () => 1, fade = false, rise = false, flare = 0 }) {
    flight.getAnimations().forEach(animation => animation.cancel());
    flight.style.width = `${size}px`;
    flight.hidden = false;
    const frames = Array.from({ length: 41 }, (_, index) => {
      const t = index / 40, { x, y, dx, dy } = path(t), s = scale(t);
      // Braking before touch-down lifts the nose a little.
      const brake = flare * Math.max(0, Math.min(1, (t - .6) / .4)) ** 2;
      const facing = dx < 0 ? -1 : 1, pitch = (Math.max(-16, Math.min(16, Math.atan2(dy, Math.abs(dx) + 1) * 57.3 * .35)) - brake) * facing;
      // On landing the sprite fades beneath the perched bird, which is already in place.
      const opacity = fade && t > .83 ? Math.max(0, 1 - (t - .83) / .1) : rise && t < .06 ? t / .06 : 1;
      return { transform: `translate(${x - (facing > 0 ? SPRITE.x : 1 - SPRITE.x) * size}px, ${y - SPRITE.y * size}px) rotate(${pitch}deg) scale(${facing * s}, ${s})`, opacity, offset: t };
    });
    return flight.animate(frames, { duration, easing: 'linear', fill: 'both' }).finished;
  }
  const spriteSize = width => width * 1.15;
  // Slow down for landing without ever hovering in place.
  const glide = power => t => .82 * ease(t, power) + .18 * t;

  async function arrive(target, from) {
    // Aim the sprite a little back and up, where its head meets the perched bird's head.
    const body = point(target, BODY), back = target.side === 'left' ? -1 : 1;
    const to = { x: body.x + back * .11 * target.width, y: body.y - .07 * target.width };
    const hop = Boolean(from), size = spriteSize(target.width), duration = hop ? 1800 : 1600;
    let path, scale;
    if (!from) {
      const inward = -back;
      from = { x: target.side === 'left' ? -size * .6 : viewportWidth() + size * .6, y: to.y - Math.min(300, innerHeight * .4) };
      path = curve(from, { x: to.x - inward * 20, y: to.y + 46 }, to, glide(2.2));
      scale = t => 1.12 - .12 * t;
    } else {
      // Swing out past the twig and come back in, so the bird arrives facing the way it will perch.
      path = curve(from, { x: to.x + back * Math.max(150, Math.abs(to.x - from.x) * .5), y: Math.min(from.y, to.y) - 70 }, to, glide(2.4));
    }
    setPose('pousado');
    // The perched bird appears while still moving with the sprite, then settles its weight.
    const start = .74, end = path(1), mirror = target.side === 'right' ? -1 : 1, glideTime = duration * (1 - start);
    later(() => {
      target.element.classList.add('is-perched');
      const frames = Array.from({ length: 9 }, (_, index) => {
        const k = index / 8, p = path(start + (1 - start) * k);
        return { transform: `translate(${(p.x - end.x) * mirror}px, ${p.y - end.y}px)`, opacity: Math.min(1, k / .3), offset: k * .7 };
      });
      frames.push({ transform: 'translateY(.6%)', opacity: 1, offset: .86 }, { transform: 'none', opacity: 1, offset: 1 });
      target.bird.animate(frames, { duration: glideTime / .7, easing: 'linear' });
    }, duration * start);
    try { await fly(path, { duration, size, scale, fade: true, rise: hop, flare: 12 }); } catch { return; }
    if (!alive()) return;
    state = 'perched';
    flight.hidden = true;
    target.stay = later(() => { if (perch === target && state === 'perched') leave(target, false); }, rand(22000, 36000));
    glance();
    followReader();
  }

  async function visit(prefer) {
    if (state !== 'away' || visits >= MAX_VISITS || document.hidden || Date.now() < nextVisitAt) return;
    try { await preload(); } catch { return; }
    if (state !== 'away') return;
    const spot = findSpot(prefer);
    if (!spot) return;
    state = 'arriving';
    visits += 1;
    perch = buildPerch(spot);
    const grown = grow(perch);
    await pause(700);
    await arrive(perch, null);
    grown.catch(() => {});
  }

  async function leave(target, startled) {
    clearTimeout(target.stay);
    state = 'leaving';
    const from = point(target, BODY), facing = target.side === 'left' ? 1 : -1;
    if (startled) {
      setPose('agitado');
      target.bird.animate([{ transform: 'none' }, { transform: 'translateX(-1.5%) rotate(-1deg)' }, { transform: 'translateX(1.5%) rotate(1deg)' }, { transform: 'translateX(-1%)' }, { transform: 'none' }], { duration: 300 });
      dropFeather(point(target, { x: BODY.x - .04, y: BODY.y + .08 }));
      await pause(430);
      if (!alive()) return;
    }
    const recent = clicks.filter(time => Date.now() - time < 60000).length;
    const next = startled && recent < 3 && visits < MAX_VISITS && Math.random() < .55 ? findSpot(target.side === 'left' ? 'right' : 'left', target) : null;
    target.element.classList.remove('is-perched');
    target.bird.animate([{ opacity: 1 }, { opacity: 0 }], { duration: 110, fill: 'forwards' });
    later(() => wither(target), 900);
    if (next) {
      visits += 1;
      perch = buildPerch(next);
      grow(perch).catch(() => {});
      state = 'arriving';
      await arrive(perch, from);
      return;
    }
    const size = spriteSize(target.width), outward = facing;
    const to = { x: outward > 0 ? viewportWidth() + size : -size, y: from.y - Math.min(260, innerHeight * .35) };
    try { await fly(curve(from, { x: from.x + outward * viewportWidth() * .35, y: from.y + 10 }, to, t => Math.pow(t, 1.5)), { duration: 2000, size, rise: true }); } catch { return; }
    if (!alive()) return;
    flight.hidden = true;
    state = 'away';
    nextVisitAt = Date.now() + (recent >= 3 ? 45000 : startled ? 5000 : 20000);
  }
  function startle(target) {
    if (state !== 'perched' || perch !== target) return;
    clicks.push(Date.now());
    leave(target, true);
  }

  // A loose feather sways down like a falling leaf and fades.
  function dropFeather(at) {
    const feather = document.createElement('img');
    feather.className = 'bird-feather';
    feather.src = `${DIR}pena.webp`;
    feather.alt = '';
    layer.append(feather);
    const size = feather.offsetWidth || 28, drift = rand(-36, 36), fall = rand(150, 230), swings = rand(1.4, 2), spin = rand(-40, 40);
    const frames = Array.from({ length: 49 }, (_, index) => {
      const t = index / 48, phase = 2 * Math.PI * swings * t, pop = t < .08 ? -14 * Math.sin(Math.PI * t / .08) : 0;
      const x = at.x + drift * t + 16 * Math.sin(phase) - size / 2;
      const y = at.y + fall * t - 5 * Math.abs(Math.cos(phase)) + pop - size / 2;
      return { transform: `translate(${x}px, ${y}px) rotate(${spin * t + 28 * Math.cos(phase)}deg)`, opacity: t < .7 ? 1 : 1 - (t - .7) / .3, offset: t };
    });
    feather.animate(frames, { duration: rand(5200, 6800), easing: 'linear', fill: 'both' }).finished.then(() => feather.remove(), () => feather.remove());
  }

  // Head moves in small, quick saccades, like a real bird.
  function look() {
    if (state !== 'perched' || !perch || !pointer) return;
    const head = point(perch, HEAD), facing = perch.side === 'left' ? 1 : -1;
    const dx = (pointer.x - head.x + scrollX) * facing, dy = pointer.y + scrollY - head.y, angle = Math.atan2(dy, Math.abs(dx));
    setPose(Math.hypot(dx, dy) < 80 || dx < -40 ? 'olha-voce' : angle < -.45 ? 'olha-cima' : angle > .5 ? 'olha-baixo' : 'pousado');
  }
  function glance() {
    later(() => {
      if (state === 'perched' && Date.now() - pointerAt > 3000) {
        const roll = Math.random();
        setPose(roll < .4 ? 'pousado' : roll < .6 ? 'olha-cima' : roll < .8 ? 'olha-baixo' : 'olha-voce');
      }
      if (state === 'perched') glance();
    }, rand(2200, 5200));
  }
  document.addEventListener('pointermove', event => {
    if (!finePointer.matches) return;
    pointer = { x: event.clientX, y: event.clientY };
    pointerAt = Date.now();
    if (state === 'perched' && !lookTimer) lookTimer = setTimeout(() => { lookTimer = null; look(); }, rand(140, 380));
  }, { passive: true });

  // After scrolling settles, a perch left behind goes and the bird may return.
  addEventListener('scroll', () => {
    clearTimeout(settleTimer);
    settleTimer = setTimeout(() => {
      if (alive()) followReader();
    }, 600);
  }, { passive: true });
  function followReader() {
    if (state === 'perched' && perch) {
      const rect = perch.element.getBoundingClientRect();
      if (rect.bottom < 0 || rect.top > innerHeight) { const old = perch; perch = null; clearTimeout(old.stay); old.element.remove(); state = 'away'; nextVisitAt = Date.now() + 6000; }
    }
    if (state === 'away') later(() => visit(), Math.max(rand(1200, 2600), nextVisitAt - Date.now() + 100));
  }
  // If the layout moves text under a perch, the bird leaves quietly.
  let layoutTimer;
  const layoutChanged = () => {
    clearTimeout(layoutTimer);
    layoutTimer = setTimeout(() => {
      if (state !== 'perched' || !perch) return;
      const rect = perch.element.getBoundingClientRect();
      if (rect.left !== (perch.side === 'left' ? 0 : viewportWidth() - perch.width) || !isClear(footprint(perch.side, rect.top, perch.width), obstacles())) leave(perch, false);
    }, 120);
  };
  addEventListener('resize', layoutChanged);
  document.addEventListener('toggle', layoutChanged, true);
  document.addEventListener('click', layoutChanged);
  new ResizeObserver(layoutChanged).observe(document.body);

  // The first crossing, from the approved film; the bird then comes back.
  async function start() {
    if (state !== 'idle' || reducedMotion.matches) return;
    try { await flight.querySelector('img').decode(); } catch { return; }
    if (!alive() || reducedMotion.matches) return;
    state = 'crossing';
    if (scrollY <= 80) {
      flight.hidden = false;
      const w = innerWidth, h = Math.min(innerHeight, 900), size = flight.offsetWidth;
      // The image contains a complete wingbeat; keep forward speed steady on a shallow arc.
      const path = Array.from({ length: 25 }, (_, index) => {
        const t = index / 24, arc = Math.sin(Math.PI * t);
        const x = -size + (w + size * 2) * t, y = h * (.34 - .14 * arc) + scrollY;
        return { transform: `translate(${x}px, ${y}px) rotate(${-7 * Math.cos(Math.PI * t)}deg) scale(${.85 + .12 * arc})`, offset: t };
      });
      try { await flight.animate(path, { duration: 3000, easing: 'linear', fill: 'both' }).finished; } catch { return; }
      if (!alive()) return;
      flight.hidden = true;
    }
    state = 'away';
    preload().catch(() => {});
    later(() => visit('right'), 2600);
  }
  function stop() {
    state = 'off';
    timers.forEach(clearTimeout);
    timers.clear();
    layer.getAnimations({ subtree: true }).forEach(animation => animation.cancel());
    layer.querySelectorAll('.perch,.bird-feather').forEach(element => element.remove());
    flight.hidden = true;
  }
  return { start, stop };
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
