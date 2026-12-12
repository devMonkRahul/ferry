/// The page Web share serves to browsers: plain HTML, CSS and JavaScript, no
/// frameworks, so it works on any phone or computer browser from the last few
/// years. It uses Ferry's palette (light and dark).
///
/// Names that come from files are only ever set with `textContent`, never as
/// HTML, and the server's Content-Security-Policy allows only these files.
library;

const webIndexHtml = r'''<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light dark">
<meta name="robots" content="noindex">
<title>Ferry</title>
<link rel="icon" href="/icon.svg" type="image/svg+xml">
<link rel="stylesheet" href="/app.css">
<script src="/app.js" defer></script>
</head>
<body>
<header>
  <div class="brand"><img src="/icon.svg" alt=""><span>Ferry</span></div>
  <div class="to dev"></div>
</header>
<main>
  <section id="login" class="card" hidden>
    <h1>Enter the code</h1>
    <p class="muted">On <b class="dev">the other device</b>, open Ferry and turn on <b>Web share</b>. Type the 6-digit code it shows.</p>
    <form id="login-form" autocomplete="off">
      <input id="code" name="code" inputmode="numeric" autocomplete="one-time-code" maxlength="7" placeholder="000000" aria-label="6-digit code" required>
      <button id="login-btn" class="primary" type="submit">Connect</button>
    </form>
    <p id="login-error" class="error" role="alert"></p>
  </section>

  <div id="app" hidden>
    <section class="card">
      <h2>Send to <span class="dev">the other device</span></h2>
      <label id="drop" class="drop" tabindex="0">
        <input type="file" id="pick" multiple hidden>
        <strong>Choose files</strong>
        <span class="muted small">or drop files and folders here</span>
      </label>
      <input type="file" id="pick-folder-input" webkitdirectory multiple hidden>
      <div class="actions">
        <button id="pick-folder" class="link" type="button" hidden>Send a folder</button>
        <button id="clear-uploads" class="link" type="button" hidden>Clear finished</button>
      </div>
      <ul id="uploads" class="list"></ul>
    </section>

    <section class="card">
      <h2>Download from <span class="dev">the other device</span></h2>
      <ul id="files" class="list"></ul>
      <p id="files-empty" class="muted">Nothing shared yet. On <span class="dev">the other device</span>, add files under Web share in Ferry.</p>
    </section>

    <p class="foot muted">Keep this page open until every file says Saved. · <button id="logout" class="link" type="button">Disconnect</button></p>
  </div>
</main>
<p id="offline" class="banner" role="status" hidden>Can’t reach the device. Is Web share still on?</p>
</body>
</html>
''';

