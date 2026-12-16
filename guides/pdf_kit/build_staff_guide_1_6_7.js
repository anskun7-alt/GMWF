// guides/pdf_kit/build_staff_guide_1_6_7.js
//
// Builds the 1.6.7 guide PDFs (English + Urdu), one guide per role, from the guide text in
// docs/guides_1.6.7/: STAFF_GUIDE_EN.md / _UR.md and DOCTOR_GUIDE_EN.md / _UR.md, in the
// GMWF PDF Kit style. Doctor pictures use slot names starting with "d" (slot_d1.png).
// What every desk shares (connection status, appearance) is written once in
// SHARED_<TOPIC>_EN.md / _UR.md and pulled into each guide with an "@include" line.
//
// Screenshots: each "📷 SCREENSHOT <slot>:" line in the text is a picture slot. Put the
// picture at guides/modules/02_dispensary/inventory/screenshots/1.6.7/slot_<slot>.png
// (e.g. slot_5b.png) and run this again. A slot without a picture prints as a labelled
// placeholder box, so the PDF can be shared before every picture is taken.
// The "Mark:" line under a slot becomes the numbered list under the picture.
//
// Run:  node guides/pdf_kit/build_staff_guide_1_6_7.js            (all guides)
//       node guides/pdf_kit/build_staff_guide_1_6_7.js doctor     (one guide; add en / ur for one language)

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const V = require('./visuals_1_6_7.js');

const KIT = path.resolve(__dirname, 'kit');
const ROOT = path.resolve(__dirname, '..', '..');
const BUILD = path.join(__dirname, 'build');
const SHOTS = path.join(ROOT, 'guides', 'modules', '02_dispensary', 'inventory', 'screenshots', '1.6.7');
const DOCS = path.join(ROOT, 'docs', 'guides_1.6.7');

const CHROME = [
  'C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe',
  'C:\\Program Files (x86)\\Google\\Chrome\\Application\\chrome.exe',
  'C:\\Program Files (x86)\\Microsoft\\Edge\\Application\\msedge.exe',
].find((p) => fs.existsSync(p));

// One guide per role, each its own PDF. Text and PDF sit together in docs/guides_1.6.7.
const GUIDES = {
  staff: {
    name: 'STAFF_GUIDE', tag: 'Staff Guide',
    dept: { en: 'Dispensary · Receptionists, dispensers and hybrid desks', ur: 'ڈسپنسری · ریسپشنسٹ، ڈسپنسر اور ہائبرڈ ڈیسک' },
  },
  doctor: {
    name: 'DOCTOR_GUIDE', tag: 'Doctor Guide',
    dept: { en: 'Dispensary · Doctors', ur: 'ڈسپنسری · ڈاکٹر' },
  },
  // Families, spouse links, Fix family, injection details: one guide per role (2026-12-14).
  // Their pictures use slot names fm* (families) and ij* (injections).
  reception: {
    name: 'RECEPTION_FAMILY_GUIDE', tag: 'Receptionist Guide',
    dept: { en: 'Dispensary · Receptionists', ur: 'ڈسپنسری · ریسپشنسٹ' },
  },
  hybrid: {
    name: 'HYBRID_DESK_GUIDE', tag: 'Hybrid Desk Guide',
    dept: { en: 'Dispensary · Hybrid desks (reception + dispensing)', ur: 'ڈسپنسری · ہائبرڈ ڈیسک (ریسپشن + ڈسپنسنگ)' },
  },
  doctorcare: {
    name: 'DOCTOR_INJECTION_GUIDE', tag: 'Doctor Guide',
    dept: { en: 'Dispensary · Doctors', ur: 'ڈسپنسری · ڈاکٹر' },
  },
  dispenser: {
    name: 'DISPENSER_INJECTION_GUIDE', tag: 'Dispenser Guide',
    dept: { en: 'Dispensary · Dispensers', ur: 'ڈسپنسری · ڈسپنسر' },
  },
};

