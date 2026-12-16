// guides/pdf_kit/build_word_1_6_7.js
//
// Word (.docx) copies of the 1.6.7 guides, made from the same text as the PDFs
// (docs/guides_1.6.7/<GUIDE>_EN.md / _UR.md). Each marked picture is first drawn by Chrome
// exactly as in the PDF (numbered frames, the rest blurred) and saved as one PNG; then a plain
// Word-friendly HTML is written and Word itself (installed on this PC) saves it as .docx,
// with the pictures stored inside the file. The .docx files go next to the PDFs.
//
// Run:  node guides/pdf_kit/build_word_1_6_7.js                 (reception, hybrid, doctorcare, dispenser)
//       node guides/pdf_kit/build_word_1_6_7.js hybrid ur       (one guide / one language)

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const K = require('./build_staff_guide_1_6_7.js');
const V = require('./visuals_1_6_7.js');

const OUT = path.join(K.BUILD, 'word');
const IMG = path.join(OUT, 'img');
fs.mkdirSync(IMG, { recursive: true });

const WORD_GUIDES = ['reception', 'hybrid', 'doctorcare', 'dispenser'];
const ORG = { en: 'Gulzar Madina Welfare Foundation', ur: 'گلزار مدینہ ویلفیئر فاؤنڈیشن' };

const esc = (s) => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
const inline = (s) => esc(s).replace(/\*\*(.+?)\*\*/g, '<b>$1</b>').replace(/`(.+?)`/g, '$1');

