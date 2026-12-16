// guides/pdf_kit/visuals_1_6_7.js
//
// Picture blocks for the 1.6.7 guides (user, 2026-12-14: "less text, more visuals").
// One line in the guide text = one drawn block. Used by build_staff_guide_1_6_7.js (PDF,
// drawn with HTML / CSS) and build_word_1_6_7.js (Word, drawn as coloured tables).
//
//   @flow:  icon | step text || icon | step text || …        numbered steps joined by arrows
//   @chips: tone | chip text | what it means || …            app chips with their meaning
//   @rules: + allowed / done || - never || …                 green tick / red cross tiles
//   @tiles: icon | title | short line || …                   icon tiles, three a row
//   @tree:  CNIC line || holder name | tag || child | tag || …   one family, rail to the children
//   @couple: husband | wife | link label | child, child, … | foot line
//   @sugar: Low, Normal, A little high, High || test | c1 | c2 | c3 | c4 || …
//
// Tones: ok (green), warn (amber), stop (red), info (blue), grey, gold.
// Icons: the names in ICON below. Text keeps **bold**.

const ICON = {
  search: '<circle cx="11" cy="11" r="6.5"/><path d="M16 16l4.5 4.5"/>',
  user: '<circle cx="12" cy="8" r="3.8"/><path d="M4.5 20c1.2-4 4.2-6 7.5-6s6.3 2 7.5 6"/>',
  child: '<circle cx="12" cy="9.5" r="3"/><path d="M7 20c.8-3.2 2.7-5 5-5s4.2 1.8 5 5"/>',
  family: '<circle cx="8" cy="8" r="3"/><circle cx="16.5" cy="9.5" r="2.4"/><path d="M2.5 19.5c.9-3.4 3-5.2 5.5-5.2s4.6 1.8 5.5 5.2M13.5 15.2c.9-.7 1.9-1 3-1 2.2 0 3.8 1.6 4.5 4.6"/>',
  card: '<rect x="3" y="5.5" width="18" height="13" rx="2.5"/><circle cx="8.5" cy="11" r="2"/><path d="M6 15.5c.6-1.3 1.5-2 2.5-2s1.9.7 2.5 2M14 10h4.5M14 13.5h3"/>',
  phone: '<rect x="7" y="3" width="10" height="18" rx="2.5"/><path d="M11 17.5h2"/>',
  link: '<path d="M10 14a4 4 0 0 0 5.7 0l3-3a4 4 0 0 0-5.7-5.7l-1 1"/><path d="M14 10a4 4 0 0 0-5.7 0l-3 3a4 4 0 0 0 5.7 5.7l1-1"/>',
  check: '<path d="M5 12.5l4.5 4.5L19 7.5"/>',
  x: '<path d="M6.5 6.5l11 11M17.5 6.5l-11 11"/>',
  warn: '<path d="M12 3.5l9.5 16.5h-19z"/><path d="M12 10v4.5"/><path d="M12 17.4v.2"/>',
  send: '<path d="M4 12L20 4l-5 16-3.5-6.5z"/><path d="M11.5 13.5L20 4"/>',
  clock: '<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V12l3 2"/>',
  syringe: '<path d="M17 3.5l3.5 3.5M18.7 5.3L9 15l-3-3 9.7-9.7M7.5 13.5l-4 4v3h3l4-4M11 9l1.5 1.5M13 7l1.5 1.5"/>',
  drop: '<path d="M12 3.5s6 6.5 6 10.5a6 6 0 0 1-12 0c0-4 6-10.5 6-10.5z"/>',
  body: '<circle cx="12" cy="4.8" r="2"/><path d="M6 9h12M12 9v6M12 15l-3 6M12 15l3 6"/>',
  pin: '<path d="M12 21s-6.5-6.2-6.5-11a6.5 6.5 0 0 1 13 0c0 4.8-6.5 11-6.5 11z"/><circle cx="12" cy="10" r="2.3"/>',
  edit: '<path d="M4 20h4L19 9l-4-4L4 16z"/><path d="M13.5 6.5l4 4"/>',
  trash: '<path d="M4.5 7h15M9.5 7V4.5h5V7M6.5 7l1 13h9l1-13"/>',
  restore: '<path d="M4 12a8 8 0 1 0 2.4-5.7"/><path d="M4 4.5V9h4.5"/>',
  eye: '<path d="M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12z"/><circle cx="12" cy="12" r="3"/>',
  token: '<path d="M4 7.5a2 2 0 0 0 2-2h12a2 2 0 0 0 2 2v9a2 2 0 0 0-2 2H6a2 2 0 0 0-2-2z"/><path d="M9.5 12h5"/>',
  tap: '<path d="M9 11V5.5a1.5 1.5 0 0 1 3 0V11l4.2.9a2 2 0 0 1 1.6 2.3L17 20h-7l-3.5-4.5a1.5 1.5 0 0 1 2.3-1.9L9 14"/>',
  approve: '<path d="M12 3l7 3v5.5c0 4.5-3 8-7 9.5-4-1.5-7-5-7-9.5V6z"/><path d="M8.5 12l2.5 2.5 4.5-5"/>',
  heart: '<path d="M12 20s-7.5-4.6-7.5-10A4.3 4.3 0 0 1 12 7.3 4.3 4.3 0 0 1 19.5 10c0 5.4-7.5 10-7.5 10z"/>',
  pc: '<rect x="3" y="4.5" width="18" height="12" rx="2"/><path d="M9 20h6M12 16.5V20"/>',
  mix: '<path d="M8 3h8M9.5 3v6l-5 8.5A2.4 2.4 0 0 0 6.6 21h10.8a2.4 2.4 0 0 0 2.1-3.5l-5-8.5V3"/><path d="M7 15h10"/>',
  print: '<path d="M7 8V3.5h10V8M7 17H4.5V9.5h15V17H17M7 14h10v6.5H7z"/>',
  plus: '<path d="M12 5v14M5 12h14"/>',
  dot: '<circle cx="12" cy="12" r="4.5" fill="currentColor"/>',
  list: '<path d="M9 6.5h11M9 12h11M9 17.5h11"/><path d="M4.5 6.5h.1M4.5 12h.1M4.5 17.5h.1"/>',
  flask: '<path d="M9 3h6M10 3v6.5L5 18a2 2 0 0 0 1.8 3h10.4A2 2 0 0 0 19 18l-5-8.5V3"/>',
  ruler: '<rect x="3" y="8" width="18" height="8" rx="1.5"/><path d="M7 8v3M11 8v4M15 8v3M19 8v4"/>',
};