const webAppCss = r'''
:root {
  --hull: #EDF1F1; --deck: #FFFFFF; --deck2: #F5F8F8;
  --ink: #16303A; --ink2: #4D646D; --ink3: #7A8D94;
  --line: #DCE3E5; --line2: #C4D0D3; --track: #D6E0E3;
  --water: #1D3A46; --buoy: #F5B800; --buoy-ink: #1A1400;
  --kelp: #1F7A4F; --rust: #B3392A;
  color-scheme: light dark;
}
@media (prefers-color-scheme: dark) {
  :root {
    --hull: #0D1A1F; --deck: #13242B; --deck2: #182D35;
    --ink: #E2EBED; --ink2: #A2B4BA; --ink3: #6F858C;
    --line: #21363E; --line2: #2E4852; --track: #24404A;
    --water: #0B2A33; --kelp: #57C38F; --rust: #F0806E;
  }
}
* { box-sizing: border-box; }
html, body { margin: 0; }
body {
  background: var(--hull); color: var(--ink); min-height: 100vh;
  font: 15px/1.45 system-ui, -apple-system, "Segoe UI", Roboto, "Fira Sans", sans-serif;
}
header { background: var(--water); color: #E2EDF0; padding: 12px 20px; display: flex; align-items: center; gap: 14px; }
.brand { display: flex; align-items: center; gap: 10px; font-weight: 700; font-size: 21px; letter-spacing: .3px; }
.brand img { width: 32px; height: 32px; }
.to { margin-left: auto; font-size: 14px; opacity: .85; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
main { max-width: 720px; margin: 0 auto; padding: 20px 14px 48px; }
.card { background: var(--deck); border: 1px solid var(--line); border-radius: 14px; padding: 20px; margin-bottom: 18px; }
h1, h2 { margin: 0 0 10px; font-weight: 600; line-height: 1.3; }
h1 { font-size: 22px; }
h2 { font-size: 18px; }
p { margin: 0; }
.muted { color: var(--ink2); }
.small { font-size: 13.5px; }
button, .button {
  font: inherit; font-weight: 500; border-radius: 10px; border: 1px solid var(--line2); background: transparent;
  color: var(--ink); padding: 8px 16px; min-height: 40px; cursor: pointer; text-decoration: none;
  display: inline-flex; align-items: center; justify-content: center; gap: 6px; white-space: nowrap;
}
.primary { background: var(--buoy); border-color: var(--buoy); color: var(--buoy-ink); font-weight: 600; }
.link { border: 0; padding: 4px 6px; min-height: 0; color: var(--ink2); text-decoration: underline; font-weight: 400; }
button:disabled { opacity: .5; cursor: default; }
button:focus-visible, .button:focus-visible, input:focus-visible, .drop:focus-visible { outline: 2px solid var(--ink); outline-offset: 2px; }
#login-form { display: flex; gap: 10px; flex-wrap: wrap; margin-top: 16px; }
#code {
  font: 600 28px/1 ui-monospace, "SF Mono", Menlo, Consolas, monospace; letter-spacing: 6px; width: 9.5ch;
  text-align: center; padding: 10px 12px; border-radius: 12px; border: 1px solid var(--line2);
  background: var(--hull); color: var(--ink);
}
.error { color: var(--rust); min-height: 1.45em; margin-top: 10px; }
.drop {
  display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 4px;
  padding: 30px 16px; border: 2px dashed var(--line2); border-radius: 12px; background: var(--deck2);
  cursor: pointer; text-align: center;
}
.drop strong { font-size: 17px; }
.drop.over { border-color: var(--buoy); background: var(--hull); }
.actions { display: flex; gap: 8px; flex-wrap: wrap; margin-top: 8px; }
.actions:empty { display: none; }
.list { list-style: none; margin: 8px 0 0; padding: 0; }
.list li { display: flex; align-items: center; gap: 12px; padding: 11px 0; border-top: 1px solid var(--line); }
.list li:first-child { border-top: 0; }
.grow { flex: 1; min-width: 0; }
.name { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; font-weight: 500; }
.meta { font-size: 13.5px; color: var(--ink2); }
.meta.ok { color: var(--kelp); }
.meta.bad { color: var(--rust); }
progress {
  display: block; width: 100%; height: 6px; margin-top: 6px; border: 0; border-radius: 3px;
  background: var(--track); overflow: hidden; -webkit-appearance: none; appearance: none;
}
progress::-webkit-progress-bar { background: var(--track); }
progress::-webkit-progress-value { background: var(--ink); }
progress::-moz-progress-bar { background: var(--ink); }
.banner {
  position: fixed; left: 50%; bottom: 16px; transform: translateX(-50%); max-width: calc(100% - 32px);
  background: #7E2418; color: #fff; padding: 10px 16px; border-radius: 12px;
}
.foot { text-align: center; font-size: 13.5px; }
[hidden] { display: none !important; }
''';

