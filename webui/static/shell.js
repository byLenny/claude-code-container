/* Single-page shell: tabs for the dashboard, file manager, editors and
   terminals; navigation rail (a drawer on phones); pop-out to a separate
   browser window and dock back. Tabs persist in localStorage. */
(function () {
  'use strict';
  var STORE = 'cd.tabs';
  var terminalOn = document.body.dataset.terminal === '1';
  var popParam = new URLSearchParams(location.search).get('pop');
  var pop = popParam ? JSON.parse(popParam) : null;
  var chan = 'BroadcastChannel' in window ? new BroadcastChannel('cd-shell') : null;

  var $ = function (id) { return document.getElementById(id); };
  var tabsEl = $('tabs'), panelsEl = $('panels'), railEl = $('rail');

  /* tab = {id, kind, title, path?, session?, folder?}; id is unique per thing opened */
  var tabs = [{ id: 'dashboard', kind: 'dashboard', title: 'Dashboard' }];
  var active = 'dashboard';
  var live = {};   // id -> {panel, handle, dirty}
  var shellData = { terminals: [], repos: [] };

  function basename(p) { return p.split('/').pop() || p; }
  function specFor(kind, arg, extra) {
    var spec = Object.assign({ kind: kind }, extra || {});
    if (kind === 'files') { spec.id = 'files'; spec.title = 'Files'; spec.path = spec.path || ''; }
    if (kind === 'edit') { spec.id = 'edit:' + arg; spec.path = arg; spec.title = basename(arg); }
    if (kind === 'term') { spec.id = 'term:' + arg; spec.session = arg; spec.title = arg; }
    return spec;
  }
  var find = function (id) { return tabs.filter(function (t) { return t.id === id; })[0]; };

  function save() {
    if (pop) { return; }
    localStorage.setItem(STORE, JSON.stringify({ active: active, tabs: tabs.slice(1) }));
  }

  /* ---------- panels ---------- */
  function ensurePanel(tab) {
    if (tab.id === 'dashboard' || live[tab.id]) { return; }
    var panel = document.createElement('section');
    panel.className = 'tabpanel' + (tab.kind === 'term' ? ' flex' : '');
    panel.setAttribute('role', 'tabpanel');
    panelsEl.append(panel);
    var rec = { panel: panel, handle: null, dirty: false };
    live[tab.id] = rec;
    if (tab.kind === 'files') {
      rec.handle = Panels.files(panel, {
        path: tab.path,
        onPath: function (p) { tab.path = p; save(); pushNav(); },
        openFile: function (p) { openTab(specFor('edit', p)); },
        openTerminal: terminalOn ? function (p) { openTerminalAt(p); } : null,
        onGone: closeTabsUnder,
      });
    } else if (tab.kind === 'edit') {
      rec.handle = Panels.editor(panel, {
        path: tab.path,
        isActive: function () { return active === tab.id; },
        onDirty: function (d) { rec.dirty = d; renderTabs(); },
        onSaved: function () { /* files list refreshes when shown */ },
      });
    } else if (tab.kind === 'term') {
      rec.handle = Panels.terminal(panel, { session: tab.session, folder: tab.folder });
    }
  }

  function destroyPanel(id) {
    var rec = live[id];
    if (!rec) { return; }
    if (rec.handle) { rec.handle.destroy(); }
    rec.panel.remove();
    delete live[id];
  }

  /* ---------- tab strip ---------- */
  function glyph(kind) { return { dashboard: '▦', files: '🗀', edit: '✎', term: '⌨' }[kind]; }

  function renderTabs() {
    tabsEl.textContent = '';
    tabs.forEach(function (tab, i) {
      var node = document.createElement('div');
      node.className = 'stab' + (tab.id === active ? ' active' : '');
      node.setAttribute('role', 'tab');
      node.setAttribute('aria-selected', tab.id === active ? 'true' : 'false');
      node.title = tab.kind === 'edit' ? '/workspace/' + tab.path : tab.title;
      var label = document.createElement('span');
      label.className = 't';
      label.textContent = glyph(tab.kind) + ' ' + tab.title;
      node.append(label);
      if (live[tab.id] && live[tab.id].dirty) {
        var dot = document.createElement('span');
        dot.className = 'dirty'; dot.textContent = '●';
        node.append(dot);
      }
      if (tab.id !== 'dashboard') {
        var out = document.createElement('button');
        out.type = 'button'; out.className = 'pop'; out.textContent = '⇱'; out.title = 'Open in its own browser tab';
        out.addEventListener('click', function (e) { e.stopPropagation(); popOut(tab.id); });
        var x = document.createElement('button');
        x.type = 'button'; x.textContent = '✕'; x.title = 'Close';
        x.addEventListener('click', function (e) { e.stopPropagation(); closeTab(tab.id); });
        node.append(out, x);
        node.draggable = !pop;
        node.addEventListener('dragstart', function (e) { e.dataTransfer.setData('text/x-tab', tab.id); });
        node.addEventListener('dragover', function (e) { if (e.dataTransfer.types.indexOf('text/x-tab') >= 0) { e.preventDefault(); node.classList.add('dragover'); } });
        node.addEventListener('dragleave', function () { node.classList.remove('dragover'); });
        node.addEventListener('drop', function (e) {
          e.preventDefault(); node.classList.remove('dragover');
          var from = find(e.dataTransfer.getData('text/x-tab'));
          if (!from || from === tab) { return; }
          tabs.splice(tabs.indexOf(from), 1);
          tabs.splice(tabs.indexOf(tab), 0, from);
          renderTabs(); save();
        });
      }
      node.addEventListener('click', function () { activate(tab.id); });
      node.addEventListener('auxclick', function (e) { if (e.button === 1 && tab.id !== 'dashboard') { e.preventDefault(); closeTab(tab.id); } });
      tabsEl.append(node);
      if (tab.id === active) { node.scrollIntoView({ block: 'nearest', inline: 'nearest' }); }
    });
    renderRail();
  }

  function activate(id, fromHistory) {
    var tab = find(id);
    if (!tab) { return; }
    active = id;
    ensurePanel(tab);
    var dashPanel = $('p-dashboard');
    if (dashPanel) { dashPanel.classList.toggle('active', id === 'dashboard'); }
    Object.keys(live).forEach(function (k) { live[k].panel.classList.toggle('active', k === id); });
    renderTabs();
    save();
    if (live[id] && live[id].handle) { live[id].handle.show(); }
    document.title = (id === 'dashboard' ? '' : tab.title + ' – ') + 'claude-dev';
    document.body.classList.remove('drawer');
    if (!fromHistory) { pushNav(); }
  }

  function openTab(spec) {
    var existing = find(spec.id);
    if (!existing) { tabs.push(spec); existing = spec; }
    activate(existing.id);
    if (spec.kind === 'term') { setTimeout(loadShell, 2500); }
  }

  function closeTab(id, force) {
    var tab = find(id);
    if (!tab || id === 'dashboard') { return; }
    if (!force && live[id] && live[id].dirty && !confirm('Discard unsaved changes to ' + tab.title + '?')) { return; }
    var i = tabs.indexOf(tab);
    tabs.splice(i, 1);
    destroyPanel(id);
    if (pop) { window.close(); return; }
    if (active === id) { activate((tabs[i - 1] || tabs[0]).id); } else { renderTabs(); save(); }
  }

  function closeTabsUnder(path) {
    tabs.slice().forEach(function (t) {
      if (t.kind === 'edit' && (t.path === path || t.path.indexOf(path + '/') === 0) && !(live[t.id] && live[t.id].dirty)) { closeTab(t.id, true); }
    });
  }

  function openTerminalAt(relPath) {
    var name = (basename(relPath) || 'main').replace(/[^A-Za-z0-9_-]/g, '-');
    openTab(specFor('term', name, { folder: '/workspace' + (relPath ? '/' + relPath : '') }));
  }

  /* ---------- pop-out and dock ---------- */
  function popOut(id) {
    var tab = find(id), rec = live[id];
    if (!tab) { return; }
    var go = function () {
      var win = window.open('/?pop=' + encodeURIComponent(JSON.stringify(tab)), '_blank');
      if (win) { closeTab(id, true); }
    };
    if (rec && rec.dirty && rec.handle.save) { rec.handle.save().then(go); } else { go(); }
  }

  function dock() {
    var tab = tabs[0], rec = live[tab.id];
    var finish = function () {
      var spec = JSON.stringify(tab);
      localStorage.setItem('cd.dock', spec);
      if (chan) { chan.postMessage({ type: 'dock', spec: spec }); }
      window.close();
      setTimeout(function () { location.href = '/'; }, 400);   // window.close() was refused
    };
    if (rec && rec.dirty && rec.handle.save) { rec.handle.save().then(finish); } else { finish(); }
  }

  function takeDocked() {
    var raw = localStorage.getItem('cd.dock');
    if (!raw || pop) { return; }
    localStorage.removeItem('cd.dock');
    openTab(JSON.parse(raw));
  }
  if (chan) { chan.onmessage = function (e) { if (e.data && e.data.type === 'dock' && !pop) { takeDocked(); } }; }

  /* ---------- rail ---------- */
  function item(label, onclick, opts) {
    opts = opts || {};
    var row = document.createElement('div');
    row.className = 'item' + (opts.on ? ' on' : '') + (opts.sub ? ' sub' : '');
    var a = document.createElement('a');
    a.textContent = label;
    a.addEventListener('click', onclick);
    row.append(a);
    if (opts.extra) { row.append(opts.extra); }
    return row;
  }
  function heading(text) { var h = document.createElement('h4'); h.textContent = text; return h; }
  function jump(sectionId) {
    activate('dashboard');
    var node = document.getElementById(sectionId);
    if (node && node.tagName === 'DETAILS') { node.open = true; }
    if (node) { node.scrollIntoView(); }
  }

  function renderRail() {
    railEl.textContent = '';
    var open = function (id) { return id === active; };
    railEl.append(item('▦ Dashboard', function () { activate('dashboard'); }, { on: open('dashboard') }));
    ['repos:Repos', terminalOn ? 'terminals:Terminals' : '', 'settings:Settings'].forEach(function (s) {
      if (!s || !document.getElementById(s.split(':')[0])) { return; }
      railEl.append(item(s.split(':')[1], function () { jump(s.split(':')[0]); }, { sub: true }));
    });
    railEl.append(item('🗀 Files', function () { openTab(specFor('files')); }, { on: open('files') }));

    if (terminalOn) {
      railEl.append(heading('Terminals'));
      shellData.terminals.forEach(function (name) {
        railEl.append(item('⌨ ' + name, function () { openTab(specFor('term', name)); }, { on: open('term:' + name) }));
      });
      railEl.append(item('＋ New terminal…', newTerminal));
    }
    if (shellData.repos.length) {
      railEl.append(heading('Repos'));
      shellData.repos.forEach(function (repo) {
        var t = document.createElement('button');
        t.type = 'button'; t.className = 'quiet'; t.textContent = '⌨'; t.title = 'Terminal in ' + repo;
        t.addEventListener('click', function () { openTerminalAt(repo); });
        railEl.append(item(repo, function () { openFilesAt(repo); }, { extra: terminalOn ? t : null }));
      });
    }
  }

  function openFilesAt(path) {
    var tab = find('files');
    if (tab) { tab.path = path; destroyPanel('files'); } else { tab = specFor('files', null, { path: path }); tabs.push(tab); }
    activate('files');
  }

  function newTerminal() {
    var name = prompt('Terminal session name (letters, digits, - and _):', '');
    if (name === null) { return; }
    name = name.replace(/[^A-Za-z0-9_-]/g, '') || 'session-' + Math.random().toString(16).slice(2, 8);
    openTab(specFor('term', name));
  }

  function loadShell() {
    return fetch('/api/shell', { cache: 'no-store' }).then(function (r) { return r.ok ? r.json() : null; }).then(function (d) {
      if (d) { shellData = d; renderRail(); }
    }).catch(function () { /* restarting */ });
  }

  /* ---------- "+" menu ---------- */
  var plus = $('plus'), menu = $('plus-menu');
  function menuItem(label, fn) {
    var b = document.createElement('button');
    b.type = 'button'; b.textContent = label;
    b.addEventListener('click', function () { menu.hidden = true; fn(); });
    menu.append(b);
  }
  plus.addEventListener('click', function (e) {
    e.stopPropagation();
    if (!menu.hidden) { menu.hidden = true; return; }
    menu.textContent = '';
    menuItem('🗀 Files', function () { openTab(specFor('files')); });
    if (terminalOn) {
      menuItem('⌨ New terminal…', newTerminal);
      shellData.terminals.forEach(function (n) { menuItem('⌨ ' + n, function () { openTab(specFor('term', n)); }); });
    }
    menu.hidden = false;
  });
  document.addEventListener('click', function () { menu.hidden = true; });

  /* ---------- drawer (phones) ---------- */
  $('menu').addEventListener('click', function () { document.body.classList.toggle('drawer'); });
  $('backdrop').addEventListener('click', function () { document.body.classList.remove('drawer'); });

  /* ---------- dashboard tab behaviour ---------- */
  var dash = $('live');

  document.addEventListener('click', function (e) {
    var t = e.target.closest('[data-open]');
    if (t && dash.contains(t)) {
      if (t.dataset.open === 'files') { openFilesAt(t.dataset.path); }
      if (t.dataset.open === 'term') { openTab(specFor('term', t.dataset.session, { folder: t.dataset.folder })); }
      return;
    }
    var o = e.target.closest('a.open-terminal');
    if (o && dash.contains(o) && !e.ctrlKey && !e.metaKey && !e.shiftKey && e.button === 0) {
      e.preventDefault();
      openTab(specFor('term', o.dataset.session));
    }
  });

  document.addEventListener('submit', function (e) {
    var form = e.target;
    if (!dash.contains(form)) { return; }
    var message = form.dataset.confirm;
    if (message && !window.confirm(message)) { e.preventDefault(); return; }
    var action = new URL(form.action, location.href).pathname;
    // Update/sync results are full pages; everything else just redirects back here.
    if (/^\/(update|agent-config)\//.test(action)) { return; }
    e.preventDefault();
    fetch(form.action, { method: 'POST', body: new FormData(form), redirect: 'manual' })
      .then(function () { return Promise.all([refreshDashboard(true), loadShell()]); });
  });

  function busy() {
    var a = document.activeElement;
    if (a && dash.contains(a) && /^(INPUT|TEXTAREA|SELECT)$/.test(a.tagName)) { return true; }
    if (dash.querySelector('.sel:checked')) { return true; }   // keep a selection while the list refreshes
    return Array.prototype.some.call(dash.querySelectorAll('textarea, input[type=text]'), function (n) { return n.value; });
  }

  function refreshDashboard(force) {
    if (!force && (document.hidden || busy())) { return Promise.resolve(); }
    return fetch('/dashboard', { cache: 'no-store' }).then(function (r) {
      if (!r.ok) { throw new Error(r.status); }
      return r.text();
    }).then(function (html) {
      if (!force && busy()) { return; }
      var next = new DOMParser().parseFromString('<main>' + html + '</main>', 'text/html').body.firstChild;
      dash.querySelectorAll('details[data-key]').forEach(function (old) {
        var m = next.querySelector('details[data-key="' + CSS.escape(old.dataset.key) + '"]');
        if (m) { m.open = old.open; }
      });
      var scroller = $('p-dashboard'), top = scroller.scrollTop;
      dash.replaceChildren.apply(dash, Array.prototype.slice.call(next.childNodes));
      scroller.scrollTop = top;
    }).catch(function () { /* container restarting; next tick */ });
  }

  /* ---------- bulk actions and trust ---------- */
  var allSel = function () { return Array.prototype.map.call(dash.querySelectorAll('.sel'), function (n) { return n.value; }); };
  var chosen = function () { return Array.prototype.map.call(dash.querySelectorAll('.sel:checked'), function (n) { return n.value; }); };

  function updateSelection() {
    var n = chosen().length, total = allSel().length;
    var label = $('sel-count'), master = $('sel-all');
    if (label) { label.textContent = n ? n + ' selected' : 'All'; }
    if (master) { master.checked = n > 0 && n === total; master.indeterminate = n > 0 && n < total; }
  }
  dash.addEventListener('change', function (e) {
    if (e.target.id === 'sel-all') {
      Array.prototype.forEach.call(dash.querySelectorAll('.sel'), function (b) { b.checked = e.target.checked; });
    }
    if (e.target.id === 'sel-all' || e.target.classList.contains('sel')) { updateSelection(); }
  });

  var ING = { start: 'Starting', stop: 'Stopping', restart: 'Restarting', pull: 'Pulling', remove: 'Removing' };
  var VERB = { start: 'Started', stop: 'Stopped', restart: 'Restarted', pull: 'Pulled', remove: 'Removed' };
  document.addEventListener('click', function (e) {
    var t = e.target.closest('[data-trust]');
    if (t && dash.contains(t)) {
      t.disabled = true;
      addSay('Trusting ' + t.dataset.trust + '\u2026');
      postJSON('/repos/' + encodeURIComponent(t.dataset.trust) + '/trust', {})
        .then(function () { addSay('Trusted ' + t.dataset.trust + '; its server is restarting.'); return refreshDashboard(true); })
        .catch(function (err) { addSay(err.message, true); t.disabled = false; });
      return;
    }
    var b = e.target.closest('[data-bulk]');
    if (!b || !dash.contains(b)) { return; }
    var action = b.dataset.bulk, names = chosen(), everything = names.length === 0;
    if (everything) {
      if (action === 'remove') { addSay('Tick the repos to remove first.', true); return; }
      names = allSel();
    }
    var what = names.length + ' repo' + (names.length === 1 ? '' : 's');
    if ((action === 'stop' || action === 'restart' || action === 'remove') &&
        !confirm(action.charAt(0).toUpperCase() + action.slice(1) + ' ' + what + (action === 'remove' ? '? Their folders are left untouched.' : '? Every session in them is interrupted.'))) { return; }
    addSay(ING[action] + ' ' + what + '\u2026');
    postJSON('/repos/bulk', { action: action, names: names }).then(function (d) {
      var failed = d.results.filter(function (r) { return !r.ok; });
      addSay(VERB[action] + ' ' + (d.results.length - failed.length) + ' of ' + d.results.length + '.' +
        (failed.length ? ' Failed: ' + failed.map(function (r) { return r.name + (r.message ? ' (' + r.message + ')' : ''); }).join(', ') : ''), failed.length > 0);
      return refreshDashboard(true).then(function () {
        failed.forEach(function (r) {
          var box = dash.querySelector('.sel[value="' + CSS.escape(r.name) + '"]');
          if (box) { box.checked = true; }
        });
        updateSelection();
        loadShell();
      });
    }).catch(function (err) { addSay(err.message, true); });
  });

  /* ---------- Back / Forward ----------
     The browser's Back button walks through tabs and folders instead of
     leaving the app. The first history entry is a guard: Back onto it shows a
     notice and needs a second press within 3s to actually leave, so a stray
     swipe or click can't throw the page away (and with unsaved editors the
     browser's own leave-page prompt follows). */
  var toastEl = document.createElement('div');
  toastEl.id = 'toast';
  toastEl.hidden = true;
  document.body.append(toastEl);
  var toastTimer = null, exitArmed = false;
  function toast(text) {
    toastEl.textContent = text;
    toastEl.hidden = false;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(function () { toastEl.hidden = true; exitArmed = false; }, 3000);
  }

  function navState() {
    var tab = find(active);
    return { cd: 'app', tab: active, path: tab && tab.kind === 'files' ? tab.path : undefined };
  }
  function pushNav() {
    var now = navState(), cur = history.state;
    if (cur && cur.cd === 'app' && cur.tab === now.tab && cur.path === now.path) { return; }
    history.pushState(now, '');
  }

  function initHistory() {
    if (!history.state || !history.state.cd) {     // fresh load; a reload keeps its entries
      history.replaceState({ cd: 'root' }, '');
      history.pushState(navState(), '');
    }
    window.addEventListener('popstate', function (e) {
      var st = e.state;
      if (!st || st.cd === 'root') {
        if (exitArmed) { exitArmed = false; history.back(); return; }   // second Back: really leave
        exitArmed = true;
        history.pushState(navState(), '');
        var dirty = Object.keys(live).some(function (k) { return live[k].dirty; });
        toast(dirty ? 'Unsaved changes \u2014 press Back again to leave' : 'Press Back again to leave');
        return;
      }
      exitArmed = false;
      var tab = find(st.tab) || tabs[0];
      if (tab.kind === 'files' && st.path !== undefined && st.path !== tab.path) {
        tab.path = st.path;
        if (live.files && live.files.handle) { live.files.handle.goto(st.path); }
      }
      activate(tab.id, true);
      if (tab.id !== st.tab) { history.replaceState(navState(), ''); }   // that tab was closed meanwhile
    });
  }

  /* ---------- add by link ---------- */
  var addForm = $('add-form'), addInput = $('add-input'), addMsg = $('add-msg'), picker = $('org-picker');
  var pollTimer = null;

  function addSay(text, bad) { addMsg.textContent = text || ''; addMsg.className = bad ? 'bad' : 'muted'; }

  function pollWhilePending() {
    clearTimeout(pollTimer);
    var tick = function () {
      refreshDashboard(true).then(function () {
        if (dash.querySelector('[data-pending="1"]')) { pollTimer = setTimeout(tick, 2500); } else { loadShell(); }
      });
    };
    pollTimer = setTimeout(tick, 800);
  }

  function postJSON(url, body) {
    return fetch(url, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) })
      .then(function (r) { return r.json().catch(function () { return {}; }).then(function (d) { if (!r.ok) { throw new Error(d.error || r.statusText); } return d; }); });
  }

  function started(d) {
    var n = d.started.length;
    addSay(n ? 'Adding ' + n + ' repo' + (n === 1 ? '' : 's') + '\u2026' : 'Already being added.');
    picker.hidden = true; picker.textContent = '';
    refreshDashboard(true);
    pollWhilePending();
  }

  function showPicker(d) {
    picker.textContent = '';
    picker.hidden = false;
    var todo = d.repos.filter(function (r) { return !r.present; });
    var head = document.createElement('div');
    head.className = 'picker-head';
    var title = document.createElement('strong');
    title.textContent = d.owner + ' \u2014 ' + d.repos.length + ' repos' + (d.repos.length - todo.length ? ' (' + (d.repos.length - todo.length) + ' already here)' : '');
    var filter = document.createElement('input');
    filter.type = 'text'; filter.placeholder = 'Filter\u2026'; filter.setAttribute('aria-label', 'Filter repos');
    head.append(title, filter);
    var list = document.createElement('div');
    list.className = 'picker-list';
    var boxes = [];
    d.repos.forEach(function (r) {
      var label = document.createElement('label');
      label.className = 'picker-row';
      var cb = document.createElement('input');
      cb.type = 'checkbox'; cb.disabled = r.present; cb.dataset.name = r.name; cb.dataset.archived = r.archived ? '1' : '';
      var text = document.createElement('span');
      text.textContent = r.name + (r.private ? ' \uD83D\uDD12' : '') + (r.fork ? ' (fork)' : '') + (r.archived ? ' (archived)' : '') + (r.present ? ' \u2014 already here' : '');
      var desc = document.createElement('small');
      desc.className = 'muted'; desc.textContent = r.description;
      label.append(cb, text, desc);
      label.dataset.search = (r.name + ' ' + r.description).toLowerCase();
      list.append(label);
      boxes.push(cb);
    });
    var go = document.createElement('button');
    go.type = 'button'; go.className = 'primary';
    var count = function () {
      var n = boxes.filter(function (b) { return b.checked; }).length;
      go.textContent = 'Add selected (' + n + ')'; go.disabled = n === 0;
    };
    var visible = function () { return boxes.filter(function (b) { return !b.disabled && !b.dataset.archived && !b.closest('label').hidden; }); };
    var all = document.createElement('button');
    all.type = 'button'; all.textContent = 'Select all shown';
    all.addEventListener('click', function () { visible().forEach(function (b) { b.checked = true; }); count(); });
    var none = document.createElement('button');
    none.type = 'button'; none.textContent = 'Clear';
    none.addEventListener('click', function () { boxes.forEach(function (b) { b.checked = false; }); count(); });
    var cancel = document.createElement('button');
    cancel.type = 'button'; cancel.className = 'quiet'; cancel.textContent = 'Cancel';
    cancel.addEventListener('click', function () { picker.hidden = true; picker.textContent = ''; addSay(''); });
    filter.addEventListener('input', function () {
      var q = filter.value.toLowerCase();
      list.querySelectorAll('label').forEach(function (l) { l.hidden = q && l.dataset.search.indexOf(q) < 0; });
    });
    list.addEventListener('change', count);
    go.addEventListener('click', function () {
      var names = boxes.filter(function (b) { return b.checked; }).map(function (b) { return b.dataset.name; });
      if (names.length > 20 && !confirm('Clone ' + names.length + ' repos from ' + d.owner + '? Each gets its own Claude server.')) { return; }
      go.disabled = true;
      postJSON('/repos/add-selected', { owner: d.owner, names: names }).then(started).catch(function (err) { addSay(err.message, true); go.disabled = false; });
    });
    var bar = document.createElement('div');
    bar.className = 'actions';
    bar.append(go, all, none, cancel);
    picker.append(head, list, bar);
    count();
    addSay('Pick the repos to add. Their owner will be trusted, so they start without the trust prompt.');
  }

  addForm.addEventListener('submit', function (e) {
    e.preventDefault();
    var text = addInput.value.trim();
    if (!text) { return; }
    addSay('Looking\u2026');
    postJSON('/repos/add', { text: text }).then(function (d) {
      addInput.value = '';
      if (d.kind === 'org') { showPicker(d); } else { started(d); }
    }).catch(function (err) { addSay(err.message, true); });
  });

  document.addEventListener('click', function (e) {
    var b = e.target.closest('[data-dismiss-add]');
    if (!b) { return; }
    fetch('/repos/pending/' + encodeURIComponent(b.dataset.dismissAdd) + '/dismiss', { method: 'POST' }).then(function () { refreshDashboard(true); });
  });

  /* ---------- boot ---------- */
  window.addEventListener('beforeunload', function (e) {
    if (Object.keys(live).some(function (k) { return live[k].dirty; })) { e.preventDefault(); e.returnValue = ''; }
  });

  if (pop) {
    document.body.classList.add('pop');
    $('dock').hidden = false;
    $('dock').addEventListener('click', dock);
    tabs = [pop];
    $('p-dashboard').remove();
    activate(pop.id, true);
    $('tabbar').querySelector('#plus').remove();
    initHistory();
  } else {
    try {
      var saved = JSON.parse(localStorage.getItem(STORE) || 'null');
      if (saved) {
        saved.tabs.forEach(function (t) { if (t.kind !== 'term' || terminalOn) { tabs.push(t); } });
        if (find(saved.active)) { active = saved.active; }
      }
    } catch (err) { /* corrupt entry: start fresh */ }
    var wanted = new URLSearchParams(location.search).get('open');
    if (wanted) {
      history.replaceState(null, '', '/');
      var spec = wanted === 'files' ? specFor('files') : null;
      if (spec) { if (!find(spec.id)) { tabs.push(spec); } active = spec.id; }
    }
    activate(active, true);
    initHistory();
    takeDocked();
    setInterval(function () { refreshDashboard(false); loadShell(); }, 15000);
    if (dash.querySelector('[data-pending="1"]')) { pollWhilePending(); }
  }
  renderTabs();
  loadShell();
  // Soft keyboard: Android Chrome can shrink the layout (interactive-widget in the
  // viewport meta); iOS Safari can't, so size the shell to the visual viewport
  // so the terminal's prompt stays above the keyboard, then let xterm refit.
  if (window.visualViewport) {
    var vv = window.visualViewport;
    var fit = function () {
      var kb = window.innerHeight - vv.height - vv.offsetTop > 80;
      document.body.style.height = kb ? vv.height + 'px' : '';
      if (kb) { window.scrollTo(0, 0); }
      document.querySelectorAll('.tabpanel iframe').forEach(function (f) {
        try { f.contentWindow.dispatchEvent(new Event('resize')); } catch (e) { /* cross-origin or not loaded */ }
      });
    };
    vv.addEventListener('resize', fit);
    vv.addEventListener('scroll', fit);
  }
})();