const TONES = ['ok', 'warn', 'stop', 'info', 'grey', 'gold'];

const svg = (name, size = '5mm', color = 'currentColor') =>
  `<svg class="vi" width="${size}" height="${size}" viewBox="0 0 24 24" fill="none" stroke="${color}" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round">${ICON[name] || ICON.dot}</svg>`;

const splitItems = (s) => s.split('||').map((x) => x.trim()).filter(Boolean);
const cells = (s) => s.split('|').map((x) => x.trim());

// Lines this module draws.
const VISUAL = /^@(flow|chips|rules|tiles|tree|couple|sugar):\s*(.*)$/;

function html(line, inline, rtl) {
  const m = line.match(VISUAL);
  if (!m) return null;
  const [, kind, body] = m;
  const items = splitItems(body);
  switch (kind) {
    case 'flow': {
      const steps = items.map((it, i) => {
        const [ic, ...t] = cells(it);
        return `<div class="vf"><div class="vf-top"><span class="vf-ic">${svg(ic, '6mm', '#fff')}</span><span class="vf-n">${i + 1}</span></div><div class="vf-t">${inline(t.join(' | '))}</div></div>`;
      });
      const arrow = `<div class="vf-ar"><svg width="4.5mm" height="4.5mm" viewBox="0 0 24 24" fill="none" stroke="#C9962B" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"><path d="M9 5l7 7-7 7"/></svg></div>`;
      return `<div class="vflow" style="--n:${steps.length}">${steps.join(arrow)}</div>`;
    }
    case 'chips':
      return `<div class="vchips">${items.map((it) => {
        const [tone, chip, mean] = cells(it);
        const t = TONES.includes(tone) ? tone : 'grey';
        const ic = { ok: 'check', warn: 'warn', stop: 'x', info: 'eye', grey: 'dot', gold: 'dot' }[t];
        return `<div class="vchip"><span class="pill t-${t}">${svg(ic, '3.6mm')}<span>${inline(chip)}</span></span><span class="vchip-ar">${rtl ? '←' : '→'}</span><span class="vchip-m">${inline(mean || '')}</span></div>`;
      }).join('')}</div>`;
    case 'rules':
      return `<div class="vrules">${items.map((it) => {
        const yes = it.startsWith('+');
        const t = it.replace(/^[+-]\s*/, '');
        return `<div class="vr ${yes ? 'vyes' : 'vno'}"><span class="vr-ic">${svg(yes ? 'check' : 'x', '4.4mm', '#fff')}</span><span class="vr-t">${inline(t)}</span></div>`;
      }).join('')}</div>`;
    case 'tiles':
      return `<div class="vtiles${items.length === 2 || items.length === 4 ? ' two' : ''}">${items.map((it) => {
        const [ic, title, line2] = cells(it);
        return `<div class="vt"><span class="vt-ic">${svg(ic, '5.4mm')}</span><div><div class="vt-h">${inline(title || '')}</div>${line2 ? `<div class="vt-x">${inline(line2)}</div>` : ''}</div></div>`;
      }).join('')}</div>`;
    case 'tree': {
      const [head, root, ...kids] = items;
      const node = (it, cls) => {
        const [name, tag] = cells(it);
        const letter = name.replace(/\*/g, '').trim().charAt(0).toUpperCase();
        return `<div class="vn ${cls}"><span class="vn-av">${letter}</span><span class="vn-name">${inline(name)}</span>${tag ? `<span class="vn-tag">${inline(tag)}</span>` : ''}</div>`;
      };
      return `<div class="vtree"><div class="vtree-h">${svg('card', '4.6mm')}<span>${inline(head)}</span></div>` +
        `${node(root, 'root')}<div class="vkids">${kids.map((k) => node(k, 'kid')).join('')}</div></div>`;
    }
    case 'couple': {
      const [a, b, link, kids, foot] = cells(body);
      const parent = (s) => {
        const [name, ...rest] = s.split('·').map((x) => x.trim());
        return `<div class="vp"><span class="vn-av">${name.charAt(0).toUpperCase()}</span><div><div class="vn-name">${inline(name)}</div><div class="vp-s">${svg('card', '3.4mm')}${inline(rest.join(' · '))}</div></div></div>`;
      };
      const kidList = (kids || '').split(/[,،]/).map((k) => k.trim()).filter(Boolean);
      return `<div class="vcouple"><div class="vc-row">${parent(a)}<div class="vc-link">${svg('link', '4.4mm')}<span>${inline(link)}</span></div>${parent(b)}</div>` +
        `<div class="vc-bracket"></div><div class="vc-kids">${kidList.map((k) => `<span class="vc-kid">${svg('child', '3.8mm')}${inline(k)}</span>`).join('')}</div>` +
        `${foot ? `<div class="vc-foot">${inline(foot)}</div>` : ''}</div>`;
    }
    case 'sugar': {
      const [head, ...rows] = items;
      const heads = head.split(/[,،]/).map((x) => x.trim());
      const cls = ['lo', 'ok', 'mid', 'hi'];
      return `<div class="vsugar"><div class="vs-row vs-head"><span></span>${heads.map((h, i) => `<span class="vs-h ${cls[i]}">${inline(h)}</span>`).join('')}</div>` +
        rows.map((r) => {
          const [name, ...c] = cells(r);
          return `<div class="vs-row"><span class="vs-name">${inline(name)}</span>${c.map((v, i) => `<span class="vs-c ${cls[i]}${v === '—' ? ' none' : ''}">${inline(v)}</span>`).join('')}</div>`;
        }).join('') + '</div>';
    }
  }
  return null;
}