// What is new + what to avoid, for everybody (1.6.8).
GUIDES.whatsnew = {
  name: 'WHATS_NEW', ver: '1.6.8', tag: 'What is new',
  dept: { en: 'Dispensary · All staff', ur: 'ڈسپنسری · تمام عملہ' },
};

const LANG = {
  en: {
    rtl: false,
    slot: /^📷\s*\*\*SCREENSHOT\s+([\w.]+):\*\*\s*(.*)$/,
    mark: /^\*\*Mark:\*\*\s*(.*)$/,
    org: 'Gulzar Madina Welfare Foundation',
    kicker: 'Version 1.6.7 · December 2026',
    contents: 'In this guide', todo: 'Screenshot to be added', shot: 'Screenshot',
  },
  ur: {
    rtl: true,
    slot: /^📷\s*\*\*اسکرین شاٹ\s+([\w.]+):\*\*\s*(.*)$/,
    mark: /^\*\*نشان:\*\*\s*(.*)$/,
    org: 'گلزار مدینہ ویلفیئر فاؤنڈیشن',
    kicker: 'Version 1.6.7 · December 2026',
    contents: 'اس گائیڈ میں', todo: 'اسکرین شاٹ ابھی شامل ہونا ہے', shot: 'اسکرین شاٹ',
  },
};

const esc = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
// Inline markdown: **bold**, `code`, and English words inside Urdu kept left-to-right.
let RTL = false;
// In Urdu, each run of English words / numbers is isolated left-to-right, so "Entered 2×"
// at the start of an Urdu line does not come out as "×Entered 2".
const isolateLatin = (html) => html.split(/(<[^>]+>)/).map((part) =>
  part.startsWith('<') ? part
    : part.replace(/["(]?[A-Za-z0-9][A-Za-z0-9 ×().,'"/+\-:=→…&;]*[A-Za-z0-9)×"…]|["(]?[A-Za-z0-9][)"]?/g,
        (m) => `<span dir="ltr" style="unicode-bidi:isolate">${m}</span>`)).join('');
const inline = (s) => {
  const h = esc(s)
    .replace(/\*\*(.+?)\*\*/g, '<b>$1</b>')
    .replace(/`(.+?)`/g, '<span class="code">$1</span>');
  return RTL ? isolateLatin(h) : h;
};

function markItems(text) {
  const parts = text.split(/\((\d+)\)\s*/).filter((p) => p !== '');
  if (parts.length < 2) return [[null, text]];
  const out = [];
  for (let i = 0; i < parts.length - 1; i += 2) {
    out.push([parts[i], parts[i + 1].replace(/[,،]\s*$/, '').replace(/[.۔]\s*$/, '')]);
  }
  return out;
}

