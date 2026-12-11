// Lanqube – window logic.
//
// Security note: everything shown here that comes from scanned devices (names, banners,
// page titles, share names) is untrusted. It is only ever inserted with textContent via
// el(); this file never uses innerHTML, eval or inline handlers, and the page's CSP forbids them.
'use strict';

const api = window.go.main.App;
const rt = window.runtime;

// ---------- Tiny DOM helpers ----------

const $ = (id) => document.getElementById(id);

function el(tag, props, ...kids) {
  const n = document.createElement(tag);
  for (const [k, v] of Object.entries(props || {})) {
    if (v == null || v === false) continue;
    if (k === 'class') n.className = v;
    else if (k === 'text') n.textContent = v;
    else if (k.startsWith('on')) n.addEventListener(k.slice(2), v);
    else if (k === 'dataset') Object.assign(n.dataset, v);
    else if (k in n && k !== 'list') n[k] = v;
    else n.setAttribute(k, v);
  }
  for (const kid of kids.flat()) {
    if (kid == null || kid === false) continue;
    n.append(kid.nodeType ? kid : document.createTextNode(String(kid)));
  }
  return n;
}

// Icons are fixed path data defined here – never device data.
const ICONS = {
  play: ['f', 'M7 4.5v15l12-7.5z'], pause: ['f', 'M7 5h3.5v14H7zM13.5 5H17v14h-3.5z'], stop: ['f', 'M6 6h12v12H6z'],
  search: 'M11 4a7 7 0 1 0 0 14a7 7 0 0 0 0-14zM20 20l-4-4',
  star: 'M12 3.5l2.6 5.4 5.9.8-4.3 4.1 1 5.8L12 16.9 6.8 19.6l1-5.8-4.3-4.1 5.9-.8z',
  starFill: ['f', 'M12 3.5l2.6 5.4 5.9.8-4.3 4.1 1 5.8L12 16.9 6.8 19.6l1-5.8-4.3-4.1 5.9-.8z'],
  list: 'M4 6h16M4 12h16M4 18h16', clock: 'M12 3a9 9 0 1 0 0 18a9 9 0 0 0 0-18zM12 7v5l3 2',
  gear: 'M12 9a3 3 0 1 0 0 6a3 3 0 0 0 0-6zM19.4 13.5a7.6 7.6 0 0 0 0-3l2-1.5-2-3.4-2.3 1a7.6 7.6 0 0 0-2.6-1.5L14 2.5h-4l-.5 2.6a7.6 7.6 0 0 0-2.6 1.5l-2.3-1-2 3.4 2 1.5a7.6 7.6 0 0 0 0 3l-2 1.5 2 3.4 2.3-1a7.6 7.6 0 0 0 2.6 1.5l.5 2.6h4l.5-2.6a7.6 7.6 0 0 0 2.6-1.5l2.3 1 2-3.4z',
  export: 'M12 15V4M8 8l4-4 4 4M5 14v5h14v-5', panel: 'M4 5h16v14H4zM15 5v14', copy: 'M9 9h10v11H9zM5 15V4h10',
  external: 'M14 5h5v5M19 5l-8 8M11 7H5v12h12v-6', folder: 'M3.5 6.5h6l2 2h9v10h-17z',
  refresh: 'M19 12a7 7 0 1 1-2.1-5M19 4v4h-4', power: 'M12 3v8M6.5 6.5a8 8 0 1 0 11 0',
  pencil: 'M4 20l1-4L16 5l3 3L8 19zM14 7l3 3', trash: 'M5 7h14M10 7V4h4v3M7 7l1 13h8l1-13', chevron: 'M6 9l6 6 6-6',
  net: 'M12 3a9 9 0 1 0 0 18a9 9 0 0 0 0-18zM3 12h18M12 3c3 3 3 15 0 18M12 3c-3 3-3 15 0 18',
  wifi: 'M4 10a12 12 0 0 1 16 0M7 13.5a8 8 0 0 1 10 0M10 17a3.5 3.5 0 0 1 4 0',
  wrench: 'M14.5 6a4 4 0 0 0-5 5L4 16.5 7.5 20 13 14.5a4 4 0 0 0 5-5l-2.5 2.5-2.5-.5-.5-2.5z',
  terminal: 'M4 5h16v14H4zM7.5 9.5l3 2.5-3 2.5M12.5 15h4', monitor: 'M3.5 5h17v11h-17zM9 20h6M12 16v4',
  laptop: 'M5 6h14v9H5zM3 18h18', router: 'M4 14h16v5H4zM8 16.5h.01M12 14V9M8.5 7.5a5 5 0 0 1 7 0',
  server: 'M4 4.5h16v6H4zM4 13.5h16v6H4zM7.5 7.5h.01M7.5 16.5h.01', nas: 'M5 4h14v16H5zM5 14h14M8.5 17h.01M12 17h3',
  printer: 'M7 8V4h10v4M5 8h14v8h-2M7 16H5M7 13h10v7H7z', phone: 'M8 3h8v18H8zM11 18h2', tv: 'M3.5 5h17v12h-17zM8 20.5h8',
  camera: 'M3.5 7h12v10h-12zM15.5 10.5l5-3v9l-5-3',
  chip: 'M7 7h10v10H7zM10 3.5V7M14 3.5V7M10 17v3.5M14 17v3.5M3.5 10H7M3.5 14H7M17 10h3.5M17 14h3.5',
  nodes: 'M12 4.5a2 2 0 1 0 0 4a2 2 0 0 0 0-4zM5.5 15.5a2 2 0 1 0 0 4a2 2 0 0 0 0-4zM18.5 15.5a2 2 0 1 0 0 4a2 2 0 0 0 0-4zM12 8.5V12M12 12l-5 4M12 12l5 4',
  question: 'M12 3a9 9 0 1 0 0 18a9 9 0 0 0 0-18zM9.5 9.5a2.5 2.5 0 1 1 3.5 2.3c-.7.4-1 .9-1 1.7M12 17h.01',
  check: 'M5 12.5l4.5 4.5L19 7.5', door: 'M6 20V4h9v16M4 20h16M12 12h.01',
  scope: 'M12 5a7 7 0 1 0 0 14a7 7 0 0 0 0-14zM12 2v4M12 18v4M2 12h4M18 12h4', timer: 'M12 7a7 7 0 1 0 0 14a7 7 0 0 0 0-14zM12 10v4M10 3h4',
  sparkles: 'M12 4l1.8 4.7L18.5 10l-4.7 1.8L12 16.5l-1.8-4.7L5.5 10l4.7-1.3z', pointer: 'M6 4l12 7-5 1.5L11 18z',
};

