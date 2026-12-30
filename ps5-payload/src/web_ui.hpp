#pragma once

namespace trophy_viewer {

inline constexpr const char kWebUiHtml[] = R"HTML(<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width,initial-scale=1" />
<title>PS5 Trophy Viewer &amp; PSN Inspector</title>
<style>
  :root {
    --bg: #0b101b;
    --panel: #131c2e;
    --panel2: #182338;
    --border: #263552;
    --text: #eef3fb;
    --muted: #93a4c3;
    --accent: #3b82f6;
    --accent2: #06b6d4;
    --good: #10b981;
    --warn: #f59e0b;
    --bad: #ef4444;
    --plat: #7dd3fc;
    --gold: #fbbf24;
    --silver: #cbd5e1;
    --bronze: #d97745;
  }
  * { box-sizing: border-box; }
  body {
    margin: 0;
    font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
    background: radial-gradient(circle at top right, #162442 0%, var(--bg) 55%);
    color: var(--text);
    line-height: 1.45;
  }
  .wrap { max-width: 1320px; margin: 0 auto; padding: 18px 18px 48px; }
  header {
    display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between;
    gap: 12px; margin-bottom: 18px; padding-bottom: 14px; border-bottom: 1px solid var(--border);
  }
  .brand h1 { margin: 0; font-size: 22px; font-weight: 700; letter-spacing: 0.2px; }
  .brand .sub { font-size: 13px; color: var(--muted); margin-top: 2px; }
  .actions { display: flex; flex-wrap: wrap; gap: 8px; align-items: center; }
  select, input[type="text"], input[type="password"], button {
    background: var(--panel2); color: var(--text); border: 1px solid var(--border);
    border-radius: 8px; padding: 8px 12px; font-size: 13px; outline: none;
  }
  button { cursor: pointer; font-weight: 600; transition: background .15s, border-color .15s; }
  button:hover { background: #223250; border-color: #3f5885; }
  button.primary { background: var(--accent); border-color: #60a5fa; color: #fff; }
  button.primary:hover { background: #2563eb; }
  button.danger { background: #3b1820; border-color: #7f1d1d; color: #fecaca; }
  button.danger:hover { background: #5c1f2b; }

  .cards { display: grid; grid-template-columns: repeat(auto-fit, minmax(300px, 1fr)); gap: 14px; margin-bottom: 16px; }
  .card {
    background: linear-gradient(180deg, rgba(24,35,56,0.96), rgba(17,26,43,0.96));
    border: 1px solid var(--border); border-radius: 14px; padding: 16px;
    box-shadow: 0 10px 30px rgba(0,0,0,0.28);
  }
  .card.combined { border-color: #2563eb; box-shadow: 0 10px 30px rgba(37,99,235,0.18); }
  .card-head { display: flex; justify-content: space-between; align-items: center; margin-bottom: 8px; }
  .card-title { font-size: 13px; text-transform: uppercase; letter-spacing: 0.7px; color: var(--muted); font-weight: 700; }
  .badge { font-size: 11px; font-weight: 700; padding: 3px 8px; border-radius: 999px; background: #1e293b; border: 1px solid var(--border); color: var(--text); }
  .badge.psn { background: #172554; border-color: #3b82f6; color: #bfdbfe; }
  .badge.local { background: #064e3b; border-color: #10b981; color: #a7f3d0; }
  .badge.both { background: #312e81; border-color: #818cf8; color: #e0e7ff; }
  .badge.psn_only { background: #1e3a8a; border-color: #60a5fa; color: #dbeafe; }
  .badge.local_only { background: #065f46; border-color: #34d399; color: #d1fae5; }
  .badge.locked { background: #1e293b; border-color: #334155; color: #94a3b8; }

  .big-num { font-size: 34px; font-weight: 800; letter-spacing: -0.5px; line-height: 1.1; }
  .big-sub { font-size: 13px; color: var(--muted); margin: 4px 0 12px; }
  .grades { display: flex; gap: 10px; flex-wrap: wrap; margin-bottom: 10px; }
  .gchip { display: inline-flex; align-items: center; gap: 5px; font-size: 13px; font-weight: 700; padding: 4px 9px; border-radius: 8px; background: rgba(11,16,27,0.65); border: 1px solid var(--border); }
  .dot { width: 9px; height: 9px; border-radius: 50%; display: inline-block; }
  .dot.P { background: var(--plat); }
  .dot.G { background: var(--gold); }
  .dot.S { background: var(--silver); }
  .dot.B { background: var(--bronze); }
  .plat-row { display: flex; flex-wrap: wrap; gap: 8px; font-size: 12px; color: var(--muted); border-top: 1px solid rgba(38,53,82,0.7); padding-top: 10px; }
  .plat-pill { background: rgba(15,23,42,0.8); border: 1px solid var(--border); border-radius: 6px; padding: 3px 8px; color: #cbd5e1; }

  .import-panel {
    background: var(--panel); border: 1px solid var(--border); border-radius: 14px;
    padding: 15px 16px; margin-bottom: 16px;
  }
  .import-grid { display: grid; grid-template-columns: 1.5fr 1fr; gap: 14px; align-items: start; }
  @media (max-width: 860px) { .import-grid { grid-template-columns: 1fr; } }
  .import-box h3 { margin: 0 0 6px; font-size: 14px; }
  .import-box p { margin: 0 0 10px; font-size: 12px; color: var(--muted); }
  .row { display: flex; gap: 8px; flex-wrap: wrap; align-items: center; }
  .row input[type="password"], .row input[type="text"] { flex: 1; min-width: 220px; }
  .prog-wrap { margin-top: 10px; display: none; }
  .prog-wrap.visible { display: block; }
  .prog-bar { height: 8px; background: #0f172a; border-radius: 999px; overflow: hidden; border: 1px solid var(--border); }
  .prog-fill { height: 100%; width: 0%; background: linear-gradient(90deg, var(--accent), var(--accent2)); transition: width .2s; }
  .prog-text { font-size: 12px; color: var(--muted); margin-top: 5px; }

  .toolbar {
    display: flex; flex-wrap: wrap; gap: 10px; justify-content: space-between; align-items: center;
    margin-bottom: 12px;
  }
  .tabs { display: flex; flex-wrap: wrap; gap: 6px; }
  .tab {
    background: var(--panel); color: var(--muted); border: 1px solid var(--border);
    border-radius: 999px; padding: 6px 12px; font-size: 12px; font-weight: 600; cursor: pointer;
  }
  .tab.active { background: var(--accent); color: #fff; border-color: #60a5fa; }
  .search-wrap { display: flex; gap: 8px; align-items: center; flex: 1; max-width: 360px; }
  .search-wrap input { width: 100%; }

  .games-grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(340px, 1fr)); gap: 12px; }
  .game-card {
    display: flex; gap: 12px; background: var(--panel); border: 1px solid var(--border);
    border-radius: 12px; padding: 12px; cursor: pointer; transition: transform .12s, border-color .15s;
  }
  .game-card:hover { transform: translateY(-2px); border-color: #4f73b8; }
  .game-icon {
    width: 68px; height: 68px; border-radius: 10px; object-fit: cover; flex-shrink: 0;
    background: #0f172a; border: 1px solid var(--border); display: flex; align-items: center;
    justify-content: center; font-weight: 800; font-size: 13px; color: var(--muted);
  }
  .game-body { flex: 1; min-width: 0; }
  .game-title { font-size: 14px; font-weight: 700; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .game-meta { display: flex; gap: 6px; flex-wrap: wrap; align-items: center; margin: 4px 0 8px; font-size: 11px; color: var(--muted); }
  .counts-mini { display: grid; grid-template-columns: repeat(3, 1fr); gap: 6px; font-size: 11px; }
  .mini-box { background: rgba(11,16,27,0.65); border: 1px solid rgba(38,53,82,0.8); border-radius: 7px; padding: 4px 6px; text-align: center; }
  .mini-box b { display: block; font-size: 13px; color: var(--text); }

  .modal-bg {
    position: fixed; inset: 0; background: rgba(4,8,16,0.78); backdrop-filter: blur(4px);
    display: none; align-items: center; justify-content: center; padding: 18px; z-index: 50;
  }
  .modal-bg.open { display: flex; }
  .modal {
    background: var(--panel); border: 1px solid var(--border); border-radius: 16px;
    width: 100%; max-width: 980px; max-height: 88vh; display: flex; flex-direction: column; overflow: hidden;
  }
  .modal-head {
    display: flex; justify-content: space-between; align-items: center; gap: 12px;
    padding: 14px 18px; border-bottom: 1px solid var(--border); background: var(--panel2);
  }
  .modal-body { padding: 14px 18px; overflow-y: auto; }
  .t-row {
    display: grid; grid-template-columns: 44px 1fr auto; gap: 12px; align-items: center;
    padding: 10px 8px; border-bottom: 1px solid rgba(38,53,82,0.6);
  }
  .t-icon {
    width: 44px; height: 44px; border-radius: 8px; object-fit: cover; background: #0f172a;
    border: 1px solid var(--border); display: flex; align-items: center; justify-content: center;
    font-weight: 800; font-size: 13px;
  }
  .t-name { font-size: 14px; font-weight: 700; }
  .t-desc { font-size: 12px; color: var(--muted); margin-top: 2px; }
  .t-times { text-align: right; font-size: 11px; color: var(--muted); min-width: 175px; }
  .warn-box { margin-top: 12px; font-size: 12px; color: #fde68a; background: rgba(120,53,15,0.28); border: 1px solid #92400e; border-radius: 8px; padding: 8px 12px; display: none; }
</style>
</head>
<body>
<div class="wrap">
  <header>
    <div class="brand">
      <h1>PS5 Trophy Viewer &amp; PSN Server Inspector</h1>
      <div class="sub" id="subtitle">Scanning local PS5 profile &amp; PSN cache...</div>
    </div>
    <div class="actions">
      <select id="profileSelect" title="Local PS5 User Profile"></select>
      <button onclick="rescanLocal()">Rescan PS5</button>
      <button onclick="downloadPsnJson()">Export PSN JSON</button>
      <button class="danger" onclick="shutdownServer()">Stop Payload</button>
    </div>
  </header>

  <section class="cards">
    <div class="card">
      <div class="card-head">
        <span class="card-title">Original PSN Trophies</span>
        <span class="badge psn" id="psnUserBadge">Not Loaded</span>
      </div>
      <div class="big-num" id="psnTotal">0</div>
      <div class="big-sub" id="psnSub">0 titles on PSN</div>
      <div class="grades" id="psnGrades"></div>
      <div class="plat-row" id="psnPlats"></div>
    </div>

    <div class="card">
      <div class="card-head">
        <span class="card-title">Current PS5 Profile (Local)</span>
        <span class="badge local" id="localUserBadge">No Profile</span>
      </div>
      <div class="big-num" id="localTotal">0</div>
      <div class="big-sub" id="localSub">0 local titles</div>
      <div class="grades" id="localGrades"></div>
      <div class="plat-row" id="localPlats"></div>
    </div>

    <div class="card combined">
      <div class="card-head">
        <span class="card-title">Combined Total (Deduplicated)</span>
        <span class="badge both" id="combOverlapBadge">PSN ∪ Local</span>
      </div>
      <div class="big-num" id="combTotal">0</div>
      <div class="big-sub" id="combSub">0 unique titles</div>
      <div class="grades" id="combGrades"></div>
      <div class="plat-row" id="combPlats"></div>
    </div>
  </section>

  <section class="import-panel">
    <div class="import-grid">
      <div class="import-box">
        <h3>1. Direct PSN Server Import (PS4 + PS5 + PS3/Vita)</h3>
        <p>Log into Sony (even with an alt/burner account) at <code>https://ca.account.sony.com/api/v1/ssocookie</code>, paste <code>npsso</code> below, and optionally enter any public <b>Target Online ID</b> (e.g. <code>PlayerOne</code>) to look up its trophies without signing that main account in.</p>
        <div class="row" style="margin-bottom:8px;">
          <input type="text" id="targetOnlineIdInput" placeholder="Target Online ID (optional, blank = NPSSO's own account)" autocomplete="off" />
        </div>
        <div class="row">
          <input type="password" id="npssoInput" placeholder="Paste 64-character NPSSO token..." autocomplete="off" />
          <button class="primary" id="fetchBtn" onclick="startPsnFetch()">Import from PSN Servers</button>
        </div>
        <div class="prog-wrap" id="progWrap">
          <div class="prog-bar"><div class="prog-fill" id="progFill"></div></div>
          <div class="prog-text" id="progText">Starting...</div>
        </div>
      </div>
      <div class="import-box">
        <h3>2. Load Exported PSN JSON File</h3>
        <p>If this PS5 blocks PSN DNS, upload a <code>psn-trophies-*.json</code> file from your Mac or phone. Cached automatically to <code>/data/psn-trophy-viewer/psn-trophies.json</code>.</p>
        <div class="row">
          <input type="file" id="jsonFileInput" accept=".json,application/json" />
          <button onclick="uploadJsonFile()">Upload JSON</button>
        </div>
      </div>
    </div>
    <div class="warn-box" id="warnBox"></div>
  </section>

  <section class="toolbar">
    <div class="tabs" id="filterTabs">
      <button class="tab active" data-filter="all">All</button>
      <button class="tab" data-filter="ps5">PS5</button>
      <button class="tab" data-filter="ps4">PS4</button>
      <button class="tab" data-filter="legacy">PS3 / Vita</button>
      <button class="tab" data-filter="both">In Both</button>
      <button class="tab" data-filter="psn_only">PSN Only</button>
      <button class="tab" data-filter="local_only">Local Only</button>
    </div>
    <div class="search-wrap">
      <input type="text" id="searchInput" placeholder="Search game title or NPWR..." oninput="debouncedLoadGames()" />
    </div>
  </section>

  <div class="games-grid" id="gamesGrid"></div>
  <div style="text-align:center;margin-top:14px;">
    <button id="loadMoreBtn" style="display:none;" onclick="loadMoreGames()">Load More Titles</button>
  </div>
</div>

<div class="modal-bg" id="gameModal" onclick="if(event.target===this)closeModal()">
  <div class="modal">
    <div class="modal-head">
      <div>
        <div style="font-size:17px;font-weight:800;" id="mTitle">Game</div>
        <div style="font-size:12px;color:var(--muted);" id="mSub">NPWR</div>
      </div>
      <button onclick="closeModal()">Close</button>
    </div>
    <div class="modal-body" id="mBody"></div>
  </div>
</div>

<script>
let currentFilter = 'all';
let currentOffset = 0;
let totalMatched = 0;
let pollTimer = null;
let searchTimer = null;

function esc(s) {
  return String(s ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
}

function renderGrades(elId, c) {
  document.getElementById(elId).innerHTML = `
    <span class="gchip"><span class="dot P"></span>${c.platinum} P</span>
    <span class="gchip"><span class="dot G"></span>${c.gold} G</span>
    <span class="gchip"><span class="dot S"></span>${c.silver} S</span>
    <span class="gchip"><span class="dot B"></span>${c.bronze} B</span>
  `;
}

async function apiJson(url, opts) {
  const r = await fetch(url, opts);
  const txt = await r.text();
  try { return JSON.parse(txt); } catch { return { error: txt || ('HTTP ' + r.status) }; }
}

async function loadSummary() {
  const d = await apiJson('/api/summary');
  if (d.error) return;

  const sel = document.getElementById('profileSelect');
  sel.innerHTML = '';
  if (!d.profiles || d.profiles.length === 0) {
    const opt = document.createElement('option');
    opt.value = '';
    opt.textContent = 'No local /user/home profile found';
    sel.appendChild(opt);
  } else {
    for (const p of d.profiles) {
      const opt = document.createElement('option');
      opt.value = p.uid;
      opt.textContent = `${p.uid}${p.accountHex ? ' (' + p.accountHex + ')' : ''} — ${p.totalEarned} trophies`;
      if (p.uid === d.activeUid) opt.selected = true;
      sel.appendChild(opt);
    }
  }

  document.getElementById('subtitle').textContent =
    `Active Local UID: ${d.activeUid || 'none'} | PSN: ${d.psnAccount?.onlineId || 'not loaded'} | Read-only local scanner`;

  const psn = d.psn, loc = d.local, comb = d.combined, ov = d.overlap;
  document.getElementById('psnUserBadge').textContent = d.psnAccount?.loaded ? (d.psnAccount.onlineId || 'Loaded') : 'Not Loaded';
  document.getElementById('psnTotal').textContent = psn.earnedTrophies.toLocaleString();
  document.getElementById('psnSub').textContent = `${psn.games} titles (${psn.definedTrophies.toLocaleString()} total defined)`;
  renderGrades('psnGrades', psn);
  document.getElementById('psnPlats').innerHTML = `
    <span class="plat-pill">PS5: <b>${psn.ps5Earned}</b> (${psn.ps5Games} games)</span>
    <span class="plat-pill">PS4: <b>${psn.ps4Earned}</b> (${psn.ps4Games} games)</span>
    <span class="plat-pill">PS3/Vita: <b>${psn.legacyEarned}</b> (${psn.legacyGames} games)</span>
  `;

  document.getElementById('localUserBadge').textContent = d.activeUid ? `UID ${d.activeUid}` : 'None';
  document.getElementById('localTotal').textContent = loc.earnedTrophies.toLocaleString();
  document.getElementById('localSub').textContent = `${loc.games} titles on console (${loc.definedTrophies.toLocaleString()} defined)`;
  renderGrades('localGrades', loc);
  document.getElementById('localPlats').innerHTML = `
    <span class="plat-pill">PS5: <b>${loc.ps5Earned}</b> (${loc.ps5Games} games)</span>
    <span class="plat-pill">PS4: <b>${loc.ps4Earned}</b> (${loc.ps4Games} games)</span>
    <span class="plat-pill">Acct Hex: <b>${esc(d.activeAccountHex || '—')}</b></span>
  `;

  document.getElementById('combOverlapBadge').textContent = `${ov.bothTrophies} overlap removed`;
  document.getElementById('combTotal').textContent = comb.earnedTrophies.toLocaleString();
  document.getElementById('combSub').textContent = `${comb.games} unique titles (${comb.definedTrophies.toLocaleString()} defined)`;
  renderGrades('combGrades', comb);
  document.getElementById('combPlats').innerHTML = `
    <span class="plat-pill">PS5: <b>${comb.ps5Earned}</b> (${comb.ps5Games})</span>
    <span class="plat-pill">PS4: <b>${comb.ps4Earned}</b> (${comb.ps4Games})</span>
    <span class="plat-pill">PS3/Vita: <b>${comb.legacyEarned}</b> (${comb.legacyGames})</span>
    <span class="plat-pill">PSN Only: <b>${ov.psnOnlyTrophies}</b> | Local Only: <b>${ov.localOnlyTrophies}</b></span>
  `;

  const fp = d.fetch || {};
  const pw = document.getElementById('progWrap');
  if (fp.active || fp.phase === 'error' || (fp.phase === 'done' && fp.message)) {
    pw.classList.add('visible');
    const pct = fp.total > 0 ? Math.min(100, Math.round((fp.current / fp.total) * 100)) : (fp.phase === 'done' ? 100 : 15);
    document.getElementById('progFill').style.width = pct + '%';
    document.getElementById('progText').textContent = `${fp.message || ''}${fp.currentTitle ? ' — ' + fp.currentTitle : ''}`;
  }
  document.getElementById('fetchBtn').disabled = !!fp.active;

  if (fp.active && !pollTimer) {
    pollTimer = setInterval(async () => {
      await loadSummary();
      const s = await apiJson('/api/summary');
      if (!s.fetch?.active) {
        clearInterval(pollTimer);
        pollTimer = null;
        await loadGames(true);
      }
    }, 800);
  }

  const wb = document.getElementById('warnBox');
  if (d.warnings && d.warnings.length > 0) {
    wb.style.display = 'block';
    wb.textContent = 'Notes: ' + d.warnings.slice(0, 6).join(' | ');
  } else {
    wb.style.display = 'none';
  }
}

function fallbackIconSvg(label) {
  return `<div class="game-icon" title="${esc(label)}"><svg width="30" height="30" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8"><path d="M6 4h12v4a6 6 0 0 1-12 0V4Z"/><path d="M6 6H3a2 2 0 0 0 0 4h3"/><path d="M18 6h3a2 2 0 0 1 0 4h-3"/><path d="M12 14v5"/><path d="M8 20h8"/></svg></div>`;
}

function gameCardHtml(g) {
  let iconHtml = fallbackIconSvg(g.bucket);
  if (g.hasUcpIcon || g.hasCachedIcon) {
    iconHtml = `<img class="game-icon" src="/api/icon?npwr=${encodeURIComponent(g.npwr)}" onerror="this.outerHTML=fallbackIconSvg('${esc(g.bucket)}')" />`;
  } else if (g.iconUrl) {
    iconHtml = `<img class="game-icon" loading="lazy" src="${esc(g.iconUrl)}" onerror="this.outerHTML=fallbackIconSvg('${esc(g.bucket)}')" />`;
  }
  const srcLabel = g.source === 'both' ? 'BOTH' : (g.source === 'psn_only' ? 'PSN ONLY' : 'LOCAL ONLY');
  return `
    <div class="game-card" onclick="openGame('${esc(g.npwr)}')">
      ${iconHtml}
      <div class="game-body">
        <div class="game-title" title="${esc(g.title)}">${esc(g.title)}</div>
        <div class="game-meta">
          <span class="badge">${esc(g.platform)}</span>
          <span class="badge ${esc(g.source)}">${srcLabel}</span>
          <span>${esc(g.npwr)}</span>
        </div>
        <div class="counts-mini">
          <div class="mini-box"><span>PSN</span><b>${g.psnEarned}/${g.psnDefined || g.combinedDefined}</b></div>
          <div class="mini-box"><span>Local</span><b>${g.localEarned}/${g.localDefined || g.combinedDefined}</b></div>
          <div class="mini-box"><span>Combined</span><b>${g.combinedEarned}/${g.combinedDefined}</b></div>
        </div>
      </div>
    </div>
  `;
}

async function loadGames(reset = true) {
  if (reset) currentOffset = 0;
  const q = document.getElementById('searchInput').value.trim();
  const d = await apiJson(`/api/games?filter=${encodeURIComponent(currentFilter)}&q=${encodeURIComponent(q)}&offset=${currentOffset}&limit=90`);
  totalMatched = d.total || 0;
  const grid = document.getElementById('gamesGrid');
  if (reset) grid.innerHTML = '';
  const html = (d.games || []).map(gameCardHtml).join('');
  grid.insertAdjacentHTML('beforeend', html);
  currentOffset += (d.games || []).length;
  document.getElementById('loadMoreBtn').style.display = currentOffset < totalMatched ? 'inline-block' : 'none';
}

function loadMoreGames() { loadGames(false); }
function debouncedLoadGames() {
  clearTimeout(searchTimer);
  searchTimer = setTimeout(() => loadGames(true), 220);
}

document.getElementById('filterTabs').addEventListener('click', (e) => {
  const btn = e.target.closest('.tab');
  if (!btn) return;
  document.querySelectorAll('.tab').forEach(b => b.classList.remove('active'));
  btn.classList.add('active');
  currentFilter = btn.dataset.filter;
  loadGames(true);
});

document.getElementById('profileSelect').addEventListener('change', async (e) => {
  await apiJson('/api/profile', {
    method: 'POST',
    headers: {'Content-Type': 'application/json'},
    body: JSON.stringify({ uid: e.target.value })
  });
  await loadSummary();
  await loadGames(true);
});

async function rescanLocal() {
  await apiJson('/api/rescan', { method: 'POST', body: '{}' });
  await loadSummary();
  await loadGames(true);
}

async function startPsnFetch() {
  const npsso = document.getElementById('npssoInput').value.trim();
  const targetOnlineId = document.getElementById('targetOnlineIdInput').value.trim();
  const res = await apiJson('/api/psn/fetch', {
    method: 'POST',
    headers: {'Content-Type': 'application/json'},
    body: JSON.stringify({ npsso, targetOnlineId })
  });
  if (res.error) {
    document.getElementById('progWrap').classList.add('visible');
    document.getElementById('progText').textContent = res.error;
    return;
  }
  await loadSummary();
}

async function uploadJsonFile() {
  const inp = document.getElementById('jsonFileInput');
  if (!inp.files || inp.files.length === 0) return alert('Choose a PSN JSON export file first.');
  const text = await inp.files[0].text();
  const res = await apiJson('/api/psn/upload', {
    method: 'POST',
    headers: {'Content-Type': 'application/json'},
    body: text
  });
  if (res.error) {
    alert('Upload failed: ' + res.error);
    return;
  }
  await loadSummary();
  await loadGames(true);
}

function downloadPsnJson() {
  window.location.href = '/api/psn/export';
}

async function shutdownServer() {
  if (!confirm('Stop the PS5 Trophy Viewer payload HTTP server?')) return;
  await apiJson('/api/shutdown', { method: 'POST', body: '{}' });
  document.getElementById('subtitle').textContent = 'Payload stopped. You can close this tab.';
}

async function openGame(npwr) {
  const g = await apiJson(`/api/game?npwr=${encodeURIComponent(npwr)}`);
  if (g.error) return;
  document.getElementById('mTitle').textContent = g.title;
  document.getElementById('mSub').textContent =
    `${g.npwr} • ${g.platform} • PSN ${g.psnEarned}/${g.psnDefined} | Local ${g.localEarned}/${g.localDefined} | Combined ${g.combinedEarned}/${g.combinedDefined}`;

  const body = document.getElementById('mBody');
  if (!g.trophies || g.trophies.length === 0) {
    body.innerHTML = '<p style="color:var(--muted);">No individual trophy entries available for this title.</p>';
  } else {
    body.innerHTML = g.trophies.map(t => {
      let ico = `<div class="t-icon"><span class="dot ${esc(t.grade)}"></span>&nbsp;${esc(t.grade)}</div>`;
      if (g.hasUcpIcon) {
        ico = `<img class="t-icon" loading="lazy" src="/api/tropicon?npwr=${encodeURIComponent(g.npwr)}&id=${t.id}" onerror="this.outerHTML='<div class=t-icon>${esc(t.grade)}</div>'" />`;
      } else if (t.iconUrl) {
        ico = `<img class="t-icon" loading="lazy" src="${esc(t.iconUrl)}" onerror="this.outerHTML='<div class=t-icon>${esc(t.grade)}</div>'" />`;
      }
      const lbl = t.state === 'both' ? 'BOTH' : (t.state === 'psn_only' ? 'PSN ONLY' : (t.state === 'local_only' ? 'LOCAL ONLY' : 'LOCKED'));
      return `
        <div class="t-row">
          ${ico}
          <div>
            <div class="t-name">#${t.id} &nbsp;<span class="dot ${esc(t.grade)}"></span> ${esc(t.name || ('Trophy #' + t.id))}</div>
            <div class="t-desc">${esc(t.description || (t.hidden ? '(Hidden trophy)' : ''))}</div>
          </div>
          <div class="t-times">
            <div><span class="badge ${esc(t.state)}">${lbl}</span></div>
            ${t.psnEarned ? `<div>PSN: ${esc(t.psnUnlockedAt || 'unlocked')}</div>` : ''}
            ${t.localEarned ? `<div>PS5: ${esc(t.localUnlockedAt || 'unlocked')}</div>` : ''}
          </div>
        </div>
      `;
    }).join('');
  }
  document.getElementById('gameModal').classList.add('open');
}

function closeModal() { document.getElementById('gameModal').classList.remove('open'); }

loadSummary().then(() => loadGames(true));
</script>
</body>
</html>
)HTML";

} // namespace trophy_viewer