// Mark positions per picture (screenshots/1.6.7/marks.json): numbered rounded frames are
// drawn on the picture and everything outside them is blurred and dimmed.
const MARKS = (() => {
  const f = path.join(SHOTS, 'marks.json');
  return fs.existsSync(f) ? JSON.parse(fs.readFileSync(f, 'utf8')) : {};
})();
function pngSize(file) {
  const b = fs.readFileSync(file);
  if (b.readUInt32BE(0) === 0x89504e47) return [b.readUInt32BE(16), b.readUInt32BE(20)];
  // JPEG: walk the segments to the first frame header.
  for (let i = 2; i < b.length - 9;) {
    if (b[i] !== 0xff) { i++; continue; }
    const m = b[i + 1];
    if (m >= 0xc0 && m <= 0xc3) return [b.readUInt16BE(i + 7), b.readUInt16BE(i + 5)];
    i += 2 + b.readUInt16BE(i + 2);
  }
  throw new Error('Unknown picture size: ' + file);
}
const pct = (v) => `${+(v * 100).toFixed(4)}%`;
function markedPicture(rel, file, spec) {
  const [W, H] = pngSize(file);
  const [cx, cy, cw, ch] = (spec && spec.crop) || [0, 0, W, H];
  const widthMm = Math.min(162, 100 * cw / ch, (spec && spec.maxW) || 999);
  // The whole picture placed inside a box of (bx, by, bw, bh): the visible window shows that box.
  const layer = (bx, by, bw, bh, cls) =>
    `<img class="${cls}" src="${rel}" style="width:${pct(W / bw)};left:${pct(-bx / bw)};top:${pct(-by / bh)}">`;
  const marks = (spec && spec.marks) || [];
  const seen = new Set();
  const PAD = spec && spec.pad != null ? spec.pad : Math.round(Math.max(cw, ch) * 0.006) + 4;
  const spots = marks.map((m) => {
    let [x, y, w, h] = m.box;
    x = Math.max(cx, x - PAD); y = Math.max(cy, y - PAD);
    w = Math.min(cx + cw, m.box[0] + m.box[2] + PAD) - x; h = Math.min(cy + ch, m.box[1] + m.box[3] + PAD) - y;
    // Badge corner: tl (default), tr, l / r (middle of the left / right side).
    const badge = seen.has(m.n) ? '' : `<span class="mk-n at-${m.at || 'tl'}">${m.n}</span>`;
    seen.add(m.n);
    return `<div class="mk" style="left:${pct((x - cx) / cw)};top:${pct((y - cy) / ch)};width:${pct(w / cw)};height:${pct(h / ch)}">` +
      `<div class="mk-win">${layer(x, y, w, h, 'mk-img')}</div>${badge}</div>`;
  }).join('');
  return `<div class="pic${marks.length ? ' marked' : ''}" style="width:${widthMm.toFixed(1)}mm;aspect-ratio:${cw}/${ch}">` +
    `<div class="pic-win">${layer(cx, cy, cw, ch, 'pic-img')}</div>${spots}</div>`;
}

function figure(L, slot, desc, mark) {
  const file = ['png', 'jpg', 'jpeg'].map((e) => path.join(SHOTS, `slot_${slot}.${e}`)).find((p) => fs.existsSync(p));
  const items = mark ? markItems(mark) : [];
  const legend = items.length
    ? `<div class="legend">${items.map(([n, t]) =>
        `<div class="li">${n ? `<span class="mk-n in">${n}</span>` : '<span class="mk-n in">•</span>'}<span>${inline(t)}</span></div>`).join('')}</div>`
    : '';
  const head = `<div class="shotcap">${inline(desc)}</div>`;
  if (file) {
    const rel = path.relative(BUILD, file).split(path.sep).join('/');
    return `<div class="shot">${head}<div class="fig">${markedPicture(rel, file, MARKS[slot])}</div>${legend}</div>`;
  }
  return `<div class="shot">${head}<div class="ph"><svg width="9mm" height="9mm" viewBox="0 0 24 24" fill="none" stroke="#8FB09F" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M4 8h3l1.5-2h7L17 8h3v11H4z"/><circle cx="12" cy="13" r="3.5"/></svg><div>${L.todo}</div></div>${legend}</div>`;
}

// ── Lists become cards ───────────────────────────────────────────────────────
// An item that starts with a bold label ("**Summary:** …", "**Entered 2×**: …") becomes a
// title card (two per row); any other item becomes a numbered step card. Sub-bullets stay
// inside their card as short lines. Each row / step is its own block, so a page break
// never cuts one in half.
const LABEL = /^\*\*([^*]+?):?\*\*\s*:?\s*(.*)$/;
function isLabelItem(text) {
  const m = text.match(LABEL);
  return !!m && (/:\*\*/.test(text) || /^\*\*[^*]+\*\*\s*:/.test(text));
}
function subLines(subs) {
  return subs.length ? `<div class="subs">${subs.map((s) => `<div class="sl">${inline(s)}</div>`).join('')}</div>` : '';
}
function listBlocks(items) {
  const blocks = [];
  let n = 0;
  let pair = [];
  const flushPair = () => {
    if (!pair.length) return;
    blocks.push(`<div class="cards">${pair.join('')}</div>`);
    pair = [];
  };
  for (const it of items) {
    if (isLabelItem(it.text)) {
      const m = it.text.match(LABEL);
      pair.push(`<div class="tcard"><div class="tt">${inline(m[1])}</div><div class="tx">${inline(m[2])}</div>${subLines(it.subs)}</div>`);
      if (pair.length === 2) flushPair();
    } else {
      flushPair();
      n++;
      blocks.push(`<div class="scard"><div class="num">${n}</div><div class="sc"><div class="en">${inline(it.text)}</div>${subLines(it.subs)}</div></div>`);
    }
  }
  flushPair();
  return blocks;
}