function icon(name, cls) {
  const def = ICONS[name] || ICONS.question;
  const fill = Array.isArray(def);
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  svg.setAttribute('viewBox', '0 0 24 24');
  if (fill) svg.setAttribute('class', 'fill');
  const path = document.createElementNS('http://www.w3.org/2000/svg', 'path');
  path.setAttribute('d', fill ? def[1] : def);
  svg.append(path);
  const span = el('span', { class: 'ic' + (cls ? ' ' + cls : '') });
  span.setAttribute('aria-hidden', 'true');
  span.append(svg);
  return span;
}

document.querySelectorAll('[data-icon]').forEach((n) => n.replaceWith(icon(n.dataset.icon, n.className.replace('ic', '').trim())));

// ---------- Catalogues ----------

const KINDS = {
  thisMac: ['Dieser PC', 'laptop'], router: ['Router / Gateway', 'router'], computer: ['Computer', 'monitor'], mac: ['Mac', 'monitor'],
  windows: ['Windows-PC', 'monitor'], linux: ['Linux / Unix', 'terminal'], server: ['Server', 'server'], nas: ['NAS', 'nas'],
  printer: ['Drucker', 'printer'], phone: ['Smartphone / Tablet', 'phone'], tv: ['TV / Medien', 'tv'], camera: ['Kamera', 'camera'],
  iot: ['IoT-Gerät', 'chip'], networkGear: ['Netzwerkgerät', 'nodes'], unknown: ['Unbekannt', 'question'],
};
const kindLabel = (k) => (KINDS[k] || KINDS.unknown)[0];
const WEB = new Set([80, 81, 3000, 5000, 8000, 8008, 8080, 8081, 8123, 8888, 9000, 9090, 10000, 32400]);
const TLS = new Set([443, 4443, 5001, 8443, 9443, 5986]);
const DETECT = { icmp: 'Ping', tcp: 'TCP-Port', arp: 'ARP', local: 'Lokale Schnittstelle' };

function chipInfo(p) {
  const n = p.port;
  if ([80, 81, 8000, 8008, 8080, 8081, 8888, 9000, 3000].includes(n)) return ['HTTP', 'blue', 'http'];
  if ([443, 8443, 4443, 9443].includes(n)) return ['HTTPS', 'blue', 'https'];
  if (n === 139 || n === 445) return ['SMB', 'teal', 'smb'];
  if (n === 5900 || n === 5901) return ['VNC', 'purple', 'vnc'];
  if (n === 3389) return ['RDP', 'purple', 'rdp'];
  if ([9100, 515, 631].includes(n)) return ['Druck', 'pink', 'print'];
  const first = String(p.service || '').split(' ')[0];
  const label = first.length > 8 || !first ? String(n) : first;
  const color = n === 22 || n === 23 ? 'orange' : n === 548 || n === 2049 ? 'teal' : n === 5985 ? 'purple' : '';
  return [label, color, String(n)];
}

function discoveredName(d) {
  return d.netbiosName || d.llmnrName || (d.mdnsName || '').replace('.local', '') || d.dnsName || '';
}
const displayName = (d) => d.customName || discoveredName(d) || d.rememberedName || '';
const favKey = (d) => (d.mac && !d.randomizedMAC ? d.mac : d.ip);

function actionsFor(d) {
  const ports = new Set(d.ports.map((p) => p.port));
  const list = [];
  for (const p of d.ports) {
    if (WEB.has(p.port) || TLS.has(p.port)) list.push({ label: `Im Browser öffnen (${p.port})`, short: `Web (${p.port})`, icon: 'net', kind: 'web', arg: p.port });
  }
  if (ports.has(445) || ports.has(139)) list.push({ label: 'Im Explorer öffnen (SMB)', short: 'Explorer (SMB)', icon: 'folder', kind: 'smb' });
  if (ports.has(3389)) list.push({ label: 'Remotedesktop (RDP)', short: 'Remotedesktop', icon: 'monitor', kind: 'rdp' });
  if (ports.has(22)) list.push({ label: 'SSH-Verbindung', short: 'SSH', icon: 'terminal', kind: 'ssh' });
  if (ports.has(5900) || ports.has(5901)) list.push({ label: 'Bildschirmfreigabe (VNC)', short: 'VNC', icon: 'monitor', kind: 'vnc' });
  if (ports.has(21)) list.push({ label: 'FTP öffnen', short: 'FTP', icon: 'folder', kind: 'ftp' });
  return list;
}

function portAction(p) {
  if (WEB.has(p.port) || TLS.has(p.port)) return { kind: 'web', arg: p.port };
  return { 22: { kind: 'ssh' }, 139: { kind: 'smb' }, 445: { kind: 'smb' }, 5900: { kind: 'vnc' }, 5901: { kind: 'vnc' }, 3389: { kind: 'rdp' }, 21: { kind: 'ftp' } }[p.port];
}

// ---------- State ----------

const S = {
  os: 'windows', version: '', view: 'current', devices: new Map(), list: [], record: null,
  selection: new Set(), anchor: null, sort: { key: 'ip', dir: 1 }, search: '',
  favorites: new Set(), history: [], state: { scanning: false, paused: false, done: 0, total: 0 },
  network: { interfaces: [], current: null, gateway: '' }, settings: null, presets: {}, mcpConfig: '',
  rescanning: new Set(), autoRange: '', inspector: true,
};

const dateFmt = new Intl.DateTimeFormat('de-DE', { dateStyle: 'short', timeStyle: 'short' });
const fmtDate = (iso) => { const t = new Date(iso); return isNaN(t) ? '' : dateFmt.format(t); };

let toastTimer = 0;
function toast(text) {
  if (!text) return;
  const t = $('toast');
  t.textContent = text;
  t.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { t.hidden = true; }, 2600);
}

// ---------- Data flow ----------

function currentList() { return S.view === 'current' ? [...S.devices.values()] : S.list; }

async function loadView() {
  if (S.view === 'current') { S.record = null; render(); return; }
  const v = await api.View(S.view);
  S.list = v.devices || [];
  S.record = v.record || null;
  render();
}

function setView(view) {
  S.view = view;
  S.selection.clear();
  S.anchor = null;
  loadView();
}

function onBatch(b) {
  const wasScanning = S.state.scanning;
  S.state = b.state;
  if (b.state.scanning && !wasScanning && b.state.done === 0 && (b.devices || []).length === 0) S.devices.clear();
  for (const d of b.devices || []) S.devices.set(d.ip, d);
  for (const ip of b.rescanDone || []) S.rescanning.delete(ip);
  if (b.finished) {
    S.history = b.history || S.history;
    // remove devices of the previous scan that the engine no longer reports
  }
  scheduleRender();
}

