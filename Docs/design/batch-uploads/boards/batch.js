// One renderer for the clickable board and every still. SHOW(state) draws, the queue below moves the state.
const BATCH = (() => {
const LIGHT = `<svg xmlns="http://www.w3.org/2000/svg" width="400" height="240" viewBox="0 0 400 240" fill="none" aria-hidden="true"><defs><pattern id="dots-teal-ledger-scene" width="14" height="14" patternUnits="userSpaceOnUse"><circle cx="3" cy="3" r="1.1" fill="#5A968F" opacity=".35"></circle></pattern></defs><rect width="400" height="240" fill="#E3F0EE"></rect><rect width="400" height="240" fill="url(#dots-teal-ledger-scene)"></rect><g transform="rotate(-3 200 150)"><rect x="88" y="42" width="236" height="230" rx="9" fill="#FFFCF3" stroke="#245F5A" stroke-width="3"></rect><path d="M88 51a9 9 0 0 1 9-9h218a9 9 0 0 1 9 9v31H88z" fill="#245F5A"></path><text x="236" y="72" text-anchor="middle" fill="#FFFCF3" font-family="Inter,system-ui,sans-serif" font-weight="600" font-size="19">Dr</text><text x="290" y="72" text-anchor="middle" fill="#FFFCF3" font-family="Inter,system-ui,sans-serif" font-weight="600" font-size="19">Cr</text><path d="M208 82V272M264 82V272M88 130H324M88 176H324M88 222H324" stroke="#245F5A" stroke-width="1.6" opacity=".55"></path><path d="M106 106H180M106 152H190M120 198H176M222 106H250M276 152H310M222 198H246M276 198H304" stroke="#245F5A" stroke-width="5" stroke-linecap="round"></path></g></svg>`, DARK = `<svg xmlns="http://www.w3.org/2000/svg" width="400" height="240" viewBox="0 0 400 240" fill="none" aria-hidden="true"><defs><pattern id="dots-d-teal-ledger-scene" width="14" height="14" patternUnits="userSpaceOnUse"><circle cx="3" cy="3" r="1.1" fill="#5A968F" opacity=".35"></circle></pattern></defs><rect width="400" height="240" fill="#1C2F2D"></rect><rect width="400" height="240" fill="url(#dots-d-teal-ledger-scene)"></rect><g transform="rotate(-3 200 150)"><rect x="88" y="42" width="236" height="230" rx="9" fill="#182220" stroke="#8FCBC3" stroke-width="3"></rect><path d="M88 51a9 9 0 0 1 9-9h218a9 9 0 0 1 9 9v31H88z" fill="#8FCBC3"></path><text x="236" y="72" text-anchor="middle" fill="#182220" font-family="Inter,system-ui,sans-serif" font-weight="600" font-size="19">Dr</text><text x="290" y="72" text-anchor="middle" fill="#182220" font-family="Inter,system-ui,sans-serif" font-weight="600" font-size="19">Cr</text><path d="M208 82V272M264 82V272M88 130H324M88 176H324M88 222H324" stroke="#8FCBC3" stroke-width="1.6" opacity=".55"></path><path d="M106 106H180M106 152H190M120 198H176M222 106H250M276 152H310M222 198H246M276 198H304" stroke="#8FCBC3" stroke-width="5" stroke-linecap="round"></path></g></svg>`;
const esc = s => String(s ?? '').replace(/[&<>"']/g, c => `&#${c.charCodeAt()};`);
const ic = (d, w = 14, s = 2) => `<svg width="${w}" height="${w}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="${s}" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="${d}"/></svg>`;
const PRE = 'M50 32h44v114.4l90.5-52.2 22 38.1L50 222.6z';
const mark = (w, f = 'currentColor') => `<svg width="${w}" height="${w}" viewBox="0 0 256 256" aria-hidden="true"><path d="${PRE}" fill="${f}"/></svg>`;
const lineMark = `<svg width="14" height="14" viewBox="0 0 256 256" aria-hidden="true"><path d="${PRE}" fill="none" stroke="currentColor" stroke-width="20" stroke-linejoin="round"/></svg>`;
const drawMark = `<svg class="dm" width="18" height="18" viewBox="0 0 256 256" aria-hidden="true"><path pathLength="1" d="${PRE}"/></svg>`;
const R = {
  tick: ic('M5 12.5l4.5 4.5L19 7.5', 10, 3.6), x: ic('M6 6l12 12M18 6L6 18', 12), up: ic('M12 19V5M6 11l6-6 6 6', 15, 2.4), down: ic('M6 9l6 6 6-6', 12, 2.2), in: ic('M12 4v11M7 10.5l5 5 5-5M5 20h14', 16, 2),
  spark: ic('M11 4l1.9 5.1L18 11l-5.1 1.9L11 18l-1.9-5.1L4 11l5.1-1.9zM19 15.5v5M16.5 18h5', 14, 1.9), hist: ic('M4 12a8 8 0 1 0 2.5-5.8L4 8.5M4 4v4.5h4.5M12 8v4.5l3 1.8', 14, 1.8), edit: ic('M12 4H5v15h15v-7M19 3.5l1.5 1.5L12 13.5l-3 .8.8-3z', 14, 1.8),
  grid: ic('M4 4h7v7H4zM13 4h7v7h-7zM4 13h7v7H4zM13 13h7v7h-7z', 15, 1.8), cards: ic('M7 7h13v12H7zM4 4h13v3M4 4v12h3', 15, 1.8), pen: ic('M4 20h4L19 9l-4-4L4 16zM13 7l4 4', 15, 1.8), gear: ic('M12 9a3 3 0 1 0 0 6a3 3 0 1 0 0-6M12 3v3M12 18v3M3 12h3M18 12h3M5.6 5.6l2.1 2.1M16.3 16.3l2.1 2.1M5.6 18.4l2.1-2.1M16.3 7.7l2.1-2.1', 15, 1.8),
  folder: ic('M3.5 6h6l2 2.5h9V19h-17z', 18, 1.7), warn: ic('M12 4L2.8 20h18.4zM12 10v4.5M12 17.2v.1', 15, 2), pause: '<svg width="10" height="10" viewBox="0 0 10 10" aria-hidden="true"><path d="M1.5 1h2.5v8H1.5zM6 1h2.5v8H6z" fill="currentColor"/></svg>',
  led: 'M4 5h16v14H4zM4 9.5h16M11 9.5V19', psy: 'M3.5 12a5 5 0 1 0 10 0a5 5 0 1 0-10 0M10.5 12a5 5 0 1 0 10 0a5 5 0 1 0-10 0'
};
const tile = (w = 20, c = 'fin') => `<span class="tile ${c}" style="width:${w}px;height:${w}px">${ic(c === 'fin' ? R.led : R.psy, Math.round(w * .62))}</span>`;
const key = t => `<span class="ky">${t}</span>`, two = n => String(n).padStart(2, '0'), pl = (n, w, p) => `${n} ${n === 1 ? w : p || w + 's'}`;
const names = l => l.length < 3 ? l.join(' and ') : l.slice(0, -1).join(', ') + ' and ' + l.at(-1);
const btn = (t, a, c = '', more = '') => `<button type="button" class="btn ${c}" data-a="${a}" ${more}>${t}</button>`;
const ART = {
  pages: `<div class="art3 ab" aria-hidden="true"><i></i>${[0, 1, 2].map(i => `<p><b></b><u style="--i:${i * 2}"></u><u style="--i:${i * 2 + 1}"></u></p>`).join('')}</div>`,
  slides: `<div class="art3 sd" aria-hidden="true">${[2, 1, 0].map(k => `<i class="s${k}">${k ? '' : '<b></b><u style="--i:0"></u><u style="--i:1"></u><u style="--i:2"></u>'}</i>`).join('')}</div>`,
  notes: `<div class="art3 nts" aria-hidden="true">${[0, 1, 2].map(i => `<p style="--i:${i}"><s></s></p>`).join('')}<p class="nw"><s></s></p></div>`,
  topics: `<div class="art3 tps" aria-hidden="true">${[1, 0, 1, 1].map((h, i) => `<p class="${h ? 'h' : ''}" style="--i:${i}"><b></b><s></s></p>`).join('')}</div>`
};
const MOD = 'Financial Accounting';
const TYPE = { exam: 'Old exam', tasks: 'Exercises', back: 'Background' };

// ==== sample files
const L = (name, pages) => ({ name, pages, sec: 'L' }), O = (name, pages, kind, count) => ({ name, pages, sec: 'O', kind, count });
const NINE = () => [L('Depreciation', 22), L('Receivables', 18), L('Provisions', 21), L('Equity', 26), L('Revenue recognition', 34), L('Leases', 24), L('Cash flow statement', 29), L('Ratio analysis', 25), L('Exam review', 31)];
const THREE = () => [O('Exam 2024', 8, 'exam', '6 questions'), O('Exercise sheet 2', 5, 'tasks', '7 tasks'), O('Summary weeks 1 to 5', 12, 'back', '12 pages')];
const OUT = () => [{ name: 'Lecture 03 copy.pdf', why: 'Already here as 03 Inventory valuation' }, { name: 'Timetable.pages', why: 'Not a PDF' }];
const HAVE = () => [
  { no: 1, name: 'Accounting principles', pages: 24, cards: '18 cards', k: 2 }, { no: 2, name: 'Recording transactions', pages: 31, cards: '28 cards', k: 2 },
  { no: 3, name: 'Inventory valuation', pages: 16, cards: '16 to review', k: 1 }, { no: 4, name: 'Adjusting entries', pages: 27, cards: 'No cards yet', k: 0 }];
let uid = 0;
const free = (s, n) => { const o = new Set(s.lec.map(l => l.no)), r = []; for (let i = 1; r.length < n; i++) if (!o.has(i)) r.push(i); return r; };
const span = a => a.length === 1 ? two(a[0]) : a.at(-1) - a[0] === a.length - 1 ? `${two(a[0])} to ${two(a.at(-1))}` : names(a.map(two));
const fresh = o => ({ dark: 0, ask: true, lec: HAVE(), oth: [{ name: 'Exercise sheet 1', pages: 6, kind: 'tasks', count: '9 tasks' }], out: [], showOut: false, q: null, log: [], drag: null, sheet: null, topics: 10, notes: 7, draft: '', wait: null, scroll: 0, ...o });

// Put files into the queue. They get their row and number right away.
function add(s, files, o = {}) {
  const q = s.q ||= { items: [], stop: null, map: null, from: o.from || null, p: 0 };
  files.forEach(f => {
    const x = { id: ++uid, st: 'queued', ...f };
    if (f.sec === 'L') s.lec.push(Object.assign(x, { no: free(s, 1)[0], cards: 'No cards yet', k: 0 })); else s.oth.push(x);
    q.items.push(x);
  });
  s.lec.sort((a, b) => a.no - b.no); s.out.push(...(o.out || [])); q.out = [...(q.out || []), ...(o.out || [])];
  next(s); return s;
}
const cur = s => s.q?.items.find(x => x.st === 'reading'), left = s => s.q ? s.q.items.filter(x => x.st === 'queued' || x.st === 'reading') : [];
const done = s => s.q ? s.q.items.filter(x => x.st === 'done' || x.st === 'failed').length : 0;
function next(s) { if (s.q && !s.q.stop && !s.q.map && !s.wait && !cur(s)) { const n = s.q.items.find(x => x.st === 'queued'); if (n) n.st = 'reading'; } }
// One bar for the whole import, files and topics together. It never moves back: if files join, it waits until the import has caught up.
const part = s => s.f ?? .4;
function pos(s) {
  const q = s.q; if (!q || s.wait) return 0;
  const n = q.items.length, w = .4, lec = q.map?.of ?? Math.max(1, q.items.filter(x => x.sec === 'L' && x.st !== 'failed').length), kn = n > 1 ? 1 : 0, all = n + w * (lec + 1 + kn);
  return q.seen = Math.min(1, Math.max(q.seen || 0, (q.map ? n + w * (q.map.at - 1 + kn + part(s)) : done(s) + (cur(s) ? part(s) : 0)) / all));
}
// What a file adds to What Lectern knows. Saved with the file, so it counts at once. The short text is written once, at the end (map.at 0), then come the topics.
const NOTE = { 'Exam 2024': ['The exam is half multiple choice, half calculations.', 'Exam 2024'], 'Exam review': ['You can bring one page of your own notes.', 'Exam review'] };
const noted = s => s.q ? s.q.items.filter(x => x.st === 'done' && NOTE[x.name]).length : 0;
const reads = q => q.items.filter(x => x.st === 'done' && x.sec === 'L').length || 1;

// ==== the page
const step = (k, t) => `<span class="lst s${k}"><i>${k === 2 ? R.tick : ''}</i>${t}</span>`;
const track = s => `<u class="pr3 trk"><i data-cur style="width:${part(s) * 100}%"></i></u>`;
function lrow(s, l) {
  const st = l.st, held = s.q?.stop;
  const prog = st === 'queued' ? `<span class="qd">Queued</span>` : st === 'reading' ? (held ? '<span class="qd">Paused</span>' : track(s)) : st === 'failed' ? `<span class="fl">Not read</span><button type="button" class="lnk" data-a="retry ${l.id}">Try again</button>` : `${step(l.k > 0 ? 2 : 1, 'Prepare')}<u></u>${step(l.k > 1 ? 2 : l.k, 'Review')}`;
  return `<div class="lr${st === 'queued' ? ' cand' : ''}${s.hover === l.name ? ' hov' : ''}"><span><b>${two(l.no)}</b>${esc(l.name)}</span><span class="q">${l.pages || ''}</span><span class="q">${l.cards}</span><span class="sts">${prog}${st === 'queued' ? `<button type="button" class="rx" data-a="drop ${l.id}" aria-label="Remove ${esc(l.name)}" title="Remove">${R.x}</button>` : ''}</span>${btn(['Prepare', 'Review', 'Open'][l.k], 'open', 's')}</div>`;
}
function orow(s, f) {
  const st = f.st, held = s.q?.stop, ready = !st || st === 'done';
  const sub = st === 'queued' ? 'Queued' : st === 'reading' ? (held ? 'Paused' : 'Reading…') : st === 'failed' ? '<span class="fl">Not read</span>' : f.count;
  return `<div class="mr${st === 'queued' ? ' cand' : ''}"><span class="pdf">PDF</span><span class="n"><b>${esc(f.name)}</b><span class="q">${sub}</span>${st === 'reading' && !held ? track(s) : ''}</span>${ready ? btn(TYPE[f.kind] + R.down, 'type', 's ty1') : st === 'failed' ? btn('Try again', 'retry ' + f.id, 's ty2') : st === 'queued' ? `<button type="button" class="rx" data-a="drop ${f.id}" aria-label="Remove ${esc(f.name)}" title="Remove">${R.x}</button>` : ''}</div>`;
}
const outRow = (s, sec) => { const o = s.out.filter(x => (x.sec || 'L') === sec); return !o.length ? '' : `<div class="lo"><p><span>${pl(o.length, 'file')} left out</span><button type="button" class="lnk" data-a="out">${s.showOut ? 'Hide' : 'Show'}</button><button type="button" class="rx on" data-a="outx ${sec}" aria-label="Dismiss">${R.x}</button></p>${s.showOut ? `<ul>${o.map(x => `<li><b>${esc(x.name)}</b><span>${esc(x.why)}</span></li>`).join('')}</ul>` : ''}</div>`; };
const dropBox = (on, t, d) => `<div class="dz${on ? ' on' : ''}">${R.in}<b>${t}</b>${d ? `<span>${d}</span>` : ''}</div>`;
function mapCard(s) {
  const q = s.q, m = q?.map;
  const sub = m?.at ? (q.stop ? `Paused at lecture ${m.at} of ${m.of}.` : m.at > m.of ? 'Sorting your topics.' : `Reading lecture ${m.at} of ${m.of}.`) : q && (m || left(s).length) ? 'Updates after the last file.' : `3 of ${s.topics} topics solid.${s.oth.some(f => f.kind === 'exam' && f.st === 'done') ? ' 6 came up in Exam 2024.' : ''}`;
  return `<div><div><h2>Topic map</h2><p>${sub}</p><div class="pb"><i style="width:${300 / s.topics}%"></i><i class="h" style="width:${300 / s.topics}%"></i></div></div>${btn('Open', 'map')}</div>`;
}
function main(s) {
  const d = s.drag, n = Math.max(12, ...s.lec.map(l => l.no)), slots = Array.from({ length: n }, (_, i) => { const l = s.lec.find(x => x.no === i + 1); return `<span class="${l ? ['pre', 'rev', 'done'][l.k] : ''}">${two(i + 1)}</span>`; }).join('');
  const dl = d && (d.folder ? `Drop to add the folder “${esc(d.folder)}”` : d.n === 1 ? `Drop to add lecture ${span(free(s, 1))}` : `Drop to add ${d.n} lectures, ${span(free(s, d.n))}`);
  const head = `<section class="panel hero"><div class="top"><div><div class="cr">${tile(28)}<p class="eyebrow">Exam 29 Jan · 10 weeks</p><span class="pace">1.0 lectures a week</span></div><h1>${MOD}</h1><div class="hb"><button type="button" class="btn" data-a="none">Module settings</button>${btn(`${lineMark}Ask AI${key('⌘⇧A')}`, 'ask', 'askb' + (s.ask ? ' act' : ''), `aria-pressed="${!!s.ask}"`)}</div></div><div class="art">${s.dark ? DARK : LIGHT}</div></div>
  <div class="next"><div><h2>Review lecture 03, Inventory valuation</h2><p>16 cards ready to review.</p></div>${btn('Start', 'open', 'lg pri')}</div>
  <div class="two">${mapCard(s)}<div><div><h2>What Lectern knows</h2><p>${s.notes + noted(s)} notes about your exam and how you learn.</p></div>${btn('Open', 'none')}</div></div></section>`;
  return `<main class="main" id="mn"><div class="col" style="margin-top:-${s.scroll}px">${head}${!s.ask && (s.q || s.wait) ? block(s, 'onp') : !s.ask && s.fin ? ended(s) : ''}
  <div class="cols2"><section class="files"><div class="sh1"><h2>Lectures</h2><span class="q">2 of ${n} done · 16 cards to review</span>${btn('Add lectures', 'pickL')}</div><div class="slots${n > 20 ? ' many' : ''}">${slots}</div>
  <div class="panel ltab${d ? ' drg' : ''}"><div class="lr eyebrow"><span>Lecture</span><span>Slides</span><span>Cards</span><span>Progress</span><span></span></div>${s.lec.map(l => lrow(s, l)).join('')}${d ? dropBox(d.on === 'L', d.on === 'L' ? dl : 'Lectures', d.on === 'L' ? 'You go through them and make cards' : '') : `${outRow(s, 'L')}<div class="dropr">Drop lectures here, one PDF each or a whole folder</div>`}</div></section>
  <section class="files"><div class="sh1"><h2>Other files</h2>${btn('Add files', 'pickO')}</div><div class="oth">${s.oth.map(f => orow(s, f)).join('')}${d ? dropBox(d.on === 'O', d.on === 'O' ? (d.folder ? dl : `Drop to add ${pl(d.n, 'file')}`) : 'Other files', d.on === 'O' ? 'Exams, exercises, summaries. Lectern reads them for you' : '') : outRow(s, 'O')}</div></section></div></div></main>`;
}

// ==== the import: one block in Ask AI, and the very same block on the page while Ask AI is closed
function info(s) {
  const q = s.q, n = q?.items.length || 0, d = done(s), c = cur(s), m = q?.map, one = n === 1, who = q?.from ? ` from ${q.from}` : '';
  const files = one ? q.items[0].name : pl(n, 'file'), min = Math.max(1, left(s).length + Math.ceil((m ? m.of - m.at + 1 : n) * .4));
  const pct = pos(s), i = { pct, art: m ? (m.at ? 'topics' : 'notes') : c?.sec === 'O' ? 'pages' : 'slides', tone: '' };
  if (s.wait) return { ...i, art: 'slides', t: `${pl(n, 'file')} waiting`, d: `Psychology is first, ${s.wait} files left`, state: 'wait', pct: 0 };
  const how = m ? `${n === 1 ? 'Read' : `All ${n} read`}, topics next` : `${d} of ${n} read`;
  if (q.stop === 'me') return { ...i, state: 'me', t: 'Paused', d: how };
  if (q.stop === 'limit') return { ...i, state: 'ai', tone: 'amber', t: 'Claude Code reached its limit', d: `${how}. Goes on by itself at 18:00.` };
  if (q.stop === 'off') return { ...i, state: 'ai', tone: 'amber', t: 'You’re offline', d: `${how}. Goes on when you’re back.` };
  if (m && !m.at) return { ...i, t: 'Updating What Lectern knows', d: pl(noted(s), 'new note'), state: 'run' };
  if (m) return { ...i, t: 'Updating your topics', d: m.at > m.of ? 'Sorting them' : `Lecture ${m.at} of ${m.of}`, state: 'run' };
  return { ...i, t: `Reading ${files}${who}`, d: one ? pl(q.items[0].pages, 'page') : `${d} of ${n} · about ${min} min left`, state: 'run' };
}
const ctl = (s, i) => i.state === 'run' ? btn(R.pause + 'Pause', 'pause', 's') : i.state === 'wait' ? btn('Read these first', 'first', 's') : `${btn(i.state === 'ai' ? 'Try now' : 'Resume', 'resume', 's')}${s.q.map ? '' : `<button type="button" class="btn qt" data-a="rest">Remove the ${left(s).length === 1 ? 'last one' : `other ${left(s).length}`}</button>`}`;
const bar = i => `<u class="pr3"><i data-bar style="width:${i.pct * 100}%"></i></u>`;
// Every file of the import in reading order: read, being read, next, waiting
function files(s, i) {
  const q = s.q, nx = q.map ? null : q.items.find(x => x.st === 'queued'), held = i.state !== 'run';
  const row = x => { const st = x.st, c = st === 'done' ? 'ok' : st === 'reading' ? (held ? 'on' : 'now') : st === 'failed' ? 'no' : st === 'queued' ? 'cand' : '';
    const t = st === 'reading' ? (held ? 'Paused' : 'Reading') : st === 'failed' ? 'Not read' : x === nx && !held ? 'Next' : st === 'done' && NOTE[x.name] && q.items.length > 1 ? '1 note' : '';
    return `<li class="${c}" data-id="${x.id}"><i>${st === 'done' ? R.tick : ''}</i><span>${esc(x.name)}</span>${t ? `<em>${t}</em>` : ''}${st === 'queued' ? `<button type="button" class="rx" data-a="drop ${x.id}" aria-label="Remove ${esc(x.name)}" title="Remove">${R.x}</button>` : ''}</li>`; };
  return `<ol class="rst fls" id="fl">${q.items.map(row).join('')}</ol>`;
}
function block(s, where = '') {
  const i = info(s), q = s.q, n = q.items.length, c = cur(s), m = q.map, li = (k, t, e) => `<li class="${k}"><i>${k === 'ok' ? R.tick : ''}</i><span>${esc(t)}</span>${e ? `<em>${e}</em>` : ''}</li>`;
  const still = i.state !== 'run', one = n === 1 && !s.wait, x = q.items[0], h = c?.half || m, on = k => still ? '' : k ? 'now' : '';
  const k = noted(s), last = (one ? '' : li(m?.at ? 'ok' : on(m), m?.at ? 'Updated What Lectern knows' : 'Updating What Lectern knows', m ? (k ? pl(k, 'new note') : 'Nothing new') : 'At the end')) + li(on(m?.at), 'Updating your topics', one || m?.at ? '' : m ? 'Next' : 'At the end');
  const steps = one ? `<ol class="rst">${li(h ? 'ok' : on(1), h ? `${pl(x.pages, 'page')} read` : `Reading ${pl(x.pages, 'page')}`) + li(m ? 'ok' : on(h), m ? 'Checked what Lectern knows' : 'Checking what Lectern knows')}${last}</ol>` : s.hide ? '' : `${files(s, i)}<ol class="rst lst1">${last}</ol>`;
  return `<div class="blk run imb ${where} ${i.tone}${still ? ' still' : ''}" role="status"><div class="rb">${ART[i.art]}<div><b>${esc(i.t)}</b><span>${esc(i.d)}</span>${bar(i)}</div></div>${steps}<footer>${one ? '<span></span>' : `<span><button type="button" class="lnk q" data-a="hide" aria-expanded="${!s.hide}">${s.hide ? `Show ${pl(n, 'file')}` : 'Hide files'}</button></span>`}${ctl(s, i)}</footer></div>`;
}
const ended = s => `<div class="blk imb onp end" role="status"><footer><span><b>${esc(s.fin)}</b>${s.log.some(m => m.k === 'ask') ? 'One question for you' : ''}</span>${btn('Show', 'ask', 's')}<button type="button" class="rx on" data-a="finx" aria-label="Dismiss">${R.x}</button></footer></div>`;

// ==== Ask AI
function item(s, m, i) {
  if (m.k === 'me') return `<div class="mq"><div class="me">${esc(m.t)}</div></div>`;
  if (m.k === 'ai') return `<div class="ai">${esc(m.t)}</div>`;
  if (m.k === 'und') return `<p class="und">${esc(m.t)}</p>`;
  if (m.k === 'rec') return `<div class="rcp" role="status"><b class="chh">${esc(m.t)}</b><dl>${m.l.map(([a, x]) => `<div><dt>${a}</dt><dd>${Array.isArray(x) ? `<div class="nl">${x.map(([p, f]) => `<div><p>${esc(p)}</p><span>${esc(f)}</span></div>`).join('')}</div>` : esc(x)}</dd></div>`).join('')}</dl><footer>${m.sure ? `<span class="q">Remove all ${m.n} again?</span><span class="ys">${btn('Remove', 'undo! ' + i, 's')}<button type="button" class="btn qt" data-a="keep ${i}">Keep</button></span>` : `<button type="button" class="lnk" data-a="none">See all notes</button><button type="button" class="btn qt" data-a="undo ${i}">Undo</button>`}</footer></div>`;
}
const question = m => `<div class="qst" role="group" aria-label="Question"><div class="qh"><p>${esc(m.q)}</p><button type="button" class="lnk q" data-a="ans -1">Skip</button></div><div class="picks">${m.a.map((o, k) => `<button type="button" class="pick" data-a="ans ${k}">${key(k + 1)}<b>${esc(o[0])}</b><span>${esc(o[1])}</span></button>`).join('')}</div></div>`;
function chat(s) {
  const qi = s.log.find(m => m.k === 'ask'), on = s.q || s.wait;
  return `<aside class="chat" aria-label="Ask AI"><header><span class="tab on">${R.spark}Ask AI</span><span class="tls"><i title="Earlier chats">${R.hist}</i><i title="New chat">${R.edit}</i></span></header>${on ? `<div class="pin">${block(s)}</div>` : ''}<div class="log" id="lg">${s.log.map((m, i) => item(s, m, i) || '').join('') || (on ? '' : `<div class="emp"><span>${mark(19)}</span><p class="eyebrow">Module · ${MOD}</p><h2>Tell or ask anything</h2><p>Heard something new about the exam? Just write it here.</p></div>`)}</div>
  ${qi ? question(qi) : `<div class="comp"><div class="crow"><textarea id="ms" rows="1" aria-label="Message" placeholder="Tell or ask anything · @ adds files">${esc(s.draft)}</textarea><button type="button" class="send" data-a="send" aria-label="Send">${R.up}</button></div></div>`}</aside>`;
}
function side(s) {
  const q = s.q, d = done(s), n = q?.items.length, run = q && !s.wait;
  const row = run ? `<b class="im${q.stop ? ' st' : ''}" title="${esc(info(s).t)}">${q.stop ? R.pause : ''}${q.map ? (q.map.at ? 'Topics' : 'Notes') : `${d} / ${n}`}</b>` : `<b>2 / ${Math.max(12, s.lec.length)}</b>`;
  return `<nav class="side" aria-label="Library"><div class="wm">${mark(24, 'var(--accent)')}Lectern</div><div class="srow">${R.grid}Overview</div><p class="eyebrow">Study</p><div class="srow">${R.cards}Flashcards<b>46</b></div><div class="srow">${R.pen}Practice<em>Soon</em></div><p class="eyebrow">Modules</p><button type="button" class="srow on" data-a="none">${tile()}<span>${MOD}</span>${row}</button><div class="srow">${tile(20, 'psy')}<span>Psychology</span><b class="${s.wait ? 'im' : ''}">${s.wait ? `${14 - s.wait} / 14` : '0 / 13'}</b></div><div class="srow new">+ New module</div><i class="sp"></i><div class="srow mu"><i class="gd${q?.stop === 'limit' || q?.stop === 'off' ? ' am' : ''}"></i>${q?.stop === 'limit' ? 'Limit until 18:00' : q?.stop === 'off' ? 'Offline' : 'Claude Code ready'}</div><div class="srow">${R.gear}Settings<b>⌘ ,</b></div></nav>`;
}

// ==== the sheet for a folder with folders in it
const COURSE = () => ({ name: 'Accounting WS26', skip: 3, rows: [
  { n: 'Lectures', c: 9, d: 'Depreciation to Exam review', to: 'L', f: NINE }, { n: 'Exercises', c: 1, d: 'Exercise sheet 2', to: 'O', f: () => [THREE()[1]] },
  { n: 'Old exams', c: 1, d: 'Exam 2024', to: 'O', f: () => [THREE()[0]] }, { n: 'Admin', c: 2, d: 'Syllabus, Timetable', to: 'X', f: () => [O('Syllabus', 4, 'back', '4 pages'), O('Timetable', 1, 'back', '1 page')] }] });
function sheet(s) {
  const h = s.sheet, sum = k => h.rows.filter(r => r.to === k).reduce((a, r) => a + r.c, 0), l = sum('L'), o = sum('O');
  return `<div class="shm"><div class="sht" role="dialog" aria-modal="true" aria-label="Add a folder"><h2>Add ${esc(h.name)}</h2><p class="q">Lectern guessed from the folder names. Change what’s wrong.</p><div class="shl">${h.rows.map((r, i) => `<div><span class="fo">${R.folder}</span><span class="n"><b>${esc(r.n)}</b><span class="q">${pl(r.c, 'PDF')} · ${esc(r.d)}</span></span><span class="sg" role="group" aria-label="${esc(r.n)}">${[['L', 'Lectures'], ['O', 'Other files'], ['X', 'Leave out']].map(([k, x]) => `<button type="button" class="${r.to === k ? 'on' : ''}" aria-pressed="${r.to === k}" data-a="to ${i} ${k}">${x}</button>`).join('')}</span></div>`).join('')}</div><footer><p class="q">${[l && `${l === 1 ? 'Lecture' : 'Lectures'} ${span(free(s, l))} in name order`, h.skip && `${h.skip} files aren’t PDFs`].filter(Boolean).join('. ')}${l || h.skip ? '.' : ''}</p>${btn('Cancel', 'shx')}${btn(`Add ${pl(l + o, 'file')}`, 'shok', 'pri', l + o ? '' : 'disabled')}</footer></div></div>`;
}
const html = s => `<div class="lx${s.dark ? ' dark' : ''} bt"><div class="app${s.ask ? ' with' : ''}">${side(s)}${main(s)}${s.ask ? chat(s) : ''}</div>${s.sheet ? sheet(s) : ''}</div>`;

// ==== what the end looks like
function finish(s) {
  const q = s.q, ok = q.items.filter(x => x.st === 'done'), bad = q.items.filter(x => x.st === 'failed'), l = ok.filter(x => x.sec === 'L'), o = ok.filter(x => x.sec === 'O'), rows = [];
  if (l.length) rows.push([l.length === 1 ? 'Lecture' : 'Lectures', l.length === 1 ? `${two(l[0].no)} ${l[0].name}` : span(l.map(x => x.no))]);
  if (o.length) rows.push(['Other files', o.map(x => `${x.name}, ${(TYPE[x.kind] || 'Background').toLowerCase()}`).join('. ') + '.']);
  const nw = l.map(x => x.name).filter(x => x !== 'Exam review'), ex = o.some(x => x.name === 'Exam 2024');
  if (ok.length) rows.push(['Topics', [nw.length && `${nw.length} new: ${names(nw.length > 4 ? [...nw.slice(0, 3), `${nw.length - 3} more`] : nw)}.`, ex && '6 came up in Exam 2024.'].filter(Boolean).join(' ') || 'No new ones.']);
  const notes = ok.map(x => NOTE[x.name]).filter(Boolean); s.notes += notes.length;
  rows.push(['Noted', notes.length ? notes : 'Nothing new.']);
  if (bad.length) rows.push(['Not read', names(bad.map(x => x.name)) + '. Try again in the list.']);
  if (q.out?.length) rows.push(['Left out', q.out.map(x => `${x.name}: ${x.why[0].toLowerCase() + x.why.slice(1)}`).join('. ') + '.']);
  if (q.gone) rows.push(['Removed', pl(q.gone, 'file') + ' you took out before they were read.']);
  if (ok.length) s.log.push({ k: 'rec', n: ok.length, kn: notes.length, ids: ok.map(x => x.id), was: s.topics, t: `Read ${ok.length === 1 ? ok[0].name : ok.length + ' files'}${q.from ? ` from ${q.from}` : ''}`, l: rows });
  else s.log.push({ k: 'und', t: bad.length ? 'No file could be read. Try again in the list.' : 'Import removed' });
  if (ex) s.log.push({ k: 'ask', q: 'Exam 2024 took 120 minutes, but you noted 90. Which one is right this year?', a: [['90 minutes', 'Keeps your note'], ['120 minutes', 'Changes your note']] });
  s.topics += nw.length; s.q = null; if (!s.ask) s.fin = s.log.findLast(m => m.k === 'rec' || m.k === 'und')?.t;
}

// Change only what changed, so running animations never start over
function morph(a, b) {
  if (a.nodeType !== 1) { if (a.data !== b.data) a.data = b.data; return; }
  if (a.isEqualNode(b)) return;
  for (const t of [...a.attributes]) if (!b.hasAttribute(t.name)) a.removeAttribute(t.name);
  for (const t of b.attributes) if (a.getAttribute(t.name) !== t.value) a.setAttribute(t.name, t.value);
  if (a.id === 'ms') { if (a.value !== b.textContent) a.value = b.textContent; return; }
  kids(a, [...b.childNodes]);
}
const same = (a, b) => a && a.nodeName === b.nodeName && (a.nodeType !== 1 || a.classList[0] === b.classList[0] && a.dataset?.id === b.dataset?.id && (!a.classList.contains('art3') || a.className === b.className));
function kids(a, l) {
  let c = a.firstChild;
  for (const b of l) {
    if (!same(c, b)) { let k = c; while (k && !same(k, b)) k = k.nextSibling; if (!k) { a.insertBefore(b, c); continue; } while (c !== k) { const x = c.nextSibling; c.remove(); c = x; } }
    const x = c.nextSibling; morph(c, b); c = x;
  }
  while (c) { const x = c.nextSibling; c.remove(); c = x; }
}

// ==== the queue: one file at a time, one topic update at the end
function mount(root, o = {}) {
  let s = fresh(o.s || {}), stopT, tip = '', fail = false, p = 0, tm = null;
  const $ = q => root.querySelector(q), slow = matchMedia('(prefers-reduced-motion: reduce)').matches;
  const demo = () => `<div class="dm0" role="toolbar" aria-label="Try the design"><b>Try</b>${[['d9', 'Drop 9 lectures'], ['d3', 'Drop 3 other files'], ['dc', 'Drop a course folder'], ['d1', 'Drop one lecture'], ['mcp', 'Claude adds files'], ['bad', 'A file fails'], ['lim', 'AI limit'], ['off', 'Go offline'], ['quit', 'Quit and reopen'], ['dark', s.dark ? 'Light' : 'Dark'], ['zero', 'Start over']].map(([k, t]) => `<button type="button" data-a="${k}" ${/bad|lim|off/.test(k) && (!s.q || s.q.stop || s.q.map && k === 'bad') || k === 'quit' && !s.q ? 'disabled' : ''}>${t}</button>`).join('')}<span aria-live="polite">${esc(tip || 'Or drop your own PDFs or a folder on the window. Nothing is uploaded. Sped up: a real file takes about a minute.')}</span></div>`;
  let seen = null;
  function draw(toList) {
    s.f = s.q?.map ? Math.min(1, p / .9) : Math.min(1, p / 2);
    const ly = $('#lg'), end = !ly || ly.scrollTop + ly.clientHeight > ly.scrollHeight - 30, t = document.createElement('template');
    t.innerHTML = s.quit ? `<div class="lx${s.dark ? ' dark' : ''} bt quit"><p>${mark(46, 'var(--accent)')}</p><p>Lectern is closed. The queue is saved.</p>${btn('Open Lectern', 'reopen', 'pri lg')}</div>${demo()}` : html(s) + demo();
    kids(root, [...t.content.childNodes]);
    if (toList && $('#mn')) $('#mn').scrollTop = 470; if (end && $('#lg')) $('#lg').scrollTop = 1e6;
    const c = cur(s)?.id, fl = $('#fl'), li = c && fl?.querySelector(`[data-id="${c}"]`); // keep the file being read in view
    if (li && seen !== c) fl.scrollTo({ top: li.offsetTop - fl.clientHeight / 2 + 14, behavior: slow ? 'auto' : 'smooth' }); seen = fl ? c : null;
    if (s.sheet && !$('.sht').contains(document.activeElement)) $('.sht .pri')?.focus({ preventScroll: true });
  }
  const setBar = () => { s.f = s.q.map ? Math.min(1, p / .9) : Math.min(1, p / 2); const f = pos(s); root.querySelectorAll('[data-bar]').forEach(e => { e.style.width = f * 100 + '%'; }); root.querySelectorAll('[data-cur]').forEach(e => { e.style.width = s.f * 100 + '%'; }); };
  function tick() {
    const q = s.q; if (!q || q.stop || s.quit || s.wait) return;
    p += .05;
    if (q.map) {
      setBar();
      if (p >= .9) { p = 0; q.map.at++; if (q.map.at > q.map.of + 1) finish(s); draw(); }
    } else {
      const c = cur(s); if (!c) { next(s); if (!cur(s)) endRead(); draw(); return; }
      setBar();
      if (p >= 1 && !c.half) { c.half = 1; if (q.items.length === 1) draw(); }
      if (p >= 2) { p = 0; c.st = fail ? 'failed' : 'done'; if (fail) { tip = `${c.name} failed. The others go on, and the lecture itself still opens.`; fail = false; } next(s); if (!cur(s)) endRead(); draw(); }
    }
  }
  function endRead() { const q = s.q; if (q.items.some(x => x.st === 'done')) q.map = { at: q.items.length > 1 && noted(s) ? 0 : 1, of: reads(q) }; else finish(s); p = 0; }
  const go = (files, x = {}) => { s.log = s.log.filter(m => m.k !== 'ask' || !x.fresh); if (!s.q) { s.ask = true; s.hide = false; } s.fin = null; const had = s.q && !s.q.map; if (s.q?.map) { s.q.map = null; } add(s, files, x); if (!had) p = 0; draw(true); };
  const fly = async (d, then) => { clearTimeout(tm); s.drag = { ...d, on: d.on === 'L' ? 'O' : 'L' }; draw(true); tm = setTimeout(() => { s.drag.on = d.on; draw(); tm = setTimeout(() => { s.drag = null; then(); }, 1100); }, 450); };
  const fresh9 = () => NINE().filter(f => !s.lec.some(l => l.name === f.name)), fresh3 = () => THREE().filter(f => !s.oth.some(l => l.name === f.name));
  const A = {
    d9() { const f = fresh9(); if (!f.length) { tip = 'They are all here already. Start over to see it again.'; return draw(); } fly({ n: f.length, on: 'L' }, () => go(f, { out: s.out.length ? [] : OUT() })); },
    d3() { const f = fresh3(); if (!f.length) { tip = 'They are all here already. Start over to see it again.'; return draw(); } fly({ n: f.length, on: 'O' }, () => go(f)); },
    d1() { const f = fresh9().slice(0, 1); if (f.length) fly({ n: 1, on: 'L' }, () => go(f)); },
    dc() { fly({ folder: 'Accounting WS26', on: 'L' }, () => { s.sheet = COURSE(); draw(); }); },
    mcp() { const f = [...fresh9().slice(0, 4), ...fresh3().slice(0, 2)]; if (!f.length) return; tip = 'Added by Claude over MCP. From here it looks and works like your own upload. Close Ask AI to see the block on the page.'; go(f, { from: s.q ? s.q.from : 'Claude' }); },
    bad() { fail = true; tip = 'The file being read now will fail.'; draw(); },
    lim() { s.q.stop = 'limit'; p = 0; draw(); }, off() { s.q.stop = 'off'; p = 0; draw(); },
    quit() { s.quit = true; draw(); }, reopen() { s.quit = false; p = 0; tip = s.q?.stop === 'me' ? 'You had paused it, so it stays paused.' : 'It went on with the file it was reading.'; draw(true); },
    dark() { s.dark = s.dark ? 0 : 1; draw(); }, zero() { clearTimeout(tm); tip = ''; p = 0; s = fresh({ dark: s.dark }); draw(); $('#mn').scrollTop = 0; },
    pickL: () => A.d9(), pickO: () => A.d3(),
    pause() { s.q.stop = 'me'; p = 0; if (cur(s)) cur(s).half = 0; draw(); $('[data-a=resume]')?.focus({ preventScroll: true }); }, resume() { s.q.stop = null; next(s); draw(); $('[data-a=pause]')?.focus({ preventScroll: true }); },
    rest() { const q = s.q, out = new Set(left(s)); q.gone = (q.gone || 0) + out.size; q.items = q.items.filter(x => !out.has(x)); s.lec = s.lec.filter(x => !out.has(x)); s.oth = s.oth.filter(x => !out.has(x)); q.stop = null; if (q.items.length) endRead(); else { s.q = null; s.log.push({ k: 'und', t: `${pl(out.size, 'file')} removed` }); } draw(); },
    drop(id) { const x = s.q?.items.find(f => f.id == id); if (!x || x.st !== 'queued') return; s.q.items = s.q.items.filter(f => f !== x); s.lec = s.lec.filter(f => f !== x); s.oth = s.oth.filter(f => f !== x); s.q.gone = (s.q.gone || 0) + 1; draw(); },
    retry(id) { const x = [...s.lec, ...s.oth].find(f => f.id == id); if (!x) return; x.st = 'queued'; x.half = 0; if (!s.q) { s.q = { items: [x], stop: null, map: null }; p = 0; } else { s.q.map = null; if (!s.q.items.includes(x)) s.q.items.push(x); } next(s); draw(); },
    out() { s.showOut = !s.showOut; draw(); }, outx(k) { s.out = s.out.filter(x => (x.sec || 'L') !== k); draw(); },
    ask() { s.ask = !s.ask; if (s.ask) s.fin = null; draw(); }, hide() { s.hide = !s.hide; draw(); }, finx() { s.fin = null; draw(); }, map() { tip = s.q ? 'Opens the topics as they were before this import. They change once, at the end.' : 'Opens the topic map, as today.'; draw(); },
    open() { tip = 'Opens the lecture window, as today. The queue goes on.'; draw(); }, type() { tip = 'The type menu, as today.'; draw(); }, none() {},
    to(i, k) { s.sheet.rows[i].to = k; draw(); }, shx() { s.sheet = null; draw(); },
    shok() { const h = s.sheet, f = k => h.rows.filter(r => r.to === k).flatMap(r => r.f().map(x => k === 'O' && x.sec === 'L' ? O(x.name, x.pages, 'back', pl(x.pages, 'page')) : k === 'L' && x.sec === 'O' ? L(x.name, x.pages) : x)), have = new Set([...s.lec, ...s.oth].map(x => x.name)), all = [...f('L'), ...f('O')], dup = all.filter(x => have.has(x.name)); s.sheet = null; const nw = all.filter(x => !have.has(x.name)), out = [...dup.map(x => ({ name: x.name + '.pdf', why: 'Already here', sec: x.sec })), ...(h.skip ? [{ name: `${h.skip} files`, why: 'Not PDFs' }] : [])]; if (nw.length) go(nw, { out }); else { s.out.push(...out); draw(); } },
    send() { const t = s.draft.trim(); if (!t) return; s.draft = ''; if (s.q) s.hide = true; s.log.push({ k: 'me', t }, { k: 'ai', t: 'This is a design, so there’s no real answer here. In the app you can ask anything while your files are being read.' }); draw(); },
    ans(k) { const i = s.log.findIndex(m => m.k === 'ask'), m = s.log[i]; s.log.splice(i, 1, { k: 'ai', t: m.q }, ...(k < 0 ? [{ k: 'und', t: 'Skipped' }] : [{ k: 'me', t: m.a[k][0] }, { k: 'ai', t: k == 0 ? 'I kept your note as it was.' : 'Changed. The exam is 120 minutes.' }])); draw(); },
    undo(i) { const m = s.log[i]; if (m.n > 1) { m.sure = 1; draw(); } else A['undo!'](i); }, keep(i) { s.log[i].sure = 0; draw(); },
    'undo!'(i) { const m = s.log[i], ids = new Set(m.ids); s.lec = s.lec.filter(x => !ids.has(x.id)); s.oth = s.oth.filter(x => !ids.has(x.id)); s.topics = m.was; s.notes -= m.kn; s.log = s.log.filter(x => x.k !== 'ask'); s.log[i] = { k: 'und', t: 'Changes undone' }; draw(); },
    first() { s.wait = null; next(s); draw(); }
  };
  const click = e => { const b = e.target.closest?.('[data-a]'); if (!b || b.disabled || !root.contains(b)) return; const [k, ...v] = b.dataset.a.split(' '); A[k]?.(...v); };
  const input = e => { if (e.target.id === 'ms') s.draft = e.target.value; };
  const keyd = e => { if (e.target.id === 'ms' && e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); A.send(); } if (e.key === 'Escape' && s.sheet) A.shx(); };
  // Real files: names and page counts are read here in the page and go nowhere.
  const where = e => e.target.closest?.('.oth') ? 'O' : 'L';
  const over = e => { if (![...(e.dataTransfer?.types || [])].includes('Files')) return; e.preventDefault(); const on = where(e), n = e.dataTransfer.items.length; if (s.drag?.on !== on || s.drag.n !== n) { s.drag = { n, on }; draw(!s.drag.seen && $('#mn').scrollTop < 300); } };
  const leave = e => { if (s.drag && !root.contains(e.relatedTarget)) { s.drag = null; draw(); } };
  const walk = async (en, dir, out) => { if (en.isFile) out.push([dir, await new Promise((r, x) => en.file(r, x))]); else { const rd = en.createReader(); for (;;) { const l = await new Promise((r, x) => rd.readEntries(r, x)); if (!l.length) break; for (const c of l) await walk(c, dir === null ? '' : dir || en.name, out); } } };
  const pages = async f => { try { const m = new TextDecoder('latin1').decode(await f.slice(0, 3e7).arrayBuffer()), c = (m.match(/\/Type\s*\/Page(?!s)/g) || []).length || Math.max(0, ...[...m.matchAll(/\/Count\s+(\d+)/g)].map(x => +x[1])); return c; } catch { return 0; } };
  const nat = (a, b) => a.name.localeCompare(b.name, undefined, { numeric: true });
  async function drop(e) {
    if (!e.dataTransfer?.items?.length) return; e.preventDefault(); const on = where(e), en = [...e.dataTransfer.items].map(i => { const f = i.getAsFile?.(); return i.webkitGetAsEntry?.() || (f && { isFile: true, file: r => r(f) }); }).filter(Boolean); s.drag = null; draw();
    const got = []; let top = ''; for (const x of en) { if (x.isDirectory) { top = x.name; const rd = []; const r = x.createReader(); for (;;) { const l = await new Promise((a, b) => r.readEntries(a, b)).catch(() => []); if (!l.length) break; rd.push(...l); } for (const c of rd) await walk(c, c.isDirectory ? c.name : '', got).catch(() => {}); } else await walk(x, '', got).catch(() => {}); }
    const pdf = got.filter(([, f]) => /\.pdf$/i.test(f.name)).slice(0, 60), no = got.filter(([, f]) => !/\.pdf$/i.test(f.name) && f.name[0] !== '.');
    const mk = async (f, k) => { const n = f.name.replace(/\.pdf$/i, ''), c = await pages(f); return k === 'L' ? L(n, c) : O(n, c, 'back', c ? pl(c, 'page') : 'PDF'); };
    const dirs = [...new Set(pdf.map(([d]) => d))].sort();
    if (top && dirs.length > 1) { s.sheet = { name: top, skip: no.length, rows: await Promise.all(dirs.map(async d => { const l = pdf.filter(x => x[0] === d).map(x => x[1]).sort(nat), to = /lect|vorles|slide|folien|script|skript/i.test(d) ? 'L' : /admin|organi/i.test(d) ? 'X' : d ? 'O' : on, made = await Promise.all(l.map(f => mk(f, to === 'L' ? 'L' : 'O'))); return { n: d || 'Not in a folder', c: l.length, d: l.length > 1 ? `${made[0].name} to ${made.at(-1).name}` : made[0].name, to, f: () => made }; })) }; return draw(); }
    const have = new Set([...s.lec, ...s.oth].map(x => x.name)), files = await Promise.all(pdf.map(x => x[1]).sort(nat).map(f => mk(f, on))), out = [...files.filter(f => have.has(f.name)).map(f => ({ name: f.name + '.pdf', why: 'Already here', sec: on })), ...no.map(([, f]) => ({ name: f.name, why: 'Not a PDF', sec: on }))];
    const nw = files.filter(f => !have.has(f.name)); if (nw.length) go(nw, { out }); else { s.out.push(...out); draw(true); }
  }
  const ev = [['click', click], ['input', input], ['keydown', keyd], ['dragover', over], ['dragleave', leave], ['drop', drop]]; ev.forEach(([k, f]) => root.addEventListener(k, f));
  draw(); stopT = setInterval(tick, 50);
  return { stop() { clearInterval(stopT); clearTimeout(tm); ev.forEach(([k, f]) => root.removeEventListener(k, f)); }, get s() { return s; } };
}

// ==== stills
const upto = (s, n) => { s.q.items.forEach((x, i) => { x.st = i < n ? 'done' : i === n ? 'reading' : 'queued'; }); return s; };
const B = (n, f = NINE(), o = {}, x = {}) => upto(add(fresh({ scroll: 430, ...o }), f, x), n);
const fin = s => { s.q.items.forEach(x => { if (x.st !== 'failed') x.st = 'done'; }); finish(s); return s; };
const wth = (s, f) => { f(s); return s; };
const STILLS = {
  DragLectures: () => fresh({ scroll: 430, drag: { n: 9, on: 'L' } }), DragOther: () => fresh({ scroll: 430, ask: false, drag: { n: 3, on: 'O' } }),
  Folder: () => fresh({ scroll: 430, sheet: COURSE() }), LeftOut: () => B(0, NINE(), { showOut: true, scroll: 620 }, { out: OUT() }),
  First: () => B(0), Middle: () => B(3, NINE(), { hover: 'Leases' }), Both: () => B(9, [...NINE(), ...THREE()], { scroll: 930 }),
  Closed: () => B(4, [...NINE(), ...THREE()], { ask: false }),
  ClosedPaused: () => wth(B(4, NINE(), { ask: false }), s => s.q.stop = 'me'), ClosedDone: () => fin(B(0, [...NINE(), ...THREE()], { ask: false })),
  Many: () => B(6, [...NINE(), ...Array.from({ length: 21 }, (_, i) => L(`Case study ${i + 1}`, 12 + i % 7))], {}),
  Chat: () => wth(B(4, NINE(), { hide: true }), s => s.log.push({ k: 'me', t: 'Why is a provision not just a debt?' }, { k: 'ai', t: 'With a debt you know the amount and the date. With a provision you know you’ll probably have to pay, but the amount or the date is still uncertain, so you estimate it.' })),
  Notes: () => wth(B(12, [...NINE(), ...THREE()], { scroll: 0 }), s => { s.q.items.forEach(x => x.st = 'done'); s.q.map = { at: 0, of: 9 }; }),
  Topics: () => wth(B(9, NINE(), { scroll: 0 }), s => { s.q.items.forEach(x => x.st = 'done'); s.q.map = { at: 4, of: 9 }; }),
  Receipt: () => fin(B(0, NINE(), {}, { out: OUT() })), Question: () => fin(B(0, [...NINE(), ...THREE()], { scroll: 930 })), One: () => B(0, NINE().slice(0, 1)),
  Paused: () => wth(B(4), s => s.q.stop = 'me'), Removed: () => { const s = B(4), out = s.q.items.slice(4); s.q.items.length = 4; s.lec = s.lec.filter(x => !out.includes(x)); s.q.gone = 5; return fin(s); },
  Limit: () => wth(B(4), s => s.q.stop = 'limit'), Offline: () => wth(B(4, NINE(), { ask: false }), s => s.q.stop = 'off'), Failed: () => wth(B(4), s => s.q.items[2].st = 'failed'),
  Claude: () => B(1, [...NINE().slice(0, 4), ...THREE().slice(0, 2)], {}, { from: 'Claude' }), ClaudeDone: () => fin(B(0, [...NINE().slice(0, 4)], {}, { from: 'Claude' })),
  Waits: () => add(fresh({ scroll: 430, wait: 6 }), NINE())
};
return { mount, still: (n, dark) => { const s = STILLS[n](); s.dark = dark; return html(s); }, names: Object.keys(STILLS) };
})();
