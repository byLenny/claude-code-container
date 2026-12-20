/* Små spel – core: settings, voice (mp3), synthesized sfx, stars, router, parent panel.
   Games register themselves in KG.games (see games/*.js). */
(function () {
  'use strict';
  const KG = window.KG = { games: {}, lines: {}, state: { lang: 'sv', sound: true, level2: false }, current: 'home' };
  const $ = (s) => document.querySelector(s);
  const stage = $('#stage'), caption = $('#caption');

  /* ---------- settings (best-effort persistence) ---------- */
  try { Object.assign(KG.state, JSON.parse(localStorage.getItem('kg-settings') || '{}')); } catch (e) { /* ignore */ }
  KG.save = () => { try { localStorage.setItem('kg-settings', JSON.stringify(KG.state)); } catch (e) { /* ignore */ } };

  /* ---------- voice: pre-recorded mp3, browser speech as fallback ---------- */
  let cur = null, curDone = null, speakToken = 0;
  KG.stopSpeech = function () {
    speakToken++;
    if (cur) { try { cur.pause(); } catch (e) { /* ignore */ } cur = null; }
    if (window.speechSynthesis) speechSynthesis.cancel();
    if (curDone) { const d = curDone; curDone = null; d(false); }
  };
  function pickVoice(lang) {
    const vs = window.speechSynthesis ? speechSynthesis.getVoices() : [];
    const p = lang.slice(0, 2);
    return vs.find((v) => v.lang.replace('_', '-').toLowerCase() === lang.toLowerCase()) ||
      vs.find((v) => v.lang.toLowerCase().indexOf(p) === 0) || null;
  }
  /** Say a line by id. Resolves true when it finished, false if interrupted. */
  KG.say = function (id) {
    KG.stopSpeech();
    const line = KG.lines[id];
    if (!line) return Promise.resolve(false);
    const lang = KG.state.lang;
    caption.textContent = line[lang];
    if (!KG.state.sound) return Promise.resolve(true);
    const my = speakToken;
    return new Promise((resolve) => {
      let finished = false;
      const fin = (ok) => { if (finished) return; finished = true; if (curDone === fin) curDone = null; resolve(ok); };
      curDone = fin;
      const tts = () => {
        if (my !== speakToken) return fin(false);
        if (!window.speechSynthesis || typeof SpeechSynthesisUtterance === 'undefined') return fin(true);
        const l = lang === 'sv' ? 'sv-SE' : 'en-US';
        const u = new SpeechSynthesisUtterance(line[lang]);
        u.lang = l; u.rate = 0.8;
        const v = pickVoice(l); if (v) u.voice = v;
        u.onend = () => fin(my === speakToken);
        u.onerror = () => fin(true);
        speechSynthesis.speak(u);
      };
      const a = new Audio('audio/' + id + '-' + lang + '.mp3');
      cur = a;
      a.onended = () => fin(my === speakToken);
      a.onerror = tts;
      a.play().catch(tts);
    });
  };
  KG.wait = (ms) => new Promise((r) => setTimeout(r, ms));

  /* ---------- sfx: synthesized, never harsh ---------- */
  let ac = null;
  function ctx() {
    if (!ac) { const C = window.AudioContext || window.webkitAudioContext; if (C) ac = new C(); }
    if (ac && ac.state === 'suspended') ac.resume();
    return ac;
  }
  function tone(f, t0, dur, type, vol, f2) {
    if (!KG.state.sound) return;
    const c = ctx(); if (!c) return;
    const t = c.currentTime + t0, o = c.createOscillator(), g = c.createGain();
    o.type = type || 'sine'; o.frequency.setValueAtTime(f, t);
    if (f2) o.frequency.exponentialRampToValueAtTime(f2, t + dur);
    g.gain.setValueAtTime(0.0001, t);
    g.gain.exponentialRampToValueAtTime(vol || 0.2, t + 0.02);
    g.gain.exponentialRampToValueAtTime(0.0001, t + dur);
    o.connect(g); g.connect(c.destination); o.start(t); o.stop(t + dur + 0.05);
  }
  function noise(t0, dur, vol, freq) {
    if (!KG.state.sound) return;
    const c = ctx(); if (!c) return;
    const n = Math.floor(c.sampleRate * dur), buf = c.createBuffer(1, n, c.sampleRate), d = buf.getChannelData(0);
    for (let i = 0; i < n; i++) d[i] = (Math.random() * 2 - 1) * (1 - i / n);
    const s = c.createBufferSource(), f = c.createBiquadFilter(), g = c.createGain();
    s.buffer = buf; f.type = 'lowpass'; f.frequency.value = freq || 900; g.gain.value = vol || 0.15;
    s.connect(f); f.connect(g); g.connect(c.destination); s.start(c.currentTime + t0);
  }
  KG.sfx = {
    pop() { tone(500, 0, 0.12, 'sine', 0.25, 900); },
    splash() { noise(0, 0.35, 0.18, 1200); tone(300, 0, 0.2, 'sine', 0.12, 160); },
    wobble() { tone(330, 0, 0.14, 'triangle', 0.16, 260); tone(290, 0.14, 0.16, 'triangle', 0.14, 230); },
    chime() { [523, 659, 784, 1047].forEach((f, i) => tone(f, i * 0.09, 0.4, 'sine', 0.2)); },
    star() { [784, 988, 1319].forEach((f, i) => tone(f, i * 0.08, 0.35, 'triangle', 0.18)); },
    jingle() { [523, 659, 784, 659, 784, 1047, 1319].forEach((f, i) => tone(f, i * 0.11, 0.45, 'sine', 0.2)); },
    thud() { tone(140, 0, 0.12, 'sine', 0.3, 70); noise(0, 0.08, 0.1, 400); }
  };
  document.addEventListener('pointerdown', ctx, { passive: true });

  /* ---------- confetti ---------- */
  KG.confetti = function (n) {
    const cols = ['#e53935', '#fdd835', '#1e88e5', '#43a047', '#fb8c00', '#8e24aa', '#f48fb1'];
    for (let i = 0; i < (n || 40); i++) {
      const d = document.createElement('div');
      d.className = 'confetti';
      d.style.left = Math.random() * 100 + 'vw';
      d.style.background = cols[i % cols.length];
      d.style.setProperty('--x', (Math.random() * 160 - 80) + 'px');
      d.style.setProperty('--r', (360 + Math.random() * 720) + 'deg');
      d.style.setProperty('--t', (1.8 + Math.random() * 1.4) + 's');
      d.style.animationDelay = Math.random() * 0.4 + 's';
      document.body.appendChild(d);
      setTimeout(() => d.remove(), 4000);
    }
  };

  /* ---------- router ---------- */
  const homeBtn = $('#home');
  KG.go = function (id) {
    const prev = KG.games[KG.current];
    if (prev && prev.stop) prev.stop();
    KG.stopSpeech();
    caption.textContent = '';
    stage.innerHTML = '';
    KG.current = id;
    const inGame = id !== 'home';
    homeBtn.hidden = !inGame;
    if (inGame) KG.games[id].start(stage); else renderHome();
  };
  homeBtn.addEventListener('click', () => { KG.sfx.pop(); KG.go('home'); });

  function renderHome() {
    const wrap = document.createElement('div');
    wrap.className = 'home';
    Object.values(KG.games).forEach((g) => {
      const b = document.createElement('button');
      b.className = 'card';
      b.style.setProperty('--c', g.color); b.style.setProperty('--d', g.dark);
      b.setAttribute('aria-label', (KG.lines[g.nameLine] || {})[KG.state.lang] || g.id);
      b.innerHTML = g.icon;
      b.addEventListener('click', () => { KG.sfx.pop(); KG.go(g.id); });
      wrap.appendChild(b);
    });
    stage.appendChild(wrap);
  }

  /* ---------- parent corner: 2-second press on the gear ---------- */
  const gear = $('#gear'), panel = $('#parent');
  let holdTimer = null;
  const UI = {
    sv: { title: 'Föräldrapanel', lang: 'Språk', sound: 'Ljud', on: 'På', off: 'Av', lvl: 'Blanda färger: nivå 2 (rosa, ljusblått, brunt)',
      how: 'Så spelar man', close: 'Stäng',
      note: 'Allt som sägs är förinspelade mp3-filer. Texten längst ner visar vad som sägs. Det finns inga poäng eller tider – fel svar gör bara att man får prova igen.' },
    en: { title: 'Parent panel', lang: 'Language', sound: 'Sound', on: 'On', off: 'Off', lvl: 'Mix colors: level 2 (pink, light blue, brown)',
      how: 'How to play', close: 'Close',
      note: 'Everything spoken is a pre-recorded mp3. The text at the bottom shows what is being said. There are no scores or timers – a wrong answer just means trying again.' }
  };
  function openPanel() {
    KG.stopSpeech();
    const t = UI[KG.state.lang];
    const seg = (on, id, label) => '<button class="seg' + (on ? ' on' : '') + '" data-a="' + id + '">' + label + '</button>';
    let h = '<div class="sheet"><h2>' + t.title + '</h2>';
    h += '<h3>' + t.lang + '</h3><div class="row">' + seg(KG.state.lang === 'sv', 'sv', '🇸🇪 Svenska') + seg(KG.state.lang === 'en', 'en', '🇬🇧 English') + '</div>';
    h += '<h3>' + t.sound + '</h3><div class="row">' + seg(KG.state.sound, 'son', t.on) + seg(!KG.state.sound, 'soff', t.off) + '</div>';
    h += '<h3>' + t.lvl + '</h3><div class="row">' + seg(KG.state.level2, 'l2on', t.on) + seg(!KG.state.level2, 'l2off', t.off) + '</div>';
    h += '<h3>' + t.how + '</h3><ul>';
    Object.values(KG.games).forEach((g) => { h += '<li><b>' + ((KG.lines[g.nameLine] || {})[KG.state.lang] || g.id) + ':</b> ' + g.howto[KG.state.lang] + '</li>'; });
    h += '</ul><p>' + t.note + '</p><button class="close" data-a="close">' + t.close + '</button></div>';
    panel.innerHTML = h; panel.hidden = false;
  }
  panel.addEventListener('click', (e) => {
    const a = e.target.dataset && e.target.dataset.a;
    if (e.target === panel || a === 'close') { panel.hidden = true; KG.go(KG.current); return; }
    if (!a) return;
    if (a === 'sv' || a === 'en') KG.state.lang = a;
    if (a === 'son' || a === 'soff') KG.state.sound = a === 'son';
    if (a === 'l2on' || a === 'l2off') KG.state.level2 = a === 'l2on';
    KG.save(); openPanel();
  });
  function holdStart(e) {
    e.preventDefault(); gear.classList.add('holding');
    holdTimer = setTimeout(() => { gear.classList.remove('holding'); holdTimer = null; openPanel(); }, 2000);
  }
  function holdEnd() { gear.classList.remove('holding'); clearTimeout(holdTimer); holdTimer = null; }
  gear.addEventListener('pointerdown', holdStart);
  ['pointerup', 'pointerleave', 'pointercancel'].forEach((ev) => gear.addEventListener(ev, holdEnd));
  gear.addEventListener('contextmenu', (e) => e.preventDefault());

  /* ---------- boot ---------- */
  KG.start = function () {
    fetch('lines.json').then((r) => r.json()).catch(() => ({})).then((l) => { KG.lines = l; KG.go('home'); });
    if (window.speechSynthesis) speechSynthesis.getVoices();
  };
})();