function applyNetwork(info, announce) {
  const prev = S.network.current ? S.network.current.cidr : '';
  S.network = info;
  const cur = info.current;
  const field = $('range');
  if (cur && !S.state.scanning && (field.value === '' || field.value === S.autoRange)) {
    if (field.value !== cur.range) {
      field.value = cur.range;
      if (announce && prev !== cur.cidr) toast('Netzwerk erkannt: ' + cur.cidr);
    }
    S.autoRange = cur.range;
  }
  scheduleRender();
}

let renderQueued = false;
function scheduleRender() {
  if (renderQueued) return;
  renderQueued = true;
  requestAnimationFrame(() => { renderQueued = false; render(); });
}

// ---------- Rendering ----------

function render() {
  renderToolbar();
  renderNav();
  renderSummary();
  renderTable();
  renderStatus();
  renderInspector();
}

function renderToolbar() {
  const st = S.state;
  $('btnScan').hidden = st.scanning;
  $('btnPause').hidden = !st.scanning;
  $('btnStop').hidden = !st.scanning;
  $('range').disabled = st.scanning;
  const pause = $('btnPause');
  pause.replaceChildren(icon(st.paused ? 'play' : 'pause'), el('span', { text: st.paused ? 'Fortsetzen' : 'Pause' }));
  $('subtitle').textContent = st.scanning ? 'Scan läuft …' : S.network.current ? S.network.current.cidr : 'Netzwerkscanner';
}

function navItem(id, iconName, title, sub, badge, opts = {}) {
  const item = el('div', {
    class: 'nav-item' + (S.view === id ? ' active' : '') + (opts.static ? ' static' : ''), tabIndex: opts.static ? -1 : 0, role: opts.static ? null : 'button',
    onclick: opts.static ? null : () => setView(id),
    onkeydown: opts.static ? null : (e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); setView(id); } },
    oncontextmenu: opts.menu ? (e) => { e.preventDefault(); showMenu(e.clientX, e.clientY, opts.menu()); } : null,
  }, iconName ? icon(iconName, opts.iconClass) : null,
  el('div', { class: 'grow' }, el('div', { text: title, class: opts.mono ? 'num' : '' }), sub ? el('small', { text: sub }) : null),
  badge != null ? el('span', { class: 'badge', text: String(badge) }) : null);
  return item;
}

function renderNav() {
  const nav = $('nav');
  const scroll = nav.scrollTop;
  const kids = [
    el('div', { class: 'nav-title', text: 'Netzwerk' }),
    navItem('current', 'list', 'Ergebnisse', null, S.devices.size),
    navItem('favorites', 'star', 'Favoriten', null, S.favorites.size),
  ];
  if (S.history.length) {
    kids.push(el('div', { class: 'nav-title', text: 'Verlauf' }));
    for (const h of S.history) {
      kids.push(navItem(h.id, null, fmtDate(h.startedAt), `${h.range} · ${h.devices} Geräte`, null, {
        menu: () => [
          { label: 'Bereich übernehmen', icon: 'net', run: () => { $('range').value = h.range; } },
          '-',
          { label: 'Löschen', icon: 'trash', run: async () => { S.history = await api.DeleteHistory(h.id); if (S.view === h.id) setView('current'); else render(); } },
        ],
      }));
    }
  }
  kids.push(el('div', { class: 'nav-title', text: 'Aktuelles Netzwerk' }));
  const cur = S.network.current;
  if (cur) {
    const sub = [`${S.os === 'windows' ? 'Dieser PC' : 'Dieser Computer'}: ${cur.address}`, S.network.gateway ? `Router: ${S.network.gateway}` : ''].filter(Boolean);
    const item = navItem('net', 'wifi', cur.cidr, null, null, { static: true, mono: true, iconClass: 'on' });
    for (const s of sub) item.querySelector('.grow').append(el('small', { text: s, class: 'num' }));
    item.title = `Automatisch erkannt (${cur.name}). Wird beim Wechsel des Netzwerks aktualisiert.`;
    kids.push(item);
  } else {
    kids.push(navItem('net', 'wifi', 'Nicht verbunden', null, null, { static: true }));
  }
  nav.replaceChildren(...kids);
  nav.scrollTop = scroll;
}

function tile(cls, iconName, value, label, id) {
  return el('div', { class: 'tile' }, el('span', { class: 'tile-ic ' + cls }, icon(iconName)),
    el('div', {}, el('b', { text: value, id }), el('small', { text: label })));
}

function durationText() {
  const st = S.state;
  if (!st.startedAt) return '–';
  const end = st.scanning ? Date.now() : st.finishedAt ? new Date(st.finishedAt).getTime() : Date.now();
  const s = Math.max(0, Math.round((end - new Date(st.startedAt).getTime()) / 1000));
  return s < 60 ? `${s} s` : `${Math.floor(s / 60)} min ${s % 60} s`;
}

function renderSummary() {
  const box = $('summary');
  if (S.view === 'current') {
    const st = S.state;
    let open = 0;
    for (const d of S.devices.values()) open += d.ports.length;
    const kids = [el('div', { class: 'tiles' },
      tile('t-green', 'check', String(S.devices.size), 'Online'),
      tile('t-blue', 'door', String(open), 'Offene Ports'),
      tile('t-purple', 'scope', st.total ? `${st.done}/${st.total}` : '–', 'Geprüft'),
      tile('t-orange', 'timer', durationText(), 'Dauer', 'duration'))];
    if (st.scanning) {
      const bar = el('div', {});
      bar.style.width = (st.total ? (100 * st.done) / st.total : 0) + '%';
      kids.push(el('div', { class: 'progress' + (st.paused ? ' paused' : ''), role: 'progressbar' }, bar));
    }
    box.replaceChildren(...kids);
    box.hidden = false;
  } else if (S.record) {
    const r = S.record;
    box.replaceChildren(el('div', { class: 'hist-head' }, icon('clock'),
      el('div', { class: 'grow' }, el('b', { text: 'Gespeicherter Scan vom ' + fmtDate(r.startedAt) }),
        el('small', { text: `${r.range} · ${r.devices} Geräte · ${r.openPorts} offene Ports` })),
      el('button', { text: 'Erneut scannen', disabled: S.state.scanning, onclick: () => { $('range').value = r.range; startScan(); } })));
    box.hidden = false;
  } else {
    box.hidden = true;
  }
}