const webAppJs = r'''
'use strict';
(() => {
  const $ = (id) => document.getElementById(id);
  const reserve = 64 * 1024 * 1024; // the device keeps this much free
  const uploads = []; // every row, in order
  let device = 'the other device';
  let free = null;
  let filesKey = '';
  let refreshTimer = 0;
  let current = null;

  function fmtSize(n) {
    if (n < 1024) return Math.round(n) + ' B';
    const units = ['KB', 'MB', 'GB', 'TB'];
    let i = -1;
    do { n /= 1024; i++; } while (n >= 1024 && i < units.length - 1);
    return (n < 10 ? n.toFixed(1) : Math.round(n)) + ' ' + units[i];
  }

  function el(tag, cls, text) {
    const e = document.createElement(tag);
    if (cls) e.className = cls;
    if (text != null) e.textContent = text;
    return e;
  }

  async function api(path, options) {
    const opts = options || {};
    const headers = Object.assign({ 'X-Ferry': '1' }, opts.headers || {});
    const res = await fetch(path, Object.assign({ credentials: 'same-origin', cache: 'no-store' }, opts, { headers }));
    let body = null;
    try { body = await res.json(); } catch (_) { /* not JSON */ }
    if (!res.ok) {
      const err = new Error((body && body.error) || ('Error ' + res.status));
      err.status = res.status;
      throw err;
    }
    return body;
  }

  function setDevice(name) {
    if (!name) return;
    device = name;
    document.title = 'Ferry · ' + name;
    for (const e of document.querySelectorAll('.dev')) e.textContent = name;
  }

  function offline(on) { $('offline').hidden = !on; }

  function show(authed) {
    $('login').hidden = authed;
    $('app').hidden = !authed;
    if (authed) {
      refresh();
    } else {
      clearTimeout(refreshTimer);
      $('code').focus();
    }
  }

  async function hello() {
    try {
      const h = await api('/api/hello');
      offline(false);
      setDevice(h.device);
      show(h.authed);
    } catch (_) {
      offline(true);
      setTimeout(hello, 3000);
    }
  }

  // --- Code ------------------------------------------------------------------

  const form = $('login-form');
  form.addEventListener('submit', async (ev) => {
    ev.preventDefault();
    const code = $('code').value.replace(/\D/g, '');
    const msg = $('login-error');
    if (code.length !== 6) { msg.textContent = 'The code has 6 digits.'; return; }
    const btn = $('login-btn');
    btn.disabled = true;
    try {
      await api('/api/login', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ code }),
      });
      msg.textContent = '';
      $('code').value = '';
      show(true);
    } catch (e) {
      msg.textContent = e.status ? e.message : 'Can’t reach ' + device + '.';
      $('code').select();
    } finally {
      btn.disabled = false;
    }
  });
  $('code').addEventListener('input', () => {
    if ($('code').value.replace(/\D/g, '').length === 6 && form.requestSubmit) form.requestSubmit();
  });

  // --- Files shared by the device ---------------------------------------------

  async function refresh() {
    clearTimeout(refreshTimer);
    try {
      const s = await api('/api/state');
      offline(false);
      setDevice(s.device);
      free = typeof s.free === 'number' ? s.free : null;
      renderFiles(s.files || []);
    } catch (e) {
      if (e.status === 401) { show(false); return; }
      offline(true);
    }
    refreshTimer = setTimeout(refresh, 3000);
  }

  function renderFiles(files) {
    const key = JSON.stringify(files);
    if (key === filesKey) return;
    filesKey = key;
    const list = $('files');
    list.replaceChildren();
    $('files-empty').hidden = files.length > 0;
    for (const f of files) {
      const li = el('li');
      const info = el('div', 'grow');
      info.append(el('div', 'name', f.name), el('div', 'meta', fmtSize(f.size)));
      const a = el('a', 'button', 'Download');
      a.href = '/dl/' + encodeURIComponent(f.id);
      a.setAttribute('download', '');
      li.append(info, a);
      list.append(li);
    }
  }

  // --- Sending to the device ----------------------------------------------------

  function setMeta(it, text, cls) {
    it.meta.textContent = text;
    it.meta.className = 'meta' + (cls ? ' ' + cls : '');
  }

  function addUploads(items) {
    for (const it of items) {
      const li = el('li');
      const info = el('div', 'grow');
      it.meta = el('div', 'meta');
      it.bar = el('progress');
      it.bar.max = 1;
      it.bar.value = 0;
      info.append(el('div', 'name', it.dir ? it.dir + '/' + it.file.name : it.file.name), it.meta, it.bar);
      it.btn = el('button', 'link', 'Cancel');
      it.btn.type = 'button';
      it.btn.addEventListener('click', () => onButton(it));
      li.append(info, it.btn);
      it.li = li;
      it.state = 'waiting';
      setMeta(it, fmtSize(it.file.size) + ' · Waiting');
      $('uploads').append(li);
      uploads.push(it);
    }
    pump();
  }

  function onButton(it) {
    if (it.state === 'sending') {
      it.xhr.abort();
    } else if (it.state === 'waiting') {
      finish(it, 'cancelled', 'Cancelled');
    } else {
      it.state = 'waiting';
      it.bar.hidden = false;
      it.bar.value = 0;
      it.btn.textContent = 'Cancel';
      setMeta(it, fmtSize(it.file.size) + ' · Waiting');
      pump();
    }
  }

  function finish(it, state, text) {
    it.state = state;
    it.bar.hidden = true;
    it.btn.textContent = 'Retry';
    it.btn.hidden = state === 'done';
    setMeta(it, text, state === 'done' ? 'ok' : state === 'failed' ? 'bad' : '');
    $('clear-uploads').hidden = false;
    if (current === it) {
      current = null;
      it.xhr = null;
      setTimeout(pump, 0);
    }
  }

  function pump() {
    if (current) return;
    const it = uploads.find((x) => x.state === 'waiting');
    if (!it) return;
    if (free != null && it.file.size > free - reserve) {
      finish(it, 'failed', 'Not enough space on ' + device + '.');
      pump();
      return;
    }
    current = it;
    it.state = 'sending';
    const xhr = new XMLHttpRequest();
    it.xhr = xhr;
    const q = new URLSearchParams({ name: it.file.name });
    if (it.dir) q.set('dir', it.dir);
    xhr.open('POST', '/api/upload?' + q.toString());
    xhr.setRequestHeader('X-Ferry', '1');
    xhr.setRequestHeader('Content-Type', 'application/octet-stream');
    const samples = [];
    xhr.upload.onprogress = (e) => {
      const now = performance.now();
      samples.push([now, e.loaded]);
      while (samples.length > 2 && now - samples[0][0] > 3000) samples.shift();
      const [t0, b0] = samples[0];
      const rate = now > t0 ? (e.loaded - b0) / ((now - t0) / 1000) : 0;
      const total = e.lengthComputable ? e.total : it.file.size;
      it.bar.value = total ? e.loaded / total : 0;
      setMeta(it, fmtSize(e.loaded) + ' of ' + fmtSize(total) + (rate > 0 ? ' · ' + fmtSize(rate) + '/s' : ''));
    };
    xhr.onload = () => {
      let body = null;
      try { body = JSON.parse(xhr.responseText); } catch (_) { /* not JSON */ }
      if (xhr.status === 200) {
        if (free != null) free -= it.file.size;
        const renamed = body && body.name && body.name !== it.file.name ? ' as ' + body.name : '';
        finish(it, 'done', 'Saved on ' + device + renamed);
      } else {
        finish(it, 'failed', (body && body.error) || ('Failed (error ' + xhr.status + ').'));
        if (xhr.status === 401) show(false);
      }
    };
    xhr.onerror = () => finish(it, 'failed', 'Connection lost. Is Web share still on?');
    xhr.onabort = () => finish(it, 'cancelled', 'Cancelled');
    setMeta(it, 'Starting…');
    xhr.send(it.file);
  }

  const pick = $('pick');
  pick.addEventListener('change', () => {
    addUploads(Array.from(pick.files, (file) => ({ file, dir: '' })));
    pick.value = '';
  });
  $('drop').addEventListener('keydown', (e) => {
    if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); pick.click(); }
  });

  const folder = $('pick-folder-input');
  if ('webkitdirectory' in folder && !/iPhone|iPad|Android/.test(navigator.userAgent)) $('pick-folder').hidden = false;
  $('pick-folder').addEventListener('click', () => folder.click());
  folder.addEventListener('change', () => {
    addUploads(Array.from(folder.files, (file) => ({
      file,
      dir: (file.webkitRelativePath || '').split('/').slice(0, -1).join('/'),
    })));
    folder.value = '';
  });

  $('clear-uploads').addEventListener('click', () => {
    for (let i = uploads.length - 1; i >= 0; i--) {
      if (uploads[i].state !== 'waiting' && uploads[i].state !== 'sending') {
        uploads[i].li.remove();
        uploads.splice(i, 1);
      }
    }
    $('clear-uploads').hidden = true;
  });

  // Drag and drop, folders included (their structure is kept).
  const drop = $('drop');
  let depth = 0;
  const hasFiles = (e) => e.dataTransfer && Array.from(e.dataTransfer.types || []).includes('Files');
  document.addEventListener('dragenter', (e) => {
    if (!hasFiles(e)) return;
    e.preventDefault();
    depth++;
    drop.classList.add('over');
  });
  document.addEventListener('dragleave', (e) => {
    if (!hasFiles(e)) return;
    depth = Math.max(0, depth - 1);
    if (!depth) drop.classList.remove('over');
  });
  document.addEventListener('dragover', (e) => {
    if (!hasFiles(e)) return;
    e.preventDefault();
    e.dataTransfer.dropEffect = $('app').hidden ? 'none' : 'copy';
  });
  document.addEventListener('drop', async (e) => {
    if (!hasFiles(e)) return;
    e.preventDefault();
    depth = 0;
    drop.classList.remove('over');
    if ($('app').hidden) return;
    // Entries must be taken before the first await: the list empties after
    // the event.
    const entries = [];
    for (const item of Array.from(e.dataTransfer.items || [])) {
      const entry = item.webkitGetAsEntry ? item.webkitGetAsEntry() : null;
      if (entry) entries.push(entry);
    }
    const plain = Array.from(e.dataTransfer.files || [], (file) => ({ file, dir: '' }));
    addUploads(entries.length ? await walk(entries) : plain);
  });

  async function walk(entries) {
    const out = [];
    async function visit(entry, dir) {
      if (entry.isFile) {
        const file = await new Promise((resolve, reject) => entry.file(resolve, reject));
        out.push({ file, dir });
      } else if (entry.isDirectory) {
        const sub = dir ? dir + '/' + entry.name : entry.name;
        const reader = entry.createReader();
        for (;;) {
          const batch = await new Promise((resolve, reject) => reader.readEntries(resolve, reject));
          if (!batch.length) break;
          for (const child of batch) await visit(child, sub);
        }
      }
    }
    for (const entry of entries) {
      try { await visit(entry, ''); } catch (_) { /* unreadable: skip */ }
    }
    return out;
  }

  $('logout').addEventListener('click', async () => {
    try { await api('/api/logout', { method: 'POST' }); } catch (_) { /* gone anyway */ }
    show(false);
  });

  window.addEventListener('beforeunload', (e) => {
    if (uploads.some((x) => x.state === 'sending' || x.state === 'waiting')) {
      e.preventDefault();
      e.returnValue = '';
    }
  });
  document.addEventListener('visibilitychange', () => {
    if (!document.hidden && !$('app').hidden) refresh();
  });

  hello();
})();
''';

/// The app icon, simplified: a ferry on the water.
const webIconSvg = r'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64">
<rect width="64" height="64" rx="14" fill="#1D3A46"/>
<rect x="27" y="13" width="7" height="10" rx="1" fill="#F5B800"/>
<path d="M18 23h24l5 10H18z" fill="#E2EDF0"/>
<path d="M9 35h46l-7 11H16z" fill="#F5B800"/>
<path d="M9 53c3.5 0 5-2.5 8.5-2.5S21 53 24.5 53s5-2.5 8.5-2.5 5 2.5 8.5 2.5 5-2.5 8.5-2.5 5 2.5 5 2.5" fill="none" stroke="#E2EDF0" stroke-width="3" stroke-linecap="round"/>
</svg>
''';