function render(L, md) {
  RTL = L.rtl;
  const lines = md.replace(/\r/g, '').split('\n');
  let title = '', sub = '';
  const sections = []; // {title, blocks[]}
  let cur = null;
  let items = null; // open list: [{text, subs[]}]
  let table = null;
  const out = () => (cur ? cur.blocks : (cur = { title: '', blocks: [] }, sections.push(cur), cur.blocks));

  const closeList = () => {
    if (!items) return;
    out().push(...listBlocks(items));
    items = null;
  };
  const closeTable = () => {
    if (!table) return;
    const [h, ...rows] = table;
    out().push(`<table class="tbl"><tr>${h.map((c) => `<th>${inline(c)}</th>`).join('')}</tr>` +
      rows.map((r) => `<tr>${r.map((c) => `<td>${inline(c)}</td>`).join('')}</tr>`).join('') + '</table>');
    table = null;
  };

  let lastFig = false;
  for (let i = 0; i < lines.length; i++) {
    const raw = lines[i];
    const t = raw.trim();
    if (t && !t.match(L.slot) && !t.match(L.mark)) lastFig = false;
    if (t.startsWith('|')) {
      closeList();
      const cells = t.replace(/^\||\|$/g, '').split('|').map((c) => c.trim());
      if (cells.every((c) => /^:?-+:?$/.test(c))) continue;
      (table ||= []).push(cells);
      continue;
    }
    closeTable();
    if (!t || t === '---' || /^<\/?div[^>]*>$/.test(t)) { closeList(); continue; }
    if (t.startsWith('# ')) { title = t.slice(2); continue; }
    if (t.startsWith('## ')) {
      closeList();
      cur = { title: t.slice(3), blocks: [] };
      sections.push(cur);
      continue;
    }
    const vis = V.html(t, inline, L.rtl);
    if (vis) { closeList(); out().push(vis); continue; }
    const slot = t.match(L.slot);
    if (slot) {
      closeList();
      const next = (lines[i + 1] || '').trim().match(L.mark);
      if (next) i++;
      const fig = figure(L, slot[1], slot[2], next ? next[1] : '');
      // Two pictures in a row with nothing between them sit side by side (before / after).
      const blocks = out();
      if (lastFig && blocks.length && blocks[blocks.length - 1].startsWith('<div class="shot"')) {
        blocks.push(`<div class="pair">${blocks.pop()}${fig}</div>`);
        lastFig = false;
      } else {
        blocks.push(fig);
        lastFig = true;
      }
      continue;
    }
    if (t.startsWith('>')) {
      closeList();
      if (t.includes('📷')) continue; // note for whoever fills the slots, not for staff
      out().push(`<div class="co tip">${coIcon('tip')}<div class="x">${inline(t.replace(/^>\s*/, ''))}</div></div>`);
      continue;
    }
    const li = raw.match(/^(\s*)- (.*)$/);
    if (li) {
      if (li[1].length >= 2 && items && items.length) items[items.length - 1].subs.push(li[2]);
      else (items ||= []).push({ text: li[2], subs: [] });
      continue;
    }
    closeList();
    if (/^\*\*[^*]+\*\*$/.test(t)) { out().push(`<h3><span class="h3d"></span>${inline(t.slice(2, -2))}</h3>`); continue; }
    if (/^\*\*(Important|اہم|ضروری)/.test(t)) {
      out().push(`<div class="co warn">${coIcon('warn')}<div class="x">${inline(t)}</div></div>`);
      continue;
    }
    if (!title || sections.length || sub) out().push(`<p class="para">${inline(t)}</p>`);
    else sub = t;
  }
  closeList();
  closeTable();

  const named = sections.filter((s) => s.title);
  const toc = named.map((s) => {
    const m = s.title.match(/^([\w.]+)\.\s*(.*)$/);
    return `<div class="toc-i"><span class="toc-n">${m ? esc(m[1]) : ''}</span><span class="toc-l">${inline(m ? m[2] : s.title)}</span></div>`;
  }).join('');

  // Source blocks: the script below pours them into A4 pages.
  const src = sections.map((s) => {
    const m = s.title.match(/^([\w.]+)\.\s*(.*)$/);
    const head = s.title
      ? `<div class="blk sechead"><span class="secno">${m ? esc(m[1]) : ''}</span><h2>${inline(m ? m[2] : s.title)}</h2></div>`
      : '';
    return `<div class="sec" data-title="${esc(m ? m[2] : s.title)}">${head}${s.blocks.map((b) => `<div class="blk${b.startsWith('<div class="scard"') ? ' st' : ''}">${b}</div>`).join('')}</div>`;
  }).join('');

  const header = `<header class="hdr">
  <div class="logo"><img src="../kit/img/logo.png"></div>
  <div class="org"><b>${L.org}</b><span>${L.dept}</span></div>
  <div class="meta"><b>GMWF ${L.ver}</b><br><span class="tag">${L.tag}</span></div>
</header>`;
  const footer = `<footer class="ftr"><span><b>GMWF ${L.ver}</b> · ${esc(title)}</span><span class="pg" dir="ltr"></span></footer>`;

  return `<!DOCTYPE html><html lang="${L.rtl ? 'ur' : 'en'}" dir="${L.rtl ? 'rtl' : 'ltr'}"><head><meta charset="utf-8">
<title>${esc(title)}</title>
<link rel="stylesheet" href="../kit/style.css">
<style>
  .body{padding:7mm 15mm 0}
  .blk{margin:0 0 3.2mm}
  /* Section heading: number tile + title over a thin rule with a short gold accent */
  .sechead{display:flex;align-items:center;gap:3mm;margin:0 0 4.2mm;padding-bottom:2.6mm;border-bottom:.45mm solid var(--line);position:relative}
  .sechead::after{content:'';position:absolute;bottom:-.55mm;inset-inline-start:0;width:24mm;height:1mm;border-radius:1mm;background:var(--gold)}
  .secno{flex:none;min-width:10mm;height:10mm;padding:0 1.6mm;border-radius:2.6mm;background:var(--g9);color:#fff;font-weight:800;font-size:13pt;display:flex;align-items:center;justify-content:center;font-family:'Inter';direction:ltr}
  .sechead h2{margin:0;font-size:16.5pt;line-height:1.25;color:var(--g9)}
  .body > .sechead:not(:first-child){margin-top:8mm}
  .contd{font-size:8.6pt;color:var(--mute);font-weight:700;margin:0 0 3mm;letter-spacing:.04em;text-transform:uppercase}
  h3{display:flex;align-items:center;gap:2mm;margin:3mm 0 0;font-size:11.5pt;color:var(--g7)}
  .h3d{width:1.2mm;height:4.4mm;border-radius:1mm;background:var(--gold);flex:none}
  .para{font-size:10.6pt;color:var(--ink2);margin:0}
  /* Steps: one list per run, rows split by a hairline */
  .blk.st{margin:0}
  .blk.st.last{margin-bottom:3.2mm}
  .scard{display:flex;gap:3mm;align-items:flex-start;background:#fff;border:1px solid var(--line);border-top:0;padding:2.6mm 3.6mm}
  .st:not(.first) .scard{box-shadow:inset 0 1px 0 #EDF2EF}
  .st.first .scard{border-top:1px solid var(--line);border-radius:3mm 3mm 0 0}
  .st.last .scard{border-radius:0 0 3mm 3mm}
  .st.first.last .scard{border-radius:3mm}
  .scard .num{flex:none;width:6.6mm;height:6.6mm;border-radius:50%;background:var(--g1);color:var(--g7);box-shadow:none;font:800 9.5pt 'Inter';display:flex;align-items:center;justify-content:center;margin-top:.3mm}
  .scard .sc .en{font-size:10.8pt;font-weight:500;line-height:1.5;color:var(--ink)}
  /* Title cards, two per row */
  .cards{display:grid;grid-template-columns:1fr 1fr;gap:3mm}
  .tcard{background:var(--g0);border:1px solid #D6EADF;border-radius:3mm;padding:2.8mm 3.6mm;position:relative;overflow:hidden}
  .tcard::before{content:'';position:absolute;inset-block:0;inset-inline-start:0;width:1.1mm;background:var(--g5)}
  .tcard .tt{font-weight:800;color:var(--g9);font-size:10.8pt;margin-bottom:.6mm}
  .tcard .tx{font-size:10pt;color:var(--ink2);line-height:1.45}
  .subs{margin-top:1.6mm;display:flex;flex-direction:column;gap:1mm}
  .sl{font-size:9.8pt;color:var(--ink2);padding:1.2mm 2.4mm;background:var(--soft);border-radius:1.6mm;line-height:1.4}
  .co{margin:0}
  /* Screenshots: picture on a dark mat; marked spots stay sharp in a gold frame, the rest is blurred */
  .shot{background:#fff;border:1px solid var(--line);border-radius:3.5mm;padding:3mm 3mm 3.2mm}
  .shotcap{font-size:10pt;font-weight:700;color:var(--g9);margin:0 0 2.4mm}
  .fig{display:flex;justify-content:center;background:#131715;border-radius:2.6mm;padding:4.5mm 4mm}
  .pic{position:relative;max-width:100%}
  .pair{display:grid;grid-template-columns:minmax(0,1fr) minmax(0,1fr);gap:3mm;align-items:stretch}
  .pair .shot{display:flex;flex-direction:column;min-width:0}
  .pair .fig{flex:1;align-items:center;padding:3mm}
  .pair .pic{max-width:100%;height:auto}
  .pic-win,.mk-win{position:absolute;inset:0;overflow:hidden}
  .pic-win{border-radius:1.4mm}
  .pic-img,.mk-img{position:absolute;max-width:none;height:auto;display:block;border:0;border-radius:0}
  .marked .pic-img{filter:blur(2.4px) brightness(.5) saturate(.5)}
  .mk{position:absolute;border-radius:2mm;box-shadow:0 0 0 .7mm #F4B740,0 0 0 1.9mm rgba(244,183,64,.25),0 1.2mm 4mm rgba(0,0,0,.5)}
  .mk-win{border-radius:2mm}
  .mk-n{position:absolute;top:-3.4mm;left:-3.4mm;z-index:2;width:6.4mm;height:6.4mm;border-radius:50%;background:#F4B740;color:#241A02;font:800 9.5pt 'Inter';display:flex;align-items:center;justify-content:center;box-shadow:0 0 0 .7mm #131715;direction:ltr}
  .mk-n.at-tr{left:auto;right:-3.4mm}
  .mk-n.at-l{top:50%;left:-7.6mm;transform:translateY(-50%)}
  .mk-n.at-r{top:50%;left:auto;right:-7.6mm;transform:translateY(-50%)}
  body:not(.rtl) .shotcap::first-letter{text-transform:uppercase}
  .mk-n.in{position:static;flex:none;width:5.6mm;height:5.6mm;font-size:8.8pt;box-shadow:none}
  .ph{height:30mm;border:1.6px dashed #8FB09F;border-radius:3mm;background:#fff;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:1.5mm;color:var(--mute);font-weight:700;font-size:9.5pt}
  .legend{margin-top:2.6mm;display:flex;flex-direction:row;flex-wrap:wrap;gap:1.6mm 2mm}
  .legend .li{display:flex;align-items:center;gap:1.8mm;background:var(--soft);border:1px solid var(--line);border-radius:10mm;padding-block:1mm;padding-inline:1.1mm 3.2mm;font-size:9.6pt;font-weight:600;color:var(--ink2)}
  /* Cover */
  .toc{display:grid;grid-template-columns:1fr 1fr;gap:1.6mm 6mm;margin-top:2.5mm}
  .toc-i{display:flex;align-items:center;gap:2.4mm;padding:1.6mm 0;border-bottom:1px solid var(--line);font-size:10.2pt;font-weight:600;color:var(--g9)}
  .toc-n{flex:none;min-width:8mm;height:6.4mm;padding:0 1.4mm;border-radius:1.6mm;background:var(--g1);color:var(--g7);font-weight:800;font-size:8.6pt;display:flex;align-items:center;justify-content:center;font-family:'Inter';direction:ltr}
  .pg{font-weight:700;color:var(--g7)}
${V.CSS}
  #src{position:absolute;left:-10000px;top:0;width:182mm}
  /* Urdu */
  .rtl .scard .sc .en,.rtl .tcard .tx,.rtl .tcard .tt,.rtl .sl,.rtl .para,.rtl .shotcap,.rtl .legend .li,.rtl .co .x,.rtl h3,.rtl .ph,.rtl .toc-i .toc-l,.rtl .sechead h2,.rtl .contd,.rtl .ftr span:first-child{font-family:'Nastaliq','Inter',sans-serif;line-height:2.1;text-align:right}
  .rtl .sechead h2{font-size:17pt;line-height:1.9}
  .rtl .scard .sc .en{font-size:11.5pt}
  .rtl .fig{direction:ltr}
</style></head>
<body class="${L.rtl ? 'rtl' : ''}">
<template id="tpl"><section class="page">${header}<div class="body"></div>${footer}</section></template>
<div id="out"></div>
<div id="src">
  <div class="sec cover"><div class="blk"><div class="hero"><span class="kicker">${L.kicker}</span><h1>${inline(title)}</h1>${sub ? `<p class="lead">${inline(sub)}</p>` : ''}</div></div>
  <div class="blk"><div class="card soft"><div class="ct">${L.contents}</div><div class="toc">${toc}</div></div></div></div>
  ${src}
</div>
<script>
(async () => {
  await document.fonts.ready;
  await Promise.all([...document.images].map((i) => i.complete ? 0 : new Promise((r) => { i.onload = i.onerror = r; })));
  const tpl = document.getElementById('tpl'), out = document.getElementById('out');
  let body;
  const newPage = () => { const p = tpl.content.firstElementChild.cloneNode(true); out.appendChild(p); body = p.querySelector('.body'); };
  const fits = () => body.scrollHeight <= body.clientHeight + 1;
  newPage();
  for (const sec of [...document.querySelectorAll('#src > .sec')]) {
    // Sections follow each other on the same page; a new page only when the page is full.
    for (const blk of [...sec.children]) {
      body.appendChild(blk);
      if (!fits() && body.children.length > 1) {
        body.removeChild(blk);
        // A heading never stays alone at the foot of a page: it moves with its block.
        const isHead = (el) => el && (el.classList.contains('sechead') || (el.firstElementChild && el.firstElementChild.tagName === 'H3'));
        // Headings at the foot (a section title and its first sub-heading) all move together.
        const carried = [];
        while (isHead(body.lastElementChild) && body.children.length > 1) carried.unshift(body.removeChild(body.lastElementChild));
        const carry = carried.length ? carried[0] : null;
        newPage();
        if (sec.dataset.title && !(carry && carry.classList.contains('sechead')) && !blk.classList.contains('sechead')) {
          const c = document.createElement('div');
          c.className = 'contd';
          c.textContent = sec.dataset.title + ' ${L.rtl ? '(جاری)' : '(continued)'}';
          body.appendChild(c);
        }
        carried.forEach((c) => body.appendChild(c));
        body.appendChild(blk);
      }
    }
  }
  document.getElementById('src').remove();
  // Steps that follow each other on one page read as one list: first / last get the rounded ends.
  for (const b of document.querySelectorAll('.page .body')) {
    const kids = [...b.children];
    kids.forEach((k, i) => {
      if (!k.classList.contains('st')) return;
      if (!(kids[i - 1] && kids[i - 1].classList.contains('st'))) k.classList.add('first');
      if (!(kids[i + 1] && kids[i + 1].classList.contains('st'))) k.classList.add('last');
    });
  }
  const pages = [...document.querySelectorAll('.page')];
  pages.forEach((p, i) => { p.querySelector('.pg').textContent = '${L.rtl ? 'Page' : 'Page'} ' + (i + 1) + ' / ' + pages.length; });
  document.body.dataset.done = '1';
})();
</script>
</body></html>`;
}