setInterval(() => { const d = $('duration'); if (d && S.state.scanning) d.textContent = durationText(); }, 1000);

const COLUMNS = [
  { key: 'status', title: '', cls: 'c-status', val: (d) => (d.alive ? 0 : 1) },
  { key: 'name', title: 'Name', cls: 'c-name', val: (d) => (displayName(d) || d.ip).toLowerCase() },
  { key: 'ip', title: 'IP-Adresse', cls: 'c-ip', val: (d) => d.ipValue },
  { key: 'vendor', title: 'Hersteller', cls: 'c-vendor', val: (d) => (d.vendor || '￿').toLowerCase() },
  { key: 'mac', title: 'MAC-Adresse', cls: 'c-mac', val: (d) => d.mac || '￿' },
  { key: 'services', title: 'Dienste', cls: 'c-services', val: (d) => d.ports.length },
  { key: 'latency', title: 'Latenz', cls: 'c-latency', val: (d) => (d.latencyMs == null ? Infinity : d.latencyMs) },
];

function searchText(d) {
  const parts = [d.ip, displayName(d), kindLabel(d.kind), d.dnsName, d.mdnsName, d.llmnrName, d.netbiosName, d.vendor, d.mac, d.workgroup, ...(d.shares || [])];
  for (const p of d.ports) parts.push(p.port, p.service, p.httpTitle, p.banner);
  return parts.filter(Boolean).join(' ').toLowerCase();
}

function visibleDevices() {
  const q = S.search.trim().toLowerCase();
  let list = currentList();
  if (q) list = list.filter((d) => searchText(d).includes(q));
  const col = COLUMNS.find((c) => c.key === S.sort.key) || COLUMNS[2];
  return list.slice().sort((a, b) => {
    const x = col.val(a), y = col.val(b);
    return (x < y ? -1 : x > y ? 1 : a.ipValue - b.ipValue) * S.sort.dir;
  });
}

function renderHead() {
  $('thead').replaceChildren(el('tr', {}, COLUMNS.map((c) => el('th', {
    class: c.cls + ' sortable', scope: 'col',
    onclick: () => { S.sort = { key: c.key, dir: S.sort.key === c.key ? -S.sort.dir : 1 }; render(); },
  }, c.title, el('span', { class: 'arrow', text: S.sort.key === c.key ? (S.sort.dir > 0 ? '▲' : '▼') : '' })))));
}

function kindIcon(kind, big) {
  const k = KINDS[kind] ? kind : 'unknown';
  return el('span', { class: `kind k-${k}` + (big ? ' big' : ''), title: kindLabel(k) }, icon(KINDS[k][1]));
}

function chipRow(ports, limit) {
  const seen = new Set();
  const chips = [];
  for (const p of ports) {
    const [label, color, key] = chipInfo(p);
    if (seen.has(key)) continue;
    seen.add(key);
    chips.push(el('span', { class: 'chip ' + color, text: label, title: `${p.port}/tcp · ${p.service}` }));
  }
  const row = el('div', { class: 'chips' }, chips.slice(0, limit));
  if (chips.length > limit) row.append(el('span', { class: 'more', text: '+' + (chips.length - limit) }));
  return row;
}

let shown = [];

function renderTable() {
  renderHead();
  shown = visibleDevices();
  const body = $('tbody');
  const rows = shown.map((d, index) => {
    const name = displayName(d);
    const remembered = !d.customName && !discoveredName(d) && !!d.rememberedName;
    const lat = d.latencyMs == null ? '–' : d.latencyMs < 1 ? '< 1 ms' : Math.round(d.latencyMs) + ' ms';
    const latCls = d.latencyMs == null ? 'faint' : d.latencyMs < 20 ? '' : d.latencyMs < 100 ? 'lat-warn' : 'lat-bad';
    return el('tr', {
      class: (S.selection.has(d.ip) ? 'selected' : '') + (d.alive ? '' : ' offline'), tabIndex: 0, dataset: { ip: d.ip },
      onclick: (e) => selectRow(d.ip, index, e),
      ondblclick: () => { const a = actionsFor(d)[0]; if (a) runAction(d, a); },
      oncontextmenu: (e) => { e.preventDefault(); if (!S.selection.has(d.ip)) selectRow(d.ip, index, {}); showMenu(e.clientX, e.clientY, deviceMenu(d)); },
      onkeydown: (e) => rowKey(e, index),
    },
    el('td', {}, el('div', { class: 'cell-status' }, el('span', { class: 'dot' + (d.alive ? ' on' : ''), title: d.alive ? 'Online' : 'Offline' }), kindIcon(d.kind))),
    el('td', {}, el('div', { class: 'name-main' + (name ? '' : ' none') + (remembered ? ' remembered' : '') },
      el('span', { text: name || '–', title: d.customName ? 'Eigener Name' : remembered ? 'Aus früherem Scan bekannt' : name }),
      d.isGateway ? el('span', { class: 'tag indigo', text: 'Gateway' }) : null,
      S.favorites.has(favKey(d)) ? el('span', { class: 'star', title: 'Favorit' }, icon('starFill')) : null,
      S.rescanning.has(d.ip) ? el('span', { class: 'spinner' }) : null),
    el('div', { class: 'name-sub', text: kindLabel(d.kind) })),
    el('td', { class: 'num', text: d.ip }),
    el('td', { class: d.vendor && !d.randomizedMAC ? '' : 'muted', text: d.vendor || '–', title: d.vendor || '' }),
    el('td', { class: 'mono' + (d.mac ? '' : ' faint'), text: d.mac || '–' }),
    el('td', {}, d.ports.length ? chipRow(d.ports, 3) : el('span', { class: 'faint', text: '–' })),
    el('td', { class: 'num ' + latCls, text: lat }));
  });
  body.replaceChildren(...rows);
  renderEmpty();
}

