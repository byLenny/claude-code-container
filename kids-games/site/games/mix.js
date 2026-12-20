/* Game: Blanda färger / Mix colors.
   Tap two paint jars -> they pour into the bowl and swirl -> result is hidden ("?") ->
   pick the resulting color from 3 swatches. Wrong = soft wobble + retry; right = reveal + star. */
(function () {
  'use strict';
  const KG = window.KG;
  const COL = { red: '#e53935', yellow: '#fdd835', blue: '#1e88e5', white: '#ffffff', green: '#43a047',
    orange: '#fb8c00', purple: '#8e24aa', brown: '#795548', pink: '#f48fb1', lightblue: '#81d4fa' };
  const L1 = [['red', 'yellow', 'orange'], ['blue', 'yellow', 'green'], ['red', 'blue', 'purple']];
  const L2 = [['red', 'white', 'pink'], ['blue', 'white', 'lightblue'], ['red', 'green', 'brown']];
  const pool = () => (KG.state.level2 ? L1.concat(L2) : L1);

  let el = null, gen = 0, last = -1, idleT = null;

  const ICON = '<svg viewBox="0 0 200 200"><defs><clipPath id="mc"><circle cx="78" cy="100" r="58"/></clipPath></defs>' +
    '<circle cx="78" cy="100" r="58" fill="#e53935"/><circle cx="122" cy="100" r="58" fill="#fdd835"/>' +
    '<circle cx="122" cy="100" r="58" fill="#fb8c00" clip-path="url(#mc)"/>' +
    '<g fill="none" stroke="#fff" stroke-width="7" stroke-linecap="round"><circle cx="78" cy="100" r="58"/><circle cx="122" cy="100" r="58"/></g></svg>';

  function shuffle(a) { for (let i = a.length - 1; i > 0; i--) { const j = Math.floor(Math.random() * (i + 1)); [a[i], a[j]] = [a[j], a[i]]; } return a; }

  function injectCss() {
    if (document.getElementById('mix-css')) return;
    const s = document.createElement('style'); s.id = 'mix-css';
    s.textContent = `
.mix{height:100%;display:grid;grid-template-rows:1fr auto;position:relative}
.mix .top{display:grid;grid-template-columns:1fr 1.4fr 1fr;align-items:center;justify-items:center;padding:0 3vmin}
.mix .pot{border:0;background:none;padding:0;display:grid;justify-items:center;transition:transform .15s;touch-action:none;cursor:grab}
.mix .ghost{position:absolute;z-index:6;pointer-events:none;transition:transform .12s;filter:drop-shadow(0 14px 12px rgba(60,40,80,.3))}
.mix .ghost.tilt{transform:rotate(-35deg) scale(1.05)}
.mix .bowl{transition:transform .15s}.mix .bowl.over{transform:scale(1.06)}
.mix .pot:active{transform:scale(.94)}
.mix .pot.used{opacity:.35;pointer-events:none;transform:scale(.85)}
.mix .pot.hint{animation:mixhint .8s ease-in-out infinite}
@keyframes mixhint{50%{transform:scale(1.12)}}
.mix .lid{width:min(15vmin,120px);height:min(3.6vmin,28px);background:#8d6e63;border-radius:10px 10px 4px 4px;margin-bottom:-4px;z-index:1}
.mix .jar{width:min(21vmin,170px);height:min(24vmin,190px);border-radius:12px 12px 30px 30px;background:var(--c);
  border:min(1.2vmin,10px) solid rgba(0,0,0,.28);box-shadow:inset 0 -14px 0 rgba(0,0,0,.08),0 10px 18px var(--shadowc,rgba(60,40,80,.2));position:relative}
.mix .jar::after{content:"";position:absolute;left:14%;top:12%;width:16%;height:46%;border-radius:20px;background:rgba(255,255,255,.35)}
.mix .bowlwrap{position:relative;display:grid;justify-items:center}
.mix .bowl{position:relative;width:min(44vmin,360px);height:min(24vmin,200px);border-radius:0 0 999px 999px;
  background:#fffdf7;border:min(1.4vmin,11px) solid #8d6e63;border-top-width:min(1.8vmin,14px);overflow:hidden;
  box-shadow:0 12px 20px rgba(60,40,80,.2)}
.mix .fill{position:absolute;left:0;right:0;bottom:0;height:0;overflow:hidden;background:var(--fc,#ccc);transition:height .5s ease,background .4s}
.mix .swirl{position:absolute;left:50%;top:50%;width:300%;aspect-ratio:1;display:none;
  background:conic-gradient(var(--a),var(--b),var(--a),var(--b),var(--a));animation:mixspin 1s linear infinite;filter:blur(10px)}
.mix .swirl.on{display:block}
@keyframes mixspin{from{transform:translate(-50%,-50%) rotate(0)}to{transform:translate(-50%,-50%) rotate(360deg)}}
.mix .q{position:absolute;inset:0;display:grid;place-items:center;font-size:min(16vmin,130px);font-weight:900;color:#fff;
  text-shadow:0 4px 0 rgba(0,0,0,.18);opacity:0;transition:opacity .3s;pointer-events:none}
.mix .q.on{opacity:1}
.mix .blob{position:absolute;width:min(10vmin,80px);height:min(10vmin,80px);border-radius:50%;background:var(--c);
  border:4px solid rgba(0,0,0,.2);z-index:5;pointer-events:none}
.mix .choices{display:flex;justify-content:center;gap:4vmin;padding:2vmin 3vmin 3.5vmin;min-height:min(28vmin,210px)}
.mix .sw{width:min(22vmin,170px);height:min(22vmin,170px);border-radius:50%;background:var(--c);border:min(1.4vmin,11px) solid rgba(0,0,0,.25);
  box-shadow:0 8px 0 rgba(0,0,0,.18),0 14px 20px rgba(60,40,80,.18);animation:swin .45s cubic-bezier(.3,1.6,.5,1) backwards}
.mix .sw:nth-child(2){animation-delay:.1s}.mix .sw:nth-child(3){animation-delay:.2s}
.mix .sw:active{transform:translateY(6px);box-shadow:0 2px 0 rgba(0,0,0,.18)}
@keyframes swin{from{transform:scale(0)}}
`;
    document.head.appendChild(s);
  }

  function clearIdle() { clearTimeout(idleT); idleT = null; }

  async function round() {
    const my = ++gen; clearIdle();
    const P = pool(); let i;
    do { i = Math.floor(Math.random() * P.length); } while (P.length > 1 && i === last);
    last = i;
    const [a, b, r] = P[i], key = a + '_' + b;
    const flip = Math.random() < 0.5, left = flip ? b : a, right = flip ? a : b;
    const poured = {}; let n = 0, locked = false, mixed = false;

    el.innerHTML = '<div class="mix"><div class="top">' +
      potHtml(left) + '<div class="bowlwrap"><div class="bowl"><div class="fill"><div class="swirl"></div></div><div class="q">?</div></div></div>' + potHtml(right) +
      '</div><div class="choices"></div></div>';
    const root = el.firstChild, bowl = root.querySelector('.bowl'), fill = root.querySelector('.fill'),
      swirl = root.querySelector('.swirl'), q = root.querySelector('.q'), choices = root.querySelector('.choices');
    const pots = root.querySelectorAll('.pot');

    function arm() {
      clearIdle();
      idleT = setTimeout(async () => {
        if (my !== gen || locked) return;
        if (!mixed) { pots.forEach((p) => { if (!p.classList.contains('used')) p.classList.add('hint'); }); await KG.say('mix_tap'); }
        else await KG.say('mix_pick');
        if (my === gen) arm();
      }, 14000);
    }

    async function pour(pot, color, origin) {
      if (poured[color] || my !== gen) return;
      poured[color] = true; n++; arm();
      pot.classList.add('used'); pot.classList.remove('hint');
      KG.sfx.pop(); KG.say('c_' + color);
      const sr = el.getBoundingClientRect(), pr = pot.getBoundingClientRect(), br = bowl.getBoundingClientRect();
      const blob = document.createElement('div'); blob.className = 'blob'; blob.style.setProperty('--c', COL[color]);
      const sz = blob.offsetWidth || 70;
      const sx = (origin ? origin.x - sr.left : pr.left - sr.left + pr.width / 2) - sz / 2,
        sy = origin ? origin.y - sr.top - sz / 2 : pr.top - sr.top + pr.height * 0.2;
      const ex = br.left - sr.left + br.width / 2 - sz / 2, ey = br.top - sr.top + br.height * 0.1;
      blob.style.left = '0'; blob.style.top = '0'; root.appendChild(blob);
      await blob.animate([
        { transform: `translate(${sx}px,${sy}px) scale(1)` },
        { transform: `translate(${(sx + ex) / 2}px,${Math.min(sy, ey) - 70}px) scale(1.15)`, offset: 0.5 },
        { transform: `translate(${ex}px,${ey}px) scale(.8)` }
      ], { duration: 650, easing: 'ease-in', fill: 'forwards' }).finished.catch(() => {});
      blob.remove();
      if (my !== gen) return;
      KG.sfx.splash();
      if (n === 1) { fill.style.setProperty('--fc', COL[color]); fill.style.height = '38%'; return; }
      // second color: swirl, then hide the answer behind a "?"
      mixed = true;
      fill.style.height = '62%';
      swirl.style.setProperty('--a', COL[a]); swirl.style.setProperty('--b', COL[b]); swirl.classList.add('on');
      await KG.wait(1500); if (my !== gen) return;
      swirl.classList.remove('on'); fill.style.setProperty('--fc', '#b0a8bd'); q.classList.add('on');
      showChoices();
    }

    function showChoices() {
      const all = [...new Set(P.map((p) => p[2]))];
      const opts = shuffle([r].concat(shuffle(all.filter((c) => c !== r)).slice(0, 2)));
      choices.innerHTML = '';
      opts.forEach((c) => {
        const bt = document.createElement('button');
        bt.className = 'sw'; bt.style.setProperty('--c', COL[c]); bt.setAttribute('aria-label', c);
        bt.addEventListener('click', () => pick(bt, c));
        choices.appendChild(bt);
      });
      KG.say('mix_pick'); arm();
    }

    async function pick(bt, c) {
      if (locked || my !== gen) return;
      arm();
      if (c !== r) {
        KG.sfx.wobble();
        bt.animate([{ transform: 'rotate(0)' }, { transform: 'rotate(-12deg)' }, { transform: 'rotate(10deg)' },
          { transform: 'rotate(-6deg)' }, { transform: 'rotate(0)' }], { duration: 500 });
        if (await KG.say('c_' + c)) await KG.say('fb_try');
        return;
      }
      locked = true; clearIdle();
      choices.querySelectorAll('.sw').forEach((s) => { if (s !== bt) s.style.opacity = '.25'; });
      KG.sfx.chime(); KG.confetti(24);
      q.classList.remove('on'); fill.style.setProperty('--fc', COL[r]);
      bowl.animate([{ transform: 'scale(1)' }, { transform: 'scale(1.1)' }, { transform: 'scale(1)' }], { duration: 500 });
      await KG.say('mix_win_' + key); if (my !== gen) return;
      await KG.wait(900); if (my !== gen) return;
      round();
    }

    pots.forEach((p) => {
      let sx = 0, sy = 0, ghost = null, id = null, off = { x: 0, y: 0 };
      const overBowl = (x, y) => {
        const b = bowl.getBoundingClientRect(), pad = 40;
        return x > b.left - pad && x < b.right + pad && y > b.top - pad * 2 && y < b.bottom + pad;
      };
      p.addEventListener('pointerdown', (e) => {
        if (p.classList.contains('used') || id !== null) return;
        id = e.pointerId; sx = e.clientX; sy = e.clientY; p.setPointerCapture(id); arm();
      });
      p.addEventListener('pointermove', (e) => {
        if (e.pointerId !== id) return;
        if (!ghost && Math.hypot(e.clientX - sx, e.clientY - sy) > 10) {
          const r = p.getBoundingClientRect();
          off = { x: sx - (r.left + r.width / 2), y: sy - (r.top + r.height / 2) };
          ghost = p.cloneNode(true); ghost.classList.add('ghost'); ghost.classList.remove('hint');
          ghost.style.width = r.width + 'px'; root.appendChild(ghost);
          p.style.visibility = 'hidden'; p.classList.remove('hint');
          KG.sfx.pop(); KG.say('c_' + p.dataset.c);
        }
        if (ghost) {
          const sr = el.getBoundingClientRect(), gw = ghost.offsetWidth, gh = ghost.offsetHeight;
          ghost.style.left = (e.clientX - off.x - sr.left - gw / 2) + 'px';
          ghost.style.top = (e.clientY - off.y - sr.top - gh / 2) + 'px';
          const over = overBowl(e.clientX, e.clientY);
          ghost.classList.toggle('tilt', over); bowl.classList.toggle('over', over);
        }
      });
      const end = (e) => {
        if (e.pointerId !== id) return;
        id = null; bowl.classList.remove('over');
        if (!ghost) { pour(p, p.dataset.c); return; }   // plain tap
        const g = ghost; ghost = null;
        const gr = g.getBoundingClientRect();
        if (e.type !== 'pointercancel' && overBowl(e.clientX, e.clientY)) {
          g.remove(); p.style.visibility = '';
          pour(p, p.dataset.c, { x: gr.left + gr.width / 2, y: gr.top + gr.height * 0.25 });
        } else {   // dropped elsewhere: slide back home
          const pr = p.getBoundingClientRect();
          g.animate([{ transform: 'none' }, { transform: `translate(${pr.left - gr.left}px,${pr.top - gr.top}px)` }],
            { duration: 280, easing: 'ease-out' }).finished.catch(() => {}).then(() => { g.remove(); p.style.visibility = ''; });
        }
      };
      p.addEventListener('pointerup', end); p.addEventListener('pointercancel', end);
    });
    arm();
    await KG.say('mix_ask_' + key); if (my !== gen) return;
    await KG.say('mix_tap'); if (my !== gen || n > 0) return;
    pots.forEach((p) => { if (!p.classList.contains('used')) p.classList.add('hint'); });
  }

  function potHtml(c) {
    return '<button class="pot" data-c="' + c + '" aria-label="' + c + '" style="--c:' + COL[c] + '"><div class="lid"></div><div class="jar"></div></button>';
  }

  KG.games.mix = {
    id: 'mix', nameLine: 'game_mix', color: '#ce93d8', dark: '#9c64a6', icon: ICON,
    howto: {
      sv: 'Två färgburkar och en skål. Barnet trycker på burkarna så hälls färgerna i skålen. Resultatet göms bakom ett frågetecken – barnet väljer rätt färg bland tre. Fel svar gungar försiktigt och man får prova igen. Nivå 2 (i den här panelen) lägger till rosa, ljusblått och brunt.',
      en: 'Two paint jars and a bowl. The child taps the jars to pour the colors into the bowl. The result is hidden behind a question mark – the child picks the right color from three. A wrong answer wobbles gently and they try again. Level 2 (in this panel) adds pink, light blue and brown.'
    },
    start(root) { el = root; injectCss(); last = -1; round(); },
    stop() { gen++; clearIdle(); }
  };
})();
