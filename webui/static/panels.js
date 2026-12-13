/* Panel builders for the single-page shell: file manager, editor, terminal.
   Each takes its container element plus options and returns a small handle
   ({show, destroy, ...}) that shell.js drives. No dependencies; the editor
   lazy-loads vendor/codemirror.js (see ../cm-src). */
(function () {
  'use strict';
  var API = '/files/api/';
  var join = function (a, b) { return a ? a + '/' + b : b; };

  function el(tag, attrs) {
    var node = document.createElement(tag);
    Object.keys(attrs || {}).forEach(function (k) {
      if (k === 'text') { node.textContent = attrs[k]; } else if (k === 'class') { node.className = attrs[k]; } else { node.setAttribute(k, attrs[k]); }
    });
    for (var i = 2; i < arguments.length; i++) { if (arguments[i] != null) { node.append(arguments[i]); } }
    return node;
  }
  function button(label, onclick, cls) {
    var b = el('button', { type: 'button', text: label, class: cls || '' });
    b.addEventListener('click', function (e) { e.stopPropagation(); onclick(); });
    return b;
  }

  function api(name, opts, qs) {
    return fetch(API + name + (qs ? '?' + new URLSearchParams(qs) : ''), opts).then(function (res) {
      return res.json().catch(function () { return null; }).then(function (data) {
        if (!res.ok) { throw new Error((data && data.error) || res.statusText); }
        return data;
      });
    });
  }
  function post(name, body) {
    return api(name, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
  }
  function size(n) {
    if (n == null) { return ''; }
    var u = ['B', 'KB', 'MB', 'GB'], i = 0;
    while (n >= 1024 && i < 3) { n /= 1024; i++; }
    return (i ? n.toFixed(1) : n) + ' ' + u[i];
  }
  function when(t) { return new Date(t * 1000).toLocaleString([], { dateStyle: 'short', timeStyle: 'short' }); }

  /* ---------------- file manager ---------------- */
  function files(root, opts) {
    var cwd = opts.path || '';
    var depth = 0;
    var crumbs = el('div', { class: 'crumbs' });
    var picker = el('input', { type: 'file', multiple: '', hidden: '' });
    var progress = el('div', { class: 'progress' }, el('div'));
    var msg = el('div', { class: 'msg', role: 'status' });
    var rows = el('tbody');
    var wrap = el('div', { class: 'fm' },
      el('div', { class: 'fm-bar' }, crumbs,
        button('Upload files', function () { picker.click(); }, 'primary'),
        button('New file', newFile), button('New folder', newFolder), button('Refresh', load), picker),
      el('div', { class: 'drop', text: 'Drop files here to upload them to the current folder' }),
      progress, msg, el('table', {}, rows));
    root.append(wrap);

    function say(text, cls) { msg.textContent = text || ''; msg.className = 'msg ' + (cls === 'err' ? 'bad' : cls === 'ok' ? 'ok' : ''); }

    function go(path) { cwd = path; say(''); opts.onPath(path); load(); }

    function drawCrumbs() {
      crumbs.textContent = '';
      var add = function (label, path) { var a = el('a', { text: label }); a.addEventListener('click', function () { go(path); }); crumbs.append(a); };
      add('/workspace', '');
      var acc = '';
      cwd.split('/').filter(Boolean).forEach(function (part) { acc = join(acc, part); crumbs.append(' / '); add(part, acc); });
    }

    function cell(cls) {
      var td = el('td', { class: cls || '' });
      for (var i = 1; i < arguments.length; i++) { td.append(arguments[i]); }
      return td;
    }

    function load() {
      drawCrumbs();
      return api('list', {}, { path: cwd }).then(function (data) {
        rows.textContent = '';
        if (cwd) {
          var up = el('a', { text: '📁 ..' });
          up.addEventListener('click', function () { go(cwd.split('/').slice(0, -1).join('/')); });
          rows.append(el('tr', {}, cell('name', up), cell('meta'), cell('meta mt'), cell()));
        }
        if (!data.entries.length) { rows.append(el('tr', {}, el('td', { class: 'muted', text: 'Empty folder' }))); }
        data.entries.forEach(function (e) {
          var path = join(cwd, e.name);
          var a = el('a', { text: (e.dir ? '📁 ' : '📄 ') + e.name + (e.link ? ' →' : '') });
          a.addEventListener('click', function () { if (e.dir) { go(path); } else { opts.openFile(path); } });
          var acts = el('div', { class: 'acts' });
          if (!e.dir) {
            acts.append(button('Download', function () { location.href = API + 'download?' + new URLSearchParams({ path: path }); }));
          } else if (opts.openTerminal) {
            acts.append(button('Terminal', function () { opts.openTerminal(path); }));
          }
          acts.append(button('Rename', function () { rename(path); }), button('Delete', function () { remove(path, e); }, 'danger'));
          rows.append(el('tr', {}, cell('name', a), cell('meta', size(e.size)), cell('meta mt', when(e.mtime)), cell('', acts)));
        });
      }).catch(function (err) { say(err.message, 'err'); });
    }

    function rename(path) {
      var to = prompt('New name, or a new path relative to /workspace:', path);
      if (!to || to === path) { return; }
      post('rename', { from: path, to: to.replace(/^\/+/, '') })
        .then(function () { opts.onGone(path); load(); })
        .catch(function (err) { say(err.message, 'err'); });
    }
    function remove(path, e) {
      var what = (e.dir ? 'folder (and everything in it) ' : '') + '"' + e.name + '"';
      if (!confirm('Delete ' + what + '? This cannot be undone.')) { return; }
      post('delete', { path: path })
        .then(function () { say('Deleted ' + e.name, 'ok'); opts.onGone(path); load(); })
        .catch(function (err) { say(err.message, 'err'); });
    }
    function newFile() {
      var n = prompt('New file name:');
      if (!n) { return; }
      post('newfile', { path: join(cwd, n) })
        .then(function () { load(); opts.openFile(join(cwd, n)); })
        .catch(function (err) { say(err.message, 'err'); });
    }
    function newFolder() {
      var n = prompt('New folder name:');
      if (!n) { return; }
      post('mkdir', { path: join(cwd, n) }).then(load).catch(function (err) { say(err.message, 'err'); });
    }

    function upload(list, overwrite) {
      if (!list.length) { return; }
      var fd = new FormData();
      fd.append('path', cwd);
      if (overwrite) { fd.append('overwrite', '1'); }
      list.forEach(function (f) { fd.append('files', f, f.name); });
      var xhr = new XMLHttpRequest();
      xhr.open('POST', API + 'upload');
      progress.style.display = 'block';
      xhr.upload.onprogress = function (e) { if (e.lengthComputable) { progress.firstChild.style.width = (100 * e.loaded / e.total) + '%'; } };
      xhr.onload = function () {
        progress.style.display = 'none'; progress.firstChild.style.width = 0;
        var r = {};
        try { r = JSON.parse(xhr.responseText); } catch (e) { /* not JSON */ }
        if (xhr.status !== 200) { return say(r.error || 'Upload failed (' + xhr.status + ')', 'err'); }
        if (r.skipped && r.skipped.length && confirm('Already exist: ' + r.skipped.join(', ') + '\n\nOverwrite them?')) {
          var clean = function (n) { return n.replace(/[^\w.\-]/g, '_'); };
          return upload(list.filter(function (f) { return r.skipped.indexOf(f.name) >= 0 || r.skipped.indexOf(clean(f.name)) >= 0; }), true);
        }
        say('Uploaded ' + (r.saved || []).length + ' file(s)', 'ok');
        load();
      };
      xhr.onerror = function () { progress.style.display = 'none'; say('Upload failed', 'err'); };
      xhr.send(fd);
    }
    picker.addEventListener('change', function () { upload(Array.prototype.slice.call(picker.files)); picker.value = ''; });
    root.addEventListener('dragenter', function (e) { e.preventDefault(); depth++; wrap.classList.add('dragging'); });
    root.addEventListener('dragleave', function () { if (--depth <= 0) { depth = 0; wrap.classList.remove('dragging'); } });
    root.addEventListener('dragover', function (e) { e.preventDefault(); });
    root.addEventListener('drop', function (e) {
      e.preventDefault(); depth = 0; wrap.classList.remove('dragging');
      upload(Array.prototype.slice.call(e.dataTransfer.files).filter(function (f) { return f.type || f.size; }));
    });

    load();
    return {
      show: load,
      goto: function (path) { cwd = path; say(''); load(); },   // history Back/Forward: no new entry
      destroy: function () {},
    };
  }

  /* ---------------- editor ---------------- */
  var cmLoading = null;
  function loadCM() {
    if (window.CM) { return Promise.resolve(); }
    if (!cmLoading) {
      cmLoading = new Promise(function (resolve, reject) {
        var s = document.createElement('script');
        s.src = '/static/vendor/codemirror.js';
        s.onload = resolve;
        s.onerror = function () { cmLoading = null; reject(new Error('editor failed to load')); };
        document.head.append(s);
      });
    }
    return cmLoading;
  }

  function editor(root, opts) {
    var path = opts.path;
    var dirty = false, ed = null, dead = false;
    var status = el('span', { class: 'status' });
    var body = el('div', { class: 'ed-body' });
    var saveBtn = button('Save', save, 'primary');
    root.append(el('div', { class: 'ed' },
      el('div', { class: 'ed-bar' }, el('span', { class: 'fname', text: '/workspace/' + path, title: path }), status, saveBtn),
      body));

    function setDirty(d) {
      if (d === dirty) { return; }
      dirty = d;
      opts.onDirty(d);
      status.textContent = d ? 'Unsaved changes' : status.textContent;
    }
    function fail(text) { body.textContent = ''; body.append(el('div', { class: 'ed-err', text: text })); saveBtn.disabled = true; }

    function save() {
      if (!ed) { return Promise.resolve(); }
      return post('write', { path: path, content: ed.getValue() }).then(function () {
        setDirty(false);
        status.textContent = 'Saved ' + new Date().toLocaleTimeString();
        opts.onSaved();
      }).catch(function (err) { status.textContent = 'Save failed: ' + err.message; });
    }

    function fallback(text) {
      var ta = el('textarea', { spellcheck: 'false', wrap: 'off' });
      ta.value = text;
      ta.addEventListener('input', function () { setDirty(true); });
      ta.addEventListener('keydown', function (e) {
        if ((e.ctrlKey || e.metaKey) && e.key === 's') { e.preventDefault(); save(); }
      });
      body.append(ta);
      return { getValue: function () { return ta.value; }, focus: function () { ta.focus(); }, destroy: function () {} };
    }

    api('read', {}, { path: path }).then(function (d) {
      if (dead) { return null; }
      return loadCM().then(function () {
        return window.CM.createEditor(body, { doc: d.content, name: path, onChange: function () { setDirty(true); }, onSave: save });
      }, function () { return fallback(d.content); });
    }).then(function (made) {
      if (made) { ed = made; if (opts.isActive()) { ed.focus(); } }
    }).catch(function (err) {
      fail(err.message);
      if (/Binary|too large/.test(err.message)) {
        body.append(el('div', { class: 'ed-err' }, button('Download', function () { location.href = API + 'download?' + new URLSearchParams({ path: path }); })));
      }
    });

    return {
      show: function () { if (ed) { ed.focus(); } },
      isDirty: function () { return dirty; },
      save: save,
      destroy: function () { dead = true; if (ed) { ed.destroy(); } },
    };
  }

  /* ---------------- terminal ---------------- */
  function terminal(root, opts) {
    var qs = 'arg=' + encodeURIComponent(opts.session) + (opts.folder ? '&arg=' + encodeURIComponent(opts.folder) : '');
    var frame = el('iframe', { src: '/term/?' + qs, title: 'Terminal ' + opts.session, allow: 'clipboard-read; clipboard-write' });
    root.append(frame);
    function poke() {
      try {
        frame.contentWindow.dispatchEvent(new Event('resize'));
        var ta = frame.contentWindow.document.querySelector('textarea');
        if (ta) { ta.focus(); } else { frame.contentWindow.focus(); }
      } catch (e) { /* not loaded yet */ }
    }
    // No src reset on destroy: navigating the frame would add a history entry; removing it is enough.
    return { show: function () { setTimeout(poke, 30); }, destroy: function () {} };
  }

  window.Panels = { files: files, editor: editor, terminal: terminal };
})();