function renderEmpty() {
  const box = $('empty');
  if (shown.length) { box.hidden = true; $('table').hidden = false; return; }
  $('table').hidden = true;
  box.hidden = false;
  if (S.search.trim()) {
    box.replaceChildren(icon('search'), el('h2', { text: 'Keine Treffer' }), el('p', { text: `Nichts gefunden für „${S.search.trim()}“.` }));
  } else if (S.view === 'favorites') {
    box.replaceChildren(icon('star'), el('h2', { text: 'Noch keine Favoriten' }), el('p', { text: 'Markiere Geräte über das Kontextmenü oder den Stern in den Details als Favorit.' }));
  } else if (S.view !== 'current') {
    box.replaceChildren(el('h2', { text: 'Keine Geräte in diesem Scan' }));
  } else {
    const st = S.state;
    const kids = [el('div', { class: 'radar' + (st.scanning ? ' active' : '') }, el('i'), el('i'), el('i'), el('b', {}, icon('net'))),
      el('h2', { text: st.scanning ? 'Suche nach Geräten …' : 'Bereit zum Scannen' }),
      el('p', { class: 'num', text: st.scanning ? `${st.done} von ${st.total} Adressen geprüft` : S.network.current ? `Dein Netzwerk ${S.network.current.cidr} wurde automatisch erkannt.` : 'Gib oben einen IP-Bereich ein und starte den Scan.' })];
    if (!st.scanning) kids.push(el('button', { class: 'primary', onclick: startScan }, icon('play'), el('span', { text: ($('range').value || 'Netzwerk') + ' scannen' })));
    box.replaceChildren(...kids);
  }
}

function renderStatus() {
  const st = S.state;
  const kids = [];
  if (st.scanning) kids.push(el('span', {}, el('span', { class: 'spinner' }), ' ', st.paused ? 'Pausiert' : 'Scan läuft'));
  kids.push(el('span', { class: 'num' }, el('span', { class: 'sdot on' }), `${S.devices.size} online`));
  if (st.total > 0) kids.push(el('span', { class: 'num' }, el('span', { class: 'sdot' }), `${Math.max(0, st.done - S.devices.size)} keine Reaktion`));
  if (S.selection.size) kids.push(el('span', { class: 'right num', text: `${S.selection.size} ausgewählt` }));
  $('status').replaceChildren(...kids);
}

// ---------- Selection ----------

function selectRow(ip, index, e) {
  if (e.shiftKey && S.anchor != null) {
    const [a, b] = [Math.min(S.anchor, index), Math.max(S.anchor, index)];
    S.selection = new Set(shown.slice(a, b + 1).map((d) => d.ip));
  } else if (e.ctrlKey || e.metaKey) {
    if (S.selection.has(ip)) S.selection.delete(ip); else S.selection.add(ip);
    S.anchor = index;
  } else {
    S.selection = new Set([ip]);
    S.anchor = index;
  }
  render();
  const row = $('tbody').children[index];
  if (row && e.type) row.focus({ preventScroll: true });
}

function rowKey(e, index) {
  if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
    e.preventDefault();
    const next = Math.max(0, Math.min(shown.length - 1, index + (e.key === 'ArrowDown' ? 1 : -1)));
    S.selection = new Set([shown[next].ip]);
    S.anchor = next;
    render();
    const row = $('tbody').children[next];
    if (row) { row.focus(); row.scrollIntoView({ block: 'nearest' }); }
  } else if (e.key === 'Enter') {
    const d = shown[index];
    const a = d && actionsFor(d)[0];
    if (a) runAction(d, a);
  } else if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'a') {
    e.preventDefault();
    S.selection = new Set(shown.map((d) => d.ip));
    render();
  }
}

// ---------- Device actions ----------

async function runAction(d, a) {
  const msg = await api.Action(S.view, d.ip, a.kind, a.arg || 0);
  if (msg) toast(msg);
}

function copy(text) { api.Copy(String(text)); toast('In die Zwischenablage kopiert'); }

async function toggleFavorite(d) {
  S.favorites = new Set(await api.ToggleFavorite(S.view, d.ip));
  if (S.view === 'favorites') loadView(); else render();
}

async function rescan(d) {
  if (S.state.scanning) return;
  const msg = await api.Rescan(d.ip);
  if (msg) { toast(msg); return; }
  S.rescanning.add(d.ip);
  if (S.view !== 'current') setView('current'); else render();
}

async function wake(d) { toast(await api.Wake(S.view, d.ip)); }

function deviceMenu(d) {
  const items = actionsFor(d).map((a) => ({ label: a.label, icon: a.icon, run: () => runAction(d, a) }));
  if (items.length) items.push('-');
  const fav = S.favorites.has(favKey(d));
  items.push({ label: fav ? 'Aus Favoriten entfernen' : 'Zu Favoriten hinzufügen', icon: 'star', run: () => toggleFavorite(d) });
  items.push({ label: 'Umbenennen …', icon: 'pencil', run: () => renameDialog(d) });
  items.push({ label: 'Gerät erneut scannen', icon: 'refresh', disabled: S.state.scanning, run: () => rescan(d) });
  if (d.mac) items.push({ label: 'Wake-on-LAN senden', icon: 'power', run: () => wake(d) });
  items.push('-', { label: 'IP-Adresse kopieren', icon: 'copy', run: () => copy(d.ip) });
  if (d.mac) items.push({ label: 'MAC-Adresse kopieren', icon: 'copy', run: () => copy(d.mac) });
  if (displayName(d)) items.push({ label: 'Name kopieren', icon: 'copy', run: () => copy(displayName(d)) });
  return items;
}

// ---------- Inspector ----------

function infoRow(label, value, opts = {}) {
  const row = el('div', { class: 'row' }, el('span', { text: label }),
    el('span', { class: 'val sel-text' + (opts.mono ? ' mono' : '') + (value ? '' : ' faint'), text: value || '–' }));
  if (opts.copy && value) row.append(el('button', { class: 'ghost', title: 'Kopieren', 'aria-label': label + ' kopieren', onclick: () => copy(value) }, icon('copy')));
  return row;
}

