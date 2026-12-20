/* Game: Räkna djuren / Count the animals.
   Animals are scattered on the table. Tap each one: it is counted aloud (ett, två, tre ...).
   When all are counted, pick the matching numeral from 3 big buttons. Starts with 1-3 and
   slowly grows to 10 as she answers correctly. No scores, wrong answers just retry. */
(function () {
  'use strict';
  const KG = window.KG;
  const ANIMALS = { cat: '🐱', dog: '🐶', chick: '🐥', fish: '🐟', frog: '🐸', apple: '🍎' };
  const KEYS = Object.keys(ANIMALS);
  const BG = ['#ffe0b2', '#c8e6c9', '#bbdefb', '#f8bbd0', '#fff9c4'];

  const ICON = '<svg viewBox="0 0 200 200"><g font-size="64" text-anchor="middle"><text x="55" y="80">🐱</text><text x="140" y="80">🐥</text><text x="98" y="130">🐸</text></g>' +
    '<g font-family="Nunito,Arial,sans-serif" font-weight="900" font-size="58" text-anchor="middle" fill="#fff" stroke="#388e3c" stroke-width="4" paint-order="stroke"><text x="100" y="188">1 2 3</text></g></svg>';

  let el = null, gen = 0, correct = 0, last = '', idleT = null;
  const shuffle = (a) => { for (let i = a.length - 1; i > 0; i--) { const j = Math.floor(Math.random() * (i + 1)); [a[i], a[j]] = [a[j], a[i]]; } return a; };
  const clearIdle = () => { clearTimeout(idleT); idleT = null; };

  function injectCss() {
    if (document.getElementById('count-css')) return;
    const s = document.createElement('style'); s.id = 'count-css';
    s.textContent = `
.count{height:100%;display:grid;grid-template-rows:1fr auto;position:relative}
.count .field{position:relative;margin:1vmin 3vmin;border-radius:36px;background:var(--bg);box-shadow:inset 0 0 0 6px rgba(255,255,255,.55)}
.count .an{position:absolute;border:0;background:none;padding:0;line-height:1;font-size:min(15vmin,120px);transform:translate(-50%,-50%);
  transition:transform .2s;filter:drop-shadow(0 6px 4px rgba(60,40,80,.2))}
.count .an.done{transform:translate(-50%,-50%) scale(.92);filter:drop-shadow(0 4px 3px rgba(60,40,80,.15)) saturate(.8)}
.count .an.hint{animation:chint .9s ease-in-out infinite}
@keyframes chint{50%{transform:translate(-50%,-50%) scale(1.14)}}
.count .badge{position:absolute;right:-6%;top:-8%;min-width:.5em;padding:0 .22em;border-radius:999px;background:#43a047;color:#fff;
  font:900 .42em/1.3 "Nunito",system-ui,sans-serif;border:.05em solid #fff;animation:cpop .35s cubic-bezier(.3,1.6,.5,1)}
@keyframes cpop{from{transform:scale(0)}}
.count .nums{display:flex;justify-content:center;gap:4vmin;padding:2vmin 3vmin 3vmin;min-height:min(26vmin,190px)}
.count .num{min-width:min(22vmin,170px);height:min(22vmin,170px);border-radius:32px;border:0;background:#fff;color:#3b2f4a;
  font:900 min(15vmin,120px)/1 "Nunito",system-ui,sans-serif;box-shadow:0 8px 0 rgba(0,0,0,.16),0 14px 20px rgba(60,40,80,.18);
  animation:cnin .45s cubic-bezier(.3,1.6,.5,1) backwards}
.count .num:nth-child(2){animation-delay:.1s}.count .num:nth-child(3){animation-delay:.2s}
.count .num:active{transform:translateY(6px);box-shadow:0 2px 0 rgba(0,0,0,.16)}
@keyframes cnin{from{transform:scale(0)}}
`;
    document.head.appendChild(s);
  }

  /** Non-overlapping scatter on a jittered grid; coordinates in percent. */
  function scatter(n) {
    const cols = n <= 4 ? 2 : n <= 6 ? 3 : n <= 8 ? 4 : 5, rows = Math.ceil(n / cols);
    const cells = []; for (let r = 0; r < rows; r++) for (let c = 0; c < cols; c++) cells.push([r, c]);
    return shuffle(cells).slice(0, n).map(([r, c]) => ({
      x: ((c + 0.5) / cols) * 100 + (Math.random() - 0.5) * (40 / cols),
      y: ((r + 0.5) / rows) * 100 + (Math.random() - 0.5) * (40 / rows)
    }));
  }

  async function round() {
    const my = ++gen; clearIdle();
    const max = Math.min(10, 3 + correct);
    const n = 1 + Math.floor(Math.random() * max);
    let key; do { key = KEYS[Math.floor(Math.random() * KEYS.length)]; } while (key === last && KEYS.length > 1);
    last = key;
    el.innerHTML = '<div class="count"><div class="field" style="--bg:' + BG[Math.floor(Math.random() * BG.length)] + '"></div><div class="nums"></div></div>';
    const field = el.querySelector('.field'), nums = el.querySelector('.nums');
    let counted = 0, locked = false;

    function arm() {
      clearIdle();
      idleT = setTimeout(async () => {
        if (my !== gen || locked) return;
        if (counted < n) {
          const nx = field.querySelector('.an:not(.done)'); if (nx) nx.classList.add('hint');
          await KG.say('count_ask_' + key);
        } else await KG.say('count_how');
        if (my === gen) arm();
      }, 15000);
    }

    scatter(n).forEach((p) => {
      const b = document.createElement('button');
      b.className = 'an'; b.textContent = ANIMALS[key]; b.setAttribute('aria-label', key);
      b.style.left = p.x + '%'; b.style.top = p.y + '%';
      b.addEventListener('click', () => {
        if (b.classList.contains('done') || my !== gen) return;
        counted++; b.classList.add('done'); b.classList.remove('hint');
        const bd = document.createElement('span'); bd.className = 'badge'; bd.textContent = counted; b.appendChild(bd);
        KG.sfx.pop(); KG.say('n_' + counted); arm();
        if (counted === n) allCounted();
      });
      field.appendChild(b);
    });

    async function allCounted() {
      await KG.wait(900); if (my !== gen) return;
      let opts = [n];
      const pool = shuffle([1, 2, 3, 4, 5, 6, 7, 8, 9, 10].filter((k) => k !== n && Math.abs(k - n) <= 3 && k <= Math.max(max, 4)));
      opts = opts.concat(pool.slice(0, 2));
      while (opts.length < 3) { const k = 1 + Math.floor(Math.random() * 10); if (!opts.includes(k)) opts.push(k); }
      shuffle(opts).forEach((k) => {
        const bt = document.createElement('button'); bt.className = 'num'; bt.textContent = k;
        bt.addEventListener('click', () => pick(bt, k));
        nums.appendChild(bt);
      });
      KG.say('count_how'); arm();
    }

    async function pick(bt, k) {
      if (locked || my !== gen) return; arm();
      if (k !== n) {
        KG.sfx.wobble();
        bt.animate([{ transform: 'rotate(0)' }, { transform: 'rotate(-10deg)' }, { transform: 'rotate(8deg)' }, { transform: 'rotate(-4deg)' }, { transform: 'rotate(0)' }], { duration: 500 });
        if (await KG.say('n_' + k)) await KG.say('fb_try');
        return;
      }
      locked = true; clearIdle(); correct++;
      nums.querySelectorAll('.num').forEach((x) => { if (x !== bt) x.style.opacity = '.25'; });
      KG.sfx.chime(); KG.confetti(26);
      field.querySelectorAll('.an').forEach((a, i) => a.animate([{ transform: 'translate(-50%,-50%) scale(1)' }, { transform: 'translate(-50%,-70%) scale(1.2)' }, { transform: 'translate(-50%,-50%) scale(1)' }], { duration: 450, delay: i * 70 }));
      await KG.say('count_win_' + n); if (my !== gen) return;
      await KG.wait(900); if (my !== gen) return;
      round();
    }

    arm();
    await KG.say('count_ask_' + key); if (my !== gen) return;
    if (counted === 0) { const f = field.querySelector('.an'); if (f) f.classList.add('hint'); }
  }

  KG.games.count = {
    id: 'count', nameLine: 'game_count', color: '#a5d6a7', dark: '#6fa571', icon: ICON,
    howto: {
      sv: 'Djur ligger utspridda på bordet. Barnet trycker på varje djur och det räknas upp högt (ett, två, tre ...). När alla är räknade väljer barnet rätt siffra bland tre. Spelet börjar med 1–3 djur och går långsamt upp till 10 för varje rätt svar. Fel svar gungar och man får prova igen.',
      en: 'Animals are scattered on the table. The child taps each animal and it is counted aloud (one, two, three ...). When all are counted the child picks the matching number from three. The game starts with 1–3 animals and slowly grows to 10 with each correct answer. A wrong answer wobbles and they try again.'
    },
    start(root) { el = root; injectCss(); last = ''; correct = 0; round(); },
    stop() { gen++; clearIdle(); }
  };
})();
