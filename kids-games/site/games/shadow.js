/* Game: Hitta skuggan / Find the shadow.
   A colorful picture sits at the top; three black silhouettes are below. Drag the picture onto
   its shadow. Right = the shadow fills with color + chime; wrong = the picture slides back. */
(function () {
  'use strict';
  const KG = window.KG;
  const ITEMS = { cat: '🐱', dog: '🐶', chick: '🐥', fish: '🐟', frog: '🐸', apple: '🍎', car: '🚗' };
  const KEYS = Object.keys(ITEMS);

  const ICON = '<svg viewBox="0 0 200 200"><g font-size="84" text-anchor="middle"><text x="62" y="92">🐱</text>' +
    '<text x="138" y="170" style="filter:brightness(0);opacity:.75">🐱</text></g>' +
    '<path d="M104 112l16 18 16-18" fill="none" stroke="#fff" stroke-width="9" stroke-linecap="round" stroke-linejoin="round"/></svg>';

  let el = null, gen = 0, last = '', idleT = null;
  const shuffle = (a) => { for (let i = a.length - 1; i > 0; i--) { const j = Math.floor(Math.random() * (i + 1)); [a[i], a[j]] = [a[j], a[i]]; } return a; };
  const clearIdle = () => { clearTimeout(idleT); idleT = null; };

  function injectCss() {
    if (document.getElementById('shadow-css')) return;
    const s = document.createElement('style'); s.id = 'shadow-css';
    s.textContent = `
.shadow{height:100%;display:grid;grid-template-rows:1.1fr 1fr;position:relative}
.shadow .src{display:grid;place-items:center;position:relative}
.shadow .pic{font-size:min(24vmin,190px);line-height:1;border:0;background:none;padding:0;touch-action:none;cursor:grab;
  filter:drop-shadow(0 12px 8px rgba(60,40,80,.25));position:relative;z-index:5}
.shadow .pic.hint{animation:shint .9s ease-in-out infinite}
@keyframes shint{50%{transform:translateY(-10px) scale(1.08)}}
.shadow .row{display:flex;justify-content:center;align-items:center;gap:5vmin;padding:0 3vmin 3vmin}
.shadow .sl{width:min(30vmin,240px);height:min(30vmin,240px);border-radius:32px;background:rgba(255,255,255,.7);display:grid;place-items:center;
  font-size:min(20vmin,160px);line-height:1;box-shadow:inset 0 0 0 5px rgba(0,0,0,.06);transition:transform .15s,background .2s;animation:slin .45s cubic-bezier(.3,1.6,.5,1) backwards}
.shadow .sl:nth-child(2){animation-delay:.1s}.shadow .sl:nth-child(3){animation-delay:.2s}
@keyframes slin{from{transform:scale(0)}}
.shadow .sl span{filter:brightness(0);opacity:.82;transition:filter .5s,opacity .5s}
.shadow .sl.over{transform:scale(1.07);background:#fff}
.shadow .sl.ok{background:#fff}
.shadow .sl.ok span{filter:none;opacity:1}
`;
    document.head.appendChild(s);
  }

  async function round() {
    const my = ++gen; clearIdle();
    let key; do { key = KEYS[Math.floor(Math.random() * KEYS.length)]; } while (key === last);
    last = key;
    const opts = shuffle([key].concat(shuffle(KEYS.filter((k) => k !== key)).slice(0, 2)));
    el.innerHTML = '<div class="shadow"><div class="src"><button class="pic" aria-label="' + key + '">' + ITEMS[key] + '</button></div><div class="row">' +
      opts.map((k) => '<div class="sl" data-k="' + k + '"><span>' + ITEMS[k] + '</span></div>').join('') + '</div></div>';
    const root = el.firstChild, pic = root.querySelector('.pic'), slots = [...root.querySelectorAll('.sl')];
    let locked = false, id = null, sx = 0, sy = 0, dragging = false;

    function arm() {
      clearIdle();
      idleT = setTimeout(async () => {
        if (my !== gen || locked) return;
        pic.classList.add('hint'); await KG.say('sh_ask_' + key); if (my === gen) arm();
      }, 15000);
    }
    const nearest = (x, y) => {
      let best = null, bd = 1e9;
      slots.forEach((s) => { const r = s.getBoundingClientRect(), d = Math.hypot(x - (r.left + r.width / 2), y - (r.top + r.height / 2)); if (d < bd && d < r.width * 0.85) { bd = d; best = s; } });
      return best;
    };

    pic.addEventListener('pointerdown', (e) => {
      if (locked || id !== null) return; id = e.pointerId; sx = e.clientX; sy = e.clientY; dragging = false; pic.setPointerCapture(id); pic.classList.remove('hint'); arm();
    });
    pic.addEventListener('pointermove', (e) => {
      if (e.pointerId !== id) return;
      const dx = e.clientX - sx, dy = e.clientY - sy;
      if (!dragging && Math.hypot(dx, dy) > 8) { dragging = true; KG.sfx.pop(); }
      if (dragging) {
        pic.style.transform = `translate(${dx}px,${dy}px) scale(.85)`;
        const n = nearest(e.clientX, e.clientY); slots.forEach((s) => s.classList.toggle('over', s === n));
      }
    });
    const end = async (e) => {
      if (e.pointerId !== id) return;
      id = null; slots.forEach((s) => s.classList.remove('over'));
      if (!dragging) { KG.say('sh_ask_' + key); pic.style.transform = ''; return; }
      dragging = false;
      const n = e.type === 'pointercancel' ? null : nearest(e.clientX, e.clientY);
      if (n && n.dataset.k === key) {
        locked = true; clearIdle(); pic.style.visibility = 'hidden';
        n.classList.add('ok'); KG.sfx.chime(); KG.confetti(24);
        n.animate([{ transform: 'scale(1)' }, { transform: 'scale(1.15)' }, { transform: 'scale(1)' }], { duration: 500 });
        slots.forEach((s) => { if (s !== n) s.style.opacity = '.3'; });
        await KG.say('sh_win_' + key); if (my !== gen) return;
        await KG.wait(900); if (my !== gen) return;
        round();
      } else {
        KG.sfx.wobble();
        await pic.animate([{ transform: pic.style.transform }, { transform: 'translate(0,0) scale(1)' }], { duration: 300, easing: 'ease-out' }).finished.catch(() => {});
        pic.style.transform = '';
        if (n) { n.animate([{ transform: 'translateX(0)' }, { transform: 'translateX(-10px)' }, { transform: 'translateX(10px)' }, { transform: 'translateX(0)' }], { duration: 400 }); await KG.say('fb_try'); }
      }
    };
    pic.addEventListener('pointerup', end); pic.addEventListener('pointercancel', end);

    arm();
    await KG.say('sh_ask_' + key); if (my !== gen) return;
    pic.classList.add('hint');
  }

  KG.games.shadow = {
    id: 'shadow', nameLine: 'game_shadow', color: '#90caf9', dark: '#5b97cc', icon: ICON,
    howto: {
      sv: 'En färgglad bild visas högst upp och tre svarta skuggor längst ner. Barnet drar bilden till rätt skugga. Rätt skugga fylls med färg; vid fel glider bilden tillbaka. Tryck på bilden för att höra frågan igen.',
      en: 'A colorful picture is shown at the top and three black shadows at the bottom. The child drags the picture onto the right shadow. The right shadow fills with color; if wrong, the picture slides back. Tap the picture to hear the question again.'
    },
    start(root) { el = root; injectCss(); last = ''; round(); },
    stop() { gen++; clearIdle(); }
  };
})();