const CSS = `
  .vi{flex:none;display:block}
  /* flow */
  .vflow{display:flex;align-items:stretch;gap:0}
  .vf{flex:1 1 0;min-width:0;background:#fff;border:1px solid var(--line);border-radius:3.2mm;padding:3mm 2.4mm 2.8mm;display:flex;flex-direction:column;align-items:center;text-align:center;gap:2mm}
  .vf-top{position:relative}
  .vf-ic{width:11mm;height:11mm;border-radius:50%;background:var(--g7);display:flex;align-items:center;justify-content:center;box-shadow:0 0 0 1.2mm var(--g1)}
  .vf-n{position:absolute;top:-1.6mm;inset-inline-end:-2.6mm;width:5.2mm;height:5.2mm;border-radius:50%;background:var(--gold);color:#fff;font:800 8.4pt 'Inter';display:flex;align-items:center;justify-content:center;box-shadow:0 0 0 .6mm #fff;direction:ltr}
  .vf-t{font-size:9.6pt;font-weight:600;line-height:1.35;color:var(--ink)}
  .vf-ar{flex:none;width:6mm;display:flex;align-items:center;justify-content:center}
  .rtl .vf-ar svg{transform:scaleX(-1)}
  /* chips */
  .vchips{display:grid;grid-template-columns:1fr 1fr;gap:2.2mm}
  .vchip{display:flex;align-items:center;gap:2mm;background:#fff;border:1px solid var(--line);border-radius:2.6mm;padding:2mm 2.6mm;min-width:0}
  .pill{display:inline-flex;align-items:center;gap:1.2mm;flex:none;max-width:58%;border-radius:10mm;padding:1mm 2.6mm 1mm 1.8mm;font-size:9pt;font-weight:700;line-height:1.3}
  .pill span{white-space:normal}
  .t-ok{background:var(--ok1);color:var(--ok)}.t-warn{background:var(--warn1);color:var(--warn)}.t-stop{background:var(--stop1);color:var(--stop)}
  .t-info{background:var(--info1);color:var(--info)}.t-grey{background:var(--grey1);color:var(--grey)}.t-gold{background:var(--gold1);color:var(--gold9)}
  .vchip-ar{color:var(--gold);font-weight:800;flex:none}
  .vchip-m{font-size:9.6pt;color:var(--ink2);line-height:1.35}
  /* rules */
  .vrules{display:grid;grid-template-columns:1fr 1fr;gap:2.2mm}
  .vr{display:flex;align-items:center;gap:2.4mm;border-radius:2.6mm;padding:2.2mm 2.8mm;border:1px solid}
  .vr.vyes{background:var(--ok1);border-color:#BFE3CD}.vr.vno{background:var(--stop1);border-color:#F3C4C6}
  .vr-ic{flex:none;width:7mm;height:7mm;border-radius:50%;display:flex;align-items:center;justify-content:center}
  .vr.vyes .vr-ic{background:var(--ok)}.vr.vno .vr-ic{background:var(--stop)}
  .vr-t{font-size:10pt;font-weight:600;color:var(--ink);line-height:1.35}
  /* tiles */
  .vtiles{display:grid;grid-template-columns:1fr 1fr 1fr;gap:2.4mm}
  .vtiles.two{grid-template-columns:1fr 1fr}
  .vt{display:flex;gap:2.4mm;align-items:flex-start;background:var(--g0);border:1px solid #D6EADF;border-radius:3mm;padding:2.6mm 3mm}
  .vt-ic{flex:none;width:9mm;height:9mm;border-radius:2.4mm;background:#fff;border:1px solid #D6EADF;color:var(--g7);display:flex;align-items:center;justify-content:center}
  .vt-h{font-weight:800;color:var(--g9);font-size:10.2pt;line-height:1.3}
  .vt-x{font-size:9.4pt;color:var(--ink2);line-height:1.35;margin-top:.4mm}
  /* tree */
  .vtree{background:#fff;border:1px solid var(--line);border-radius:3.2mm;padding:3mm 3.6mm}
  .vtree-h{display:flex;align-items:center;gap:2mm;color:var(--g7);font-weight:800;font-size:9.8pt;padding-bottom:2.2mm;margin-bottom:2.4mm;border-bottom:1px dashed var(--line)}
  .vn{display:flex;align-items:center;gap:2.4mm;padding:1.2mm 0}
  .vn-av{flex:none;width:8mm;height:8mm;border-radius:50%;background:var(--g1);color:var(--g7);font:800 10pt 'Inter';display:flex;align-items:center;justify-content:center}
  .vn.root .vn-av{background:var(--g7);color:#fff;width:9.5mm;height:9.5mm;font-size:11pt}
  .vn-name{font-weight:700;font-size:10.2pt;color:var(--ink)}
  .vn-tag{font-size:8.6pt;font-weight:700;padding:.6mm 2.2mm;border-radius:10mm;background:var(--g1);color:var(--g7)}
  .vn.root .vn-tag{background:var(--gold1);color:var(--gold9)}
  .vkids{position:relative;margin-inline-start:4.6mm;padding-inline-start:6mm}
  .vkids::before{content:'';position:absolute;inset-inline-start:0;top:-1mm;bottom:5mm;width:.5mm;background:var(--g5);border-radius:1mm}
  .vkids .vn{position:relative}
  .vkids .vn::before{content:'';position:absolute;inset-inline-start:-7.1mm;top:50%;width:2.6mm;height:2.6mm;margin-top:-1.3mm;border-radius:50%;background:#fff;border:.5mm solid var(--g5)}
  .vkids .vn:first-child::before{background:var(--g5)}
  /* couple */
  .vcouple{background:#fff;border:1px solid var(--line);border-radius:3.2mm;padding:3.4mm 3.6mm}
  .vc-row{display:grid;grid-template-columns:1fr auto 1fr;align-items:center;gap:2.4mm}
  .vp{display:flex;align-items:center;gap:2.2mm;background:var(--g0);border:1px solid #D6EADF;border-radius:2.6mm;padding:2mm 2.6mm}
  .vp .vn-av{background:var(--g7);color:#fff}
  .vp-s{display:flex;align-items:center;gap:1mm;font-size:8.8pt;color:var(--mute);font-weight:600}
  .vc-link{display:flex;flex-direction:column;align-items:center;gap:.6mm;color:var(--gold9);font-size:8.6pt;font-weight:800;text-align:center;max-width:34mm;position:relative}
  .vc-link .vi{color:var(--gold)}
  .vc-bracket{height:4.5mm;margin:1.2mm 18% 0;border:.5mm solid var(--g5);border-top:0;border-radius:0 0 3mm 3mm;position:relative}
  .vc-bracket::after{content:'';position:absolute;left:50%;bottom:-3.2mm;width:.5mm;height:3mm;background:var(--g5)}
  .vc-kids{display:flex;justify-content:center;flex-wrap:wrap;gap:1.8mm;margin-top:3.4mm}
  .vc-kid{display:inline-flex;align-items:center;gap:1.2mm;background:var(--g1);color:var(--g9);border-radius:10mm;padding:1mm 2.8mm 1mm 2mm;font-size:9.4pt;font-weight:700}
  .vc-foot{margin-top:2.6mm;text-align:center;font-size:9.4pt;font-weight:700;color:var(--g7)}
  /* sugar */
  .vsugar{background:#fff;border:1px solid var(--line);border-radius:3.2mm;padding:2.6mm 3mm;display:flex;flex-direction:column;gap:1.6mm}
  .vs-row{display:grid;grid-template-columns:30mm repeat(4,1fr);gap:1.4mm;align-items:stretch}
  .vs-h{font-size:8.8pt;font-weight:800;text-align:center;padding:.6mm 0}
  .vs-name{font-size:9.6pt;font-weight:800;color:var(--g9);display:flex;align-items:center}
  .vs-c{border-radius:1.8mm;text-align:center;font:700 9.6pt 'Inter';padding:1.6mm 0;direction:ltr}
  .vs-h.lo{color:var(--info)}.vs-h.ok{color:var(--ok)}.vs-h.mid{color:var(--warn)}.vs-h.hi{color:var(--stop)}
  .vs-c.lo{background:var(--info1);color:var(--info)}.vs-c.ok{background:var(--ok1);color:var(--ok)}
  .vs-c.mid{background:var(--warn1);color:var(--warn)}.vs-c.hi{background:var(--stop1);color:var(--stop)}
  .vs-c.none{background:var(--soft);color:var(--mute)}
  /* Urdu */
  .rtl .vf-t,.rtl .vchip-m,.rtl .pill,.rtl .vr-t,.rtl .vt-h,.rtl .vt-x,.rtl .vn-name,.rtl .vn-tag,.rtl .vtree-h,.rtl .vp-s,.rtl .vc-link,.rtl .vc-kid,.rtl .vc-foot,.rtl .vs-h,.rtl .vs-name{font-family:'Nastaliq','Inter',sans-serif;line-height:1.9}
  .rtl .vf-t{font-size:10.4pt}
`;