function renderInspector() {
  const box = $('inspector');
  if (!S.inspector) return;
  const selected = currentList().filter((d) => S.selection.has(d.ip));
  if (selected.length !== 1) {
    box.replaceChildren(el('div', { class: 'insp-empty' }, icon('pointer'),
      el('b', { text: selected.length > 1 ? `${selected.length} Geräte ausgewählt` : 'Kein Gerät ausgewählt' }),
      el('span', { text: selected.length > 1 ? 'Über „Exportieren“ kannst du die Auswahl als JSON sichern.' : 'Wähle ein Gerät aus der Liste, um Details, Dienste und Aktionen zu sehen.' })));
    return;
  }
  const d = selected[0];
  const scroll = box.dataset.ip === d.ip ? box.scrollTop : 0;
  box.dataset.ip = d.ip;
  const fav = S.favorites.has(favKey(d));
  const name = displayName(d);
  const kids = [];

  kids.push(el('div', { class: 'insp-head' }, kindIcon(d.kind, true),
    el('div', { class: 'grow' }, el('h2', { class: 'sel-text', text: name || d.ip }), el('div', { class: 'muted', text: kindLabel(d.kind) }),
      el('div', { class: 'line' }, el('span', { class: 'dot' + (d.alive ? ' on' : '') }), el('span', { text: d.alive ? 'Online' : 'Offline' }),
        d.isGateway ? el('span', { class: 'tag indigo', text: 'Gateway' }) : null,
        d.randomizedMAC ? el('span', { class: 'tag orange', text: 'Private MAC' }) : null)),
    el('button', { class: 'fav-btn' + (fav ? ' on' : ''), title: 'Favorit', 'aria-label': 'Favorit', 'aria-pressed': String(fav), onclick: () => toggleFavorite(d) }, icon(fav ? 'starFill' : 'star'))));

  const acts = actionsFor(d).slice(0, 6).map((a) => el('button', { title: a.label, onclick: () => runAction(d, a) }, icon(a.icon), el('span', { text: a.short })));
  acts.push(el('button', { disabled: S.state.scanning || S.rescanning.has(d.ip), onclick: () => rescan(d) }, icon('refresh'), el('span', { text: 'Erneut scannen' })));
  if (d.mac) acts.push(el('button', { onclick: () => wake(d) }, icon('power'), el('span', { text: 'Wake-on-LAN' })));
  kids.push(el('div', { class: 'actions' }, acts));

  kids.push(el('div', { class: 'card-title', text: 'Netzwerk' }), el('div', { class: 'card' },
    infoRow('IP-Adresse', d.ip, { mono: true, copy: true }), infoRow('MAC-Adresse', d.mac, { mono: true, copy: true }),
    infoRow('Hersteller', d.vendor), infoRow('Antwortzeit', d.latencyMs == null ? '' : d.latencyMs.toFixed(1).replace('.', ',') + ' ms'),
    infoRow('Erkannt über', (d.detectedBy || []).map((s) => DETECT[s] || s).join(', ')),
    d.lastSeen ? infoRow('Zuletzt gesehen', fmtDate(d.lastSeen)) : null));

  const own = el('div', { class: 'row' }, el('span', { text: 'Eigener Name' }), el('span', { class: 'val' + (d.customName ? '' : ' faint'), text: d.customName || '–' }),
    el('button', { class: 'ghost', title: 'Umbenennen', 'aria-label': 'Umbenennen', onclick: () => renameDialog(d) }, icon('pencil')));
  kids.push(el('div', { class: 'card-title', text: 'Namen' }), el('div', { class: 'card' }, own,
    !discoveredName(d) && d.rememberedName ? infoRow('Früher bekannt als', d.rememberedName, { copy: true }) : null,
    infoRow('NetBIOS', d.netbiosName, { copy: true }), infoRow('Arbeitsgruppe', d.workgroup),
    infoRow('Bonjour / mDNS', d.mdnsName, { copy: true }), infoRow('DNS', d.dnsName || d.llmnrName, { copy: true })));

  const ports = d.ports.map((p) => {
    const a = portAction(p);
    return el('div', { class: 'port' }, el('span', { class: 'no mono', text: String(p.port) }),
      el('div', { class: 'grow sel-text' }, el('b', { text: p.service }),
        p.httpTitle ? el('div', { text: `„${p.httpTitle}“` }) : null, p.httpServer ? el('div', { class: 'faint', text: p.httpServer }) : null,
        p.banner ? el('div', { class: 'mono', text: p.banner }) : null),
      a ? el('button', { class: 'ghost', title: 'Öffnen', 'aria-label': `Port ${p.port} öffnen`, onclick: () => runAction(d, a) }, icon('external')) : null);
  });
  kids.push(el('div', { class: 'card-title', text: `Offene Ports (${d.ports.length})` }),
    el('div', { class: 'card' }, ports.length ? ports : el('div', { class: 'row muted', text: 'Keine offenen Ports aus der Portliste gefunden.' })));

  if ((d.shares || []).length) {
    kids.push(el('div', { class: 'card-title', text: 'Freigaben' }), el('div', { class: 'card' }, d.shares.map((s, i) =>
      el('button', { class: 'share', onclick: () => runAction(d, { kind: 'share', arg: i }) }, icon('folder'), el('span', { class: 'grow', text: s }), icon('external', 'small')))));
  }
  box.replaceChildren(...kids);
  box.scrollTop = scroll;
}

// ---------- Menus ----------

function showMenu(x, y, items) {
  const menu = $('menu');
  menu.replaceChildren(...items.map((it) => {
    if (it === '-') return el('hr');
    if (it.title) return el('div', { class: 'mtitle', text: it.title });
    return el('button', { disabled: it.disabled, role: 'menuitem', onclick: () => { hideMenu(); it.run(); } }, it.icon ? icon(it.icon) : null, el('span', { text: it.label }));
  }));
  menu.hidden = false;
  const r = menu.getBoundingClientRect();
  menu.style.left = Math.max(4, Math.min(x, innerWidth - r.width - 8)) + 'px';
  menu.style.top = Math.max(4, Math.min(y, innerHeight - r.height - 8)) + 'px';
  const first = menu.querySelector('button:not(:disabled)');
  if (first) first.focus();
}
function hideMenu() { $('menu').hidden = true; }
function menuBelow(btn, items) { const r = btn.getBoundingClientRect(); showMenu(r.left, r.bottom + 4, items); }

document.addEventListener('mousedown', (e) => { if (!$('menu').hidden && !$('menu').contains(e.target)) hideMenu(); });
window.addEventListener('blur', hideMenu);
$('menu').addEventListener('keydown', (e) => {
  const btns = [...$('menu').querySelectorAll('button:not(:disabled)')];
  const i = btns.indexOf(document.activeElement);
  if (e.key === 'ArrowDown') { e.preventDefault(); (btns[i + 1] || btns[0]).focus(); }
  if (e.key === 'ArrowUp') { e.preventDefault(); (btns[i - 1] || btns[btns.length - 1]).focus(); }
  if (e.key === 'Escape') { e.stopPropagation(); hideMenu(); }
});

// ---------- Dialogs ----------

function openDialog(wide, ...kids) {
  const dlg = $('dlg');
  dlg.className = wide ? 'wide' : '';
  dlg.replaceChildren(...kids);
  if (!dlg.open) dlg.showModal();
  return dlg;
}