// ── Pictures: one PNG per slot, drawn by Chrome with the PDF's own styles ──────────
const baked = new Map();
// The picture styles (crop window, frames, blur) live in the guide page's own <style>.
const PAGE_STYLE = (() => {
  const f = fs.readdirSync(K.BUILD).find((n) => /_1\.6\.7_EN\.html$/.test(n));
  const m = f && fs.readFileSync(path.join(K.BUILD, f), 'utf8').match(/<style>[\s\S]*?<\/style>/);
  return m ? m[0] : '';
})();
function pictureFor(slot) {
  if (baked.has(slot)) return baked.get(slot);
  const file = ['png', 'jpg', 'jpeg'].map((e) => path.join(K.SHOTS, `slot_${slot}.${e}`)).find((p) => fs.existsSync(p));
  let out = null;
  if (file) {
    const spec = K.MARKS[slot];
    const [W, H] = K.pngSize(file);
    const [, , cw, ch] = (spec && spec.crop) || [0, 0, W, H];
    const png = path.join(IMG, `${slot}.png`);
    if (!spec || !(spec.marks || []).length) {
      fs.copyFileSync(file, png);
    } else {
      const vw = 1200, vh = Math.round(vw * ch / cw);
      const rel = path.relative(OUT, file).split(path.sep).join('/');
      const pic = K.markedPicture(rel, file, spec).replace(/style="width:[\d.]+mm;/, 'style="width:100vw;');
      const html = path.join(OUT, `_bake_${slot}.html`);
      fs.writeFileSync(html, `<!DOCTYPE html><html><head><meta charset="utf-8">
<link rel="stylesheet" href="${path.relative(OUT, path.join(K.KIT, 'style.css')).split(path.sep).join('/')}">
${PAGE_STYLE}
<style>html,body{margin:0;padding:0;background:#fff;overflow:hidden}.mk-n{transform:scale(2.2)}</style></head>
<body>${pic}</body></html>`, 'utf8');
      execFileSync(K.CHROME, ['--headless=new', '--disable-gpu', '--hide-scrollbars', '--allow-file-access-from-files',
        '--virtual-time-budget=4000', `--window-size=${vw},${vh}`, `--screenshot=${png}`,
        'file:///' + html.split(path.sep).join('/')], { stdio: 'ignore' });
      fs.unlinkSync(html);
    }
    out = { png, w: cw, h: ch };
  }
  baked.set(slot, out);
  return out;
}

// ── Text → plain Word HTML ─────────────────────────────────────────────────────
function toWordHtml(L, key, G, md) {
  const rtl = L.rtl;
  const dir = rtl ? 'rtl' : 'ltr';
  const lines = md.split(/\r?\n/);
  const out = [];
  let list = null; // 'ul' | 'ol'
  const closeList = () => { if (list) { out.push(`</${list}>`); list = null; } };
  let table = null;
  const flushTable = () => {
    if (!table) return;
    const [head, ...rows] = table.filter((r) => !/^\|\s*-/.test(r));
    const cells = (r) => r.replace(/^\||\|$/g, '').split('|').map((c) => inline(c.trim()));
    out.push(`<table class="t" dir="${dir}"><tr>${cells(head).map((c) => `<th>${c}</th>`).join('')}</tr>` +
      rows.map((r, i) => `<tr${i % 2 ? ' class="z"' : ''}>${cells(r).map((c) => `<td>${c}</td>`).join('')}</tr>`).join('') + '</table>');
    table = null;
  };
  let title = '';
  for (let i = 0; i < lines.length; i++) {
    const raw = lines[i];
    const t = raw.trim();
    if (/^<\/?div/.test(t)) continue;
    if (t.startsWith('|')) { closeList(); (table = table || []).push(t); continue; }
    flushTable();
    if (!t || t === '---') { closeList(); continue; }
    let m;
    if ((m = t.match(/^# (.+)$/))) { title = m[1]; continue; }
    if ((m = t.match(/^## (.+)$/))) { closeList(); out.push(`<h1 dir="${dir}">${inline(m[1])}</h1>`); continue; }
    const vis = V.word(t, inline, rtl);
    if (vis) { closeList(); out.push(vis); continue; }
    if ((m = t.match(L.slot))) {
      closeList();
      const slot = m[1];
      const desc = m[2];
      const next = (lines[i + 1] || '').trim().match(L.mark);
      if (next) i++;
      const pic = pictureFor(slot);
      out.push(`<p class="cap" dir="${dir}">${inline(desc)}</p>`);
      if (pic) {
        const w = Math.min(600, Math.round(600 * Math.min(1, (pic.w / pic.h) / 1.05)) || 600);
        const h = Math.round(w * pic.h / pic.w);
        out.push(`<p class="pic" align="center"><img src="img/${path.basename(pic.png)}" width="${w}" height="${h}"></p>`);
      } else {
        out.push(`<p class="todo" dir="${dir}">[${esc(L.todo)}: ${esc(slot)}]</p>`);
      }
      if (next) {
        const parts = next[1].split(/\((\d+)\)\s*/).filter((p) => p !== '');
        const items = [];
        for (let k = 0; k < parts.length - 1; k += 2) items.push([parts[k], parts[k + 1].replace(/[,،]\s*$/, '').replace(/[.۔]\s*$/, '')]);
        if (items.length) {
          out.push(`<p class="leg" dir="${dir}">${items.map(([n, s]) => `<span class="n">&nbsp;${n}&nbsp;</span> ${inline(s)}`).join('&nbsp;&nbsp;&nbsp; ')}</p>`);
        }
      }
      continue;
    }
    if ((m = t.match(/^>\s?(.*)$/))) { closeList(); out.push(`<table class="tip" dir="${dir}"><tr><td>${inline(m[1])}</td></tr></table>`); continue; }
    if (/^\*\*(Important|اہم)/.test(t)) { closeList(); out.push(`<table class="warn" dir="${dir}"><tr><td>${inline(t)}</td></tr></table>`); continue; }
    if ((m = t.match(/^\*\*([^*]+)\*\*$/))) { closeList(); out.push(`<h2 dir="${dir}">${esc(m[1])}</h2>`); continue; }
    if ((m = raw.match(/^(\s*)- (.*)$/))) {
      const sub = m[1].length >= 2;
      if (!sub && list !== 'ul') { closeList(); out.push(`<ul dir="${dir}">`); list = 'ul'; }
      out.push(`<li${sub ? ' class="sub"' : ''}>${inline(m[2])}</li>`);
      continue;
    }
    if ((m = t.match(/^\d+\.\s+(.*)$/))) {
      if (list !== 'ol') { closeList(); out.push(`<ol dir="${dir}">`); list = 'ol'; }
      out.push(`<li>${inline(m[1])}</li>`);
      continue;
    }
    closeList();
    out.push(`<p dir="${dir}">${inline(t)}</p>`);
  }
  closeList(); flushTable();

  const font = rtl ? "'Jameel Noori Nastaleeq','Noori Nastaliq','Urdu Typesetting','Segoe UI'" : "'Inter','Segoe UI','Calibri'";
  const size = rtl ? '13pt' : '10.5pt';
  return `<!DOCTYPE html><html lang="${rtl ? 'ur' : 'en'}" dir="${dir}"><head><meta charset="utf-8"><title>${esc(title)}</title>
<style>
  @page { size: 21cm 29.7cm; margin: 2cm 2cm 2cm 2cm; }
  body { font-family: ${font}; font-size: ${size}; color: #1F2A24; line-height: ${rtl ? '1.9' : '1.35'}; direction: ${dir}; }
  p { margin: 0 0 6pt; }
  .org { font-family: 'Segoe UI'; font-size: 10pt; color: #0B4D36; font-weight: bold; margin: 0; }
  .ver { font-family: 'Segoe UI'; font-size: 9pt; color: #B8860B; font-weight: bold; margin: 0 0 10pt; }
  .title { font-size: ${rtl ? '22pt' : '20pt'}; color: #0B4D36; font-weight: bold; margin: 4pt 0 8pt; }
  h1 { font-size: ${rtl ? '17pt' : '15pt'}; color: #0B4D36; border-bottom: 1.5pt solid #C9A227; padding-bottom: 3pt; margin: 18pt 0 8pt; page-break-after: avoid; }
  h2 { font-size: ${rtl ? '14pt' : '12pt'}; color: #11704F; margin: 10pt 0 4pt; page-break-after: avoid; }
  li { margin: 0 0 4pt; }
  li.sub { margin-${rtl ? 'right' : 'left'}: 18pt; list-style-type: circle; }
  .cap { font-weight: bold; color: #0B4D36; margin: 10pt 0 4pt; page-break-after: avoid; }
  .pic { margin: 0 0 4pt; text-align: center; page-break-after: avoid; }
  .leg { font-size: ${rtl ? '11pt' : '9.5pt'}; color: #3A4A42; margin: 0 0 10pt; }
  .n { background: #F2C14E; color: #1F2A24; font-weight: bold; font-family: 'Segoe UI'; }
  .todo { border: 1pt dashed #8FB09F; color: #5E7A6C; padding: 14pt; text-align: center; }
  table.t { border-collapse: collapse; width: 100%; margin: 4pt 0 10pt; font-size: ${rtl ? '11pt' : '9.5pt'}; }
  table.t th { background: #0B4D36; color: #fff; text-align: ${rtl ? 'right' : 'left'}; padding: 4pt 6pt; }
  table.t td { border-bottom: 0.5pt solid #D6E2DA; padding: 4pt 6pt; vertical-align: top; }
  table.t tr.z td { background: #F4F8F5; }
  table.v { border-collapse: separate; border-spacing: 3pt; width: 100%; margin: 4pt 0 10pt; font-size: ${rtl ? '11pt' : '9.5pt'}; }
  table.v td { padding: 5pt 7pt; vertical-align: middle; }
  table.tip, table.warn { border-collapse: collapse; width: 100%; margin: 6pt 0 10pt; }
  table.tip td { background: #E8F1FB; border-${rtl ? 'right' : 'left'}: 3pt solid #2F6FB3; padding: 6pt 8pt; }
  table.warn td { background: #FDF1E2; border-${rtl ? 'right' : 'left'}: 3pt solid #D98A1E; padding: 6pt 8pt; }
</style></head><body dir="${dir}">
<p class="org" dir="${dir}">${ORG[key]} · ${esc(G.dept[key])}</p>
<p class="ver" dir="ltr">GMWF 1.6.7 · ${esc(G.tag)} · December 2026</p>
<p class="title" dir="${dir}">${inline(title)}</p>
${out.join('\n')}
</body></html>`;
}

// ── Word saves the HTML as .docx with the pictures inside ───────────────────────
function saveDocx(htmlPath, docxPath) {
  const ps = `
$ErrorActionPreference = 'Stop'
$w = New-Object -ComObject Word.Application
$w.Visible = $false
$w.DisplayAlerts = 0
try {
  $d = $w.Documents.Open('${htmlPath.replace(/'/g, "''")}', $false, $true)
  foreach ($s in @($d.InlineShapes)) { if ($s.LinkFormat) { $s.LinkFormat.SavePictureWithDocument = $true; $s.LinkFormat.BreakLink() } }
  $d.SaveAs2('${docxPath.replace(/'/g, "''")}', 16)
  $d.Close($false)
} finally { $w.Quit() }
`;
  const f = path.join(OUT, '_save.ps1');
  fs.writeFileSync(f, '﻿' + ps, 'utf8');
  execFileSync('powershell', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', f], { stdio: 'inherit' });
  fs.unlinkSync(f);
}

const args = process.argv.slice(2);
const onlyGuide = args.find((a) => K.GUIDES[a]);
const onlyLang = args.find((a) => K.LANG[a]);
for (const gKey of WORD_GUIDES) {
  if (onlyGuide && onlyGuide !== gKey) continue;
  const G = K.GUIDES[gKey];
  for (const key of ['en', 'ur']) {
    if (onlyLang && onlyLang !== key) continue;
    const KEY = key.toUpperCase();
    let secNo = 0;
    const md = fs.readFileSync(path.join(K.DOCS, `${G.name}_${KEY}.md`), 'utf8')
      .replace(/^@include\s+(SHARED_[\w.]+\.md)\s*$/gm, (_, f) => fs.readFileSync(path.join(K.DOCS, f), 'utf8'))
      .replace(/^## N\./gm, () => `## ${++secNo}.`);
    const htmlPath = path.join(OUT, `${G.name}_${KEY}.html`);
    fs.writeFileSync(htmlPath, toWordHtml(K.LANG[key], key, G, md), 'utf8');
    const docx = path.join(K.DOCS, `${G.name}_${KEY}.docx`);
    saveDocx(htmlPath, docx);
    console.log(`${gKey} ${key}: ${docx}`);
  }
}