// ── Word: the same blocks as plain coloured tables ─────────────────────────────
const W = { ok: ['#E3F5EA', '#1E8E4E'], warn: ['#FFF2D4', '#A85F00'], stop: ['#FDE7E7', '#C0272D'],
  info: ['#E4F0FC', '#1565C0'], grey: ['#EEF1EF', '#6B7770'], gold: ['#FBF1D9', '#7A5600'] };
function word(line, inline, rtl) {
  const m = line.match(VISUAL);
  if (!m) return null;
  const [, kind, body] = m;
  const items = splitItems(body);
  const dir = rtl ? 'rtl' : 'ltr';
  const tbl = (rows, extra = '') => `<table class="v" dir="${dir}" ${extra}>${rows}</table>`;
  const td = (c, bg, fg, more = '') => `<td style="background:${bg};color:${fg};${more}">${c}</td>`;
  switch (kind) {
    case 'flow': {
      const cellsHtml = items.map((it, i) => {
        const t = cells(it).slice(1).join(' | ');
        return td(`<b>${i + 1}</b><br>${inline(t)}`, '#E4F3EA', '#0B3D2E', 'text-align:center;width:' + Math.floor(100 / items.length) + '%');
      });
      return tbl(`<tr>${cellsHtml.join(td(rtl ? '◀' : '▶', '#ffffff', '#C9962B', 'text-align:center;width:3%'))}</tr>`);
    }
    case 'chips':
      return tbl(items.map((it) => {
        const [tone, chip, mean] = cells(it);
        const [bg, fg] = W[tone] || W.grey;
        return `<tr>${td(`<b>${inline(chip)}</b>`, bg, fg, 'width:42%')}${td(inline(mean || ''), '#ffffff', '#2D4038')}</tr>`;
      }).join(''));
    case 'rules':
      return tbl(items.map((it) => {
        const yes = it.startsWith('+');
        const [bg, fg] = yes ? W.ok : W.stop;
        return `<tr>${td(`<b>${yes ? '✓' : '✗'}</b>`, fg, '#ffffff', 'width:6%;text-align:center')}${td(inline(it.replace(/^[+-]\s*/, '')), bg, '#17251F')}</tr>`;
      }).join(''));
    case 'tiles':
      return tbl(items.map((it) => {
        const [, title, line2] = cells(it);
        return `<tr>${td(`<b>${inline(title || '')}</b>${line2 ? '<br>' + inline(line2) : ''}`, '#F4FAF6', '#0B3D2E')}</tr>`;
      }).join(''));
    case 'tree': {
      const [head, root, ...kids] = items;
      const n = (it) => cells(it).map((x, i) => (i ? ` · ${inline(x)}` : `<b>${inline(x)}</b>`)).join('');
      return tbl(`<tr>${td(`<b>${inline(head)}</b>`, '#E4F3EA', '#146C43')}</tr><tr>${td(n(root), '#ffffff', '#17251F')}</tr>` +
        kids.map((k) => `<tr>${td(`${rtl ? '' : '&nbsp;&nbsp;&nbsp;&nbsp;└ '}${n(k)}${rtl ? ' ┘&nbsp;&nbsp;&nbsp;&nbsp;' : ''}`, '#ffffff', '#2D4038')}</tr>`).join(''));
    }
    case 'couple': {
      const [a, b, link, kids, foot] = cells(body);
      return tbl(`<tr>${td(`<b>${inline(a)}</b>`, '#F4FAF6', '#0B3D2E', 'width:38%')}${td(`<b>${inline(link)}</b>`, '#FBF1D9', '#7A5600', 'text-align:center')}${td(`<b>${inline(b)}</b>`, '#F4FAF6', '#0B3D2E', 'width:38%')}</tr>` +
        `<tr>${td(inline(kids || ''), '#E4F3EA', '#0B3D2E', 'text-align:center" colspan="3')}</tr>` +
        (foot ? `<tr>${td(inline(foot), '#ffffff', '#146C43', 'text-align:center" colspan="3')}</tr>` : ''));
    }
    case 'sugar': {
      const [head, ...rows] = items;
      const tone = [W.info, W.ok, W.warn, W.stop];
      const hs = head.split(/[,،]/).map((x) => x.trim());
      return tbl(`<tr>${td('', '#ffffff', '#000')}${hs.map((h, i) => td(`<b>${inline(h)}</b>`, '#ffffff', tone[i][1], 'text-align:center')).join('')}</tr>` +
        rows.map((r) => {
          const [name, ...c] = cells(r);
          return `<tr>${td(`<b>${inline(name)}</b>`, '#ffffff', '#0B3D2E')}${c.map((v, i) => td(inline(v), tone[i][0], tone[i][1], 'text-align:center')).join('')}</tr>`;
        }).join(''));
    }
  }
  return null;
}

module.exports = { VISUAL, html, word, CSS, ICON };