function confirmDialog(title, text, okLabel) {
  return new Promise((resolve) => {
    const dlg = openDialog(false, el('div', { class: 'dlg-body' }, el('h3', { text: title }), el('p', { text })),
      el('div', { class: 'dlg-foot' }, el('button', { text: 'Abbrechen', onclick: () => dlg.close('no') }),
        el('button', { class: 'primary', text: okLabel, onclick: () => dlg.close('yes') })));
    dlg.returnValue = 'no';
    dlg.addEventListener('close', () => resolve(dlg.returnValue === 'yes'), { once: true });
  });
}

function messageDialog(title, text) {
  const dlg = openDialog(false, el('div', { class: 'dlg-body' }, el('h3', { text: title }), el('p', { text })),
    el('div', { class: 'dlg-foot' }, el('button', { class: 'primary', text: 'OK', onclick: () => dlg.close() })));
}

function renameDialog(d) {
  const input = el('input', { class: 'field', type: 'text', maxLength: 80, value: d.customName || '', placeholder: discoveredName(d) || 'z. B. Empfang-PC', 'aria-label': 'Name' });
  const save = async (name) => {
    dlg.close();
    await api.Rename(S.view, d.ip, name);
    const key = favKey(d);
    for (const x of [...S.devices.values(), ...S.list]) if (favKey(x) === key) x.customName = name.trim() || undefined;
    render();
  };
  const dlg = openDialog(false, el('div', { class: 'dlg-body' }, el('h3', { text: 'Gerät umbenennen' }),
    el('p', { class: 'num', text: `${d.ip} · ${d.mac || 'keine MAC'}` }), input,
    el('div', { class: 'hint', text: d.mac && !d.randomizedMAC ? 'Der Name wird an die MAC-Adresse gebunden und bleibt auch bei neuer IP erhalten.' : 'Der Name wird an die IP-Adresse gebunden.' })),
  el('div', { class: 'dlg-foot' }, d.customName ? el('button', { class: 'danger left', text: 'Zurücksetzen', onclick: () => save('') }) : null,
    el('button', { text: 'Abbrechen', onclick: () => dlg.close() }), el('button', { class: 'primary', text: 'Sichern', onclick: () => save(input.value) })));
  input.addEventListener('keydown', (e) => { if (e.key === 'Enter') save(input.value); });
  input.focus();
  input.select();
}

function settingsDialog(startTab) {
  const s = { ...S.settings };
  let tab = startTab || 'scan';
  const body = el('div', { class: 'dlg-body' });
  const tabs = el('div', { class: 'tabs', role: 'tablist' });
  const TABS = [['scan', 'Scan'], ['ports', 'Ports'], ['detect', 'Erkennung'], ['mcp', 'KI (MCP)']];

  const slider = (label, key, min, max, step, fmt) => {
    const out = el('output', { text: fmt(s[key]) });
    return el('div', { class: 'form-row' }, el('span', { text: label }),
      el('input', { type: 'range', min, max, step, value: s[key], 'aria-label': label, oninput: (e) => { s[key] = Number(e.target.value); out.textContent = fmt(s[key]); } }), out);
  };
  const check = (label, key) => el('label', { class: 'check' }, el('input', { type: 'checkbox', checked: s[key], onchange: (e) => { s[key] = e.target.checked; } }), el('span', { text: label }));
  const secs = (v) => v.toFixed(1).replace('.', ',') + ' s';

  const draw = () => {
    tabs.replaceChildren(...TABS.map(([id, label]) => el('button', { class: tab === id ? 'on' : '', role: 'tab', text: label, onclick: () => { tab = id; draw(); } })));
    if (tab === 'scan') {
      body.replaceChildren(slider('Parallele Hosts', 'concurrency', 8, 256, 8, (v) => String(v)), slider('Ping-Versuche', 'pingAttempts', 1, 5, 1, (v) => String(v)),
        el('div', { class: 'hint', text: 'Mehr parallele Hosts beschleunigen große Scans, können aber Firewalls oder schwache WLANs belasten.' }),
        slider('Ping-Timeout', 'pingTimeout', 0.2, 3, 0.1, secs), slider('Port-Timeout', 'portTimeout', 0.2, 3, 0.1, secs));
    } else if (tab === 'ports') {
      const count = el('div', { class: 'hint' });
      const area = el('textarea', { class: 'field mono', value: s.customPorts, spellcheck: false, 'aria-label': 'Eigene Ports',
        oninput: async (e) => { s.customPorts = e.target.value; count.textContent = `${await api.CountPorts(s.customPorts)} Ports · Kommagetrennt, Bereiche mit Bindestrich, z. B. 22, 80-90, 443`; } });
      const sel = el('select', { class: 'field', 'aria-label': 'Portliste', onchange: (e) => { s.portPreset = e.target.value; draw(); } },
        [['standard', 'Standard (rund 50 gängige Ports)'], ['web', 'Nur Web & Fernzugriff'], ['wellKnown', 'Well-Known (1–1024)'], ['custom', 'Benutzerdefiniert']]
          .map(([v, t]) => el('option', { value: v, text: t, selected: s.portPreset === v })));
      body.replaceChildren(el('div', { class: 'form-row' }, el('span', { text: 'Portliste' }), sel));
      if (s.portPreset === 'custom') { body.append(area, count); area.dispatchEvent(new Event('input')); }
      else body.append(el('div', { class: 'hint', text: 'Enthalten:' }), el('pre', { class: 'code sel-text', text: S.presets[s.portPreset] || '' }));
      body.lastChild.style.whiteSpace = 'pre-wrap';
    } else if (tab === 'detect') {
      body.replaceChildren(el('div', { class: 'card-title', text: 'Gerätenamen' }), check('DNS-Rückwärtsauflösung', 'resolveDNS'),
        check('NetBIOS (Windows-Namen, Arbeitsgruppe)', 'resolveNetBIOS'), check('mDNS / Bonjour', 'resolveMDNS'),
        el('div', { class: 'card-title', text: 'Erkennung & Dienste' }), check('ARP (findet Geräte, die Ping blockieren)', 'useARP'),
        check('Webseiten-Titel lesen (HTTP/HTTPS)', 'fetchHTTPTitles'), check('Dienst-Banner lesen (SSH, FTP, …)', 'grabBanners'));
    } else {
      body.replaceChildren(el('p', { text: 'Lanqube kann als MCP-Server von KI-Assistenten wie Claude genutzt werden. Der Assistent kann dann auf deine Bitte hin das Netzwerk scannen und die Ergebnisse auswerten.' }),
        el('div', { class: 'hint', text: 'Konfiguration (z. B. für Claude Desktop):' }), el('pre', { class: 'code sel-text', text: S.mcpConfig }),
        el('button', { text: 'Konfiguration kopieren', onclick: () => copy(S.mcpConfig) }),
        el('div', { class: 'hint', text: 'Die Verbindung läuft nur lokal über Standard-Ein-/Ausgabe. Es wird kein Netzwerk-Port geöffnet. Öffentliche Adressen scannt Lanqube über MCP nur nach ausdrücklicher Freigabe.' }));
    }
  };
  draw();
  const dlg = openDialog(true, tabs, body, el('div', { class: 'dlg-foot' },
    el('span', { class: 'left muted', text: 'Lanqube ' + S.version }),
    el('button', { text: 'Abbrechen', onclick: () => dlg.close() }),
    el('button', { class: 'primary', text: 'Sichern', onclick: async () => { S.settings = await api.SaveSettings(s); dlg.close(); } })));
}