function coIcon(kind) {
  const d = kind === 'warn'
    ? '<path d="M12 3.5l9.5 16.5h-19z"/><path d="M12 10v4.5"/><path d="M12 17.4v.2"/>'
    : '<path d="M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12z"/><circle cx="12" cy="12" r="3"/>';
  return `<div class="ico"><svg width="5mm" height="5mm" viewBox="0 0 24 24" fill="none" stroke="#fff" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round">${d}</svg></div>`;
}

if (!CHROME) throw new Error('Google Chrome or Microsoft Edge not found.');
fs.mkdirSync(BUILD, { recursive: true });
// Arguments, in any order: a guide (staff / doctor) and / or a language (en / ur). None = all.
// The Word builder (build_word_1_6_7.js) reuses the picture and text pieces.
module.exports = { GUIDES, LANG, markedPicture, pngSize, MARKS, SHOTS, DOCS, BUILD, CHROME, KIT };
if (require.main === module) {
const args = process.argv.slice(2);
const onlyGuide = args.find((a) => GUIDES[a]);
const onlyLang = args.find((a) => LANG[a]);
for (const [gKey, G] of Object.entries(GUIDES)) {
 if (onlyGuide && onlyGuide !== gKey) continue;
 for (const [key, base] of Object.entries(LANG)) {
  if (onlyLang && onlyLang !== key) continue;
  const KEY = key.toUpperCase();
  const ver = G.ver || '1.6.7';
  const docs = path.join(ROOT, 'docs', `guides_${ver}`);
  const L = { ...base, ver, kicker: base.kicker.replace('1.6.7', ver), tag: G.tag, dept: G.dept[key] };
  // Sections shared by every guide (connection, appearance) live once in SHARED_*.md;
  // a line "@include SHARED_X_EN.md" in a guide is replaced by that file's text.
  // "## N. Title" headings are numbered in order after the includes, so one shared part
  // (SHARED_RECEPTION_PART…) can sit in several guides with the right numbers.
  let secNo = 0;
  const md = fs.readFileSync(path.join(docs, `${G.name}_${KEY}.md`), 'utf8')
    .replace(/^@include\s+(SHARED_[\w.]+\.md)\s*$/gm, (_, f) => fs.readFileSync(path.join(DOCS, f), 'utf8'))
    .replace(/^## N\./gm, () => `## ${++secNo}.`);
  const htmlPath = path.join(BUILD, `${G.name}_${ver}_${KEY}.html`);
  fs.writeFileSync(htmlPath, render(L, md), 'utf8');
  const pdf = path.join(docs, `${G.name}_${KEY}.pdf`);
  // The page script lays the guide out into A4 pages after fonts and pictures load;
  // the virtual-time budget lets it finish before printing.
  execFileSync(CHROME, [
    '--headless=new', '--disable-gpu', '--no-pdf-header-footer', '--allow-file-access-from-files',
    '--virtual-time-budget=15000', `--print-to-pdf=${pdf}`, 'file:///' + htmlPath.split(path.sep).join('/'),
  ], { stdio: 'ignore' });
  console.log(`${gKey} ${key}: ${pdf}`);
 }
}
}