// ---------- Commands ----------

async function startScan(confirmed) {
  if (S.state.scanning) return;
  const range = $('range').value;
  const r = await api.StartScan(range, confirmed === true);
  if (r.needConfirm) {
    const ok = await confirmDialog('Öffentliche Adressen scannen?',
      'Der Bereich enthält Adressen außerhalb privater Netzwerke. Scanne nur Systeme, die dir gehören oder für die du eine ausdrückliche Erlaubnis hast.', 'Trotzdem scannen');
    if (ok) startScan(true);
    return;
  }
  if (r.error) { messageDialog('Hinweis', r.error); return; }
  S.devices.clear();
  S.selection.clear();
  S.state = { scanning: true, paused: false, done: 0, total: r.total, startedAt: new Date().toISOString(), finishedAt: null, range };
  if (S.view !== 'current') setView('current'); else render();
}

async function doExport(format, onlySelected) {
  const ips = onlySelected ? [...S.selection] : [];
  toast(await api.Export(S.view, format, ips));
}

async function doImport() {
  const r = await api.Import();
  if (r.error) { messageDialog('Hinweis', r.error); return; }
  if (r.id) { S.history = r.history; setView(r.id); }
}

async function detectNetwork() {
  S.autoRange = $('range').value; // allow the detected range to replace what is in the field
  const info = await api.Network();
  if (!info.current) { toast('Kein Netzwerk gefunden'); return; }
  applyNetwork(info, false);
  toast('Netzwerk erkannt: ' + info.current.cidr);
}

$('btnScan').addEventListener('click', () => startScan());
$('btnStop').addEventListener('click', () => api.StopScan());
$('btnPause').addEventListener('click', async () => { S.state.paused = await api.TogglePause(); render(); });
$('range').addEventListener('keydown', (e) => { if (e.key === 'Enter') startScan(); });
$('search').addEventListener('input', (e) => { S.search = e.target.value; render(); });
$('btnInspector').addEventListener('click', () => { S.inspector = !S.inspector; $('app').classList.toggle('no-inspector', !S.inspector); render(); });
$('btnSettings').addEventListener('click', () => settingsDialog());
$('sponsor').addEventListener('click', () => api.OpenWebsite());
$('btnExport').addEventListener('click', (e) => menuBelow(e.currentTarget, [
  { label: 'Als JSON exportieren …', icon: 'export', run: () => doExport('json', false) },
  { label: 'Auswahl als JSON exportieren …', icon: 'export', disabled: S.selection.size === 0, run: () => doExport('json', true) },
  { label: 'Als CSV exportieren (Excel) …', icon: 'export', run: () => doExport('csv', false) },
  '-',
  { label: 'JSON-Scan importieren …', icon: 'folder', run: doImport },
]));
$('rangeMenu').addEventListener('click', () => {
  const set = (v) => () => { $('range').value = v; $('range').focus(); };
  const items = [{ label: 'Aktuelles Netzwerk erkennen', icon: 'wifi', run: detectNetwork }, { title: 'Lokale Netzwerke' }];
  for (const i of S.network.interfaces) items.push({ label: `${i.cidr} — ${i.name}`, run: set(i.range) });
  items.push({ title: 'Beispiele' }, { label: '192.168.0.1 - 192.168.0.254', run: set('192.168.0.1 - 192.168.0.254') },
    { label: '10.0.0.0/24', run: set('10.0.0.0/24') }, { label: '192.168.1.1-50, 192.168.1.200', run: set('192.168.1.1-50, 192.168.1.200') });
  menuBelow($('rangeBox'), items);
});

document.addEventListener('keydown', (e) => {
  const mod = e.ctrlKey || e.metaKey;
  if ($('dlg').open) return;
  if (e.key === 'F5' || (mod && e.key.toLowerCase() === 'r')) { e.preventDefault(); startScan(); }
  else if (e.key === 'Escape' && !$('menu').hidden) hideMenu();
  else if (e.key === 'Escape' && S.state.scanning) api.StopScan();
  else if (mod && e.key.toLowerCase() === 'f') { e.preventDefault(); $('search').focus(); $('search').select(); }
  else if (mod && e.key.toLowerCase() === 'e') { e.preventDefault(); doExport('json', e.shiftKey); }
  else if (mod && e.key.toLowerCase() === 'd') {
    e.preventDefault();
    const d = currentList().find((x) => S.selection.has(x.ip));
    if (d) toggleFavorite(d);
  }
});
document.addEventListener('contextmenu', (e) => { if (!e.target.closest('input, textarea, .sel-text')) e.preventDefault(); });

// ---------- Start ----------

(async function start() {
  $('logo').append(icon('nodes'));
  const init = await api.Init();
  S.os = init.os; S.version = init.version; S.settings = init.settings; S.presets = init.presets || {}; S.mcpConfig = init.mcpConfig || '';
  S.favorites = new Set(init.favorites || []);
  S.history = init.history || [];
  S.state = init.state;
  for (const d of init.devices || []) S.devices.set(d.ip, d);
  if (S.os !== 'windows') KINDS.thisMac[0] = 'Dieser Computer';
  applyNetwork(init.network, false);   // fills in the network this computer is in right now
  if (!$('range').value) $('range').value = '192.168.1.1 - 192.168.1.254';
  rt.EventsOn('scan', onBatch);
  rt.EventsOn('network', (info) => applyNetwork(info, true));
  render();
  if (api.DevReport) { // development build only
    const violations = [];
    document.addEventListener('securitypolicyviolation', (e) => violations.push(e.violatedDirective + ' ' + e.blockedURI));
    setTimeout(() => api.DevReport(JSON.stringify({ range: $('range').value, nav: $('nav').children.length, history: S.history.length,
      network: S.network.current && S.network.current.cidr, bg: getComputedStyle(document.body).backgroundColor, violations })), 800);
  }
})();
