// guides/pdf_kit/build_update_1_6_7.js
// Generates the bilingual (English + Urdu) visual guide PDF for GMWF 1.6.7
// using the official GMWF PDF Kit stylesheet, local Inter & Nastaliq fonts,
// real app screenshots, and headless Chrome.

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');

const KIT_DIR = path.resolve(__dirname, 'kit');
const ROOT_DIR = path.resolve(__dirname, '..', '..');
const OUT_PDF = path.join(ROOT_DIR, 'guides', 'pdf', 'GMWF_Update_1.6.7_Visual_Guide_EN_UR.pdf');
const BUILD_DIR = path.join(__dirname, 'build');
const HTML_PATH = path.join(BUILD_DIR, 'GMWF_Update_1.6.7_Visual_Guide_EN_UR.html');

const CHROME_CANDIDATES = [
  'C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe',
  'C:\\Program Files (x86)\\Google\\Chrome\\Application\\chrome.exe',
  'C:\\Program Files (x86)\\Microsoft\\Edge\\Application\\msedge.exe',
];

function findChrome() {
  for (const p of CHROME_CANDIDATES) {
    if (fs.existsSync(p)) return p;
  }
  throw new Error('Google Chrome or Microsoft Edge not found.');
}

const META = {
  ref: 'GMWF-UPD-1.6.7',
  version_line: 'Version 1.6.7 · December 2026',
  tag: 'Staff Visual Guide',
  dept: 'All Branches · Dispensary · Madrassa · Office · Welfare',
  short: 'GMWF 1.6.7 Update Visual Guide (English & Urdu)',
  title: 'GMWF 1.6.7 — What Is New & How It Works (English & Urdu)',
};

const ORG_EN = 'Gulzar Madina Welfare Foundation';

// Inline SVG icons (matching kit.py)
const ICONS = {
  check: '<path d="M5 12.5l4.5 4.5L19 7.5"/>',
  x: '<path d="M6 6l12 12M18 6L6 18"/>',
  alert: '<path d="M12 3.5l9.5 16.5h-19z"/><path d="M12 10v4.5"/><path d="M12 17.4v.2"/>',
  ban: '<circle cx="12" cy="12" r="9"/><path d="M5.6 5.6l12.8 12.8"/>',
  eye: '<path d="M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12z"/><circle cx="12" cy="12" r="3"/>',
  shield: '<path d="M12 3l8 3v6c0 4.5-3.2 7.8-8 9-4.8-1.2-8-4.5-8-9V6z"/><path d="M8.8 12l2.4 2.4 4-4.4"/>',
  arrow: '<path d="M5 12h14M13 6l6 6-6 6"/>',
  clock: '<circle cx="12" cy="12" r="9"/><path d="M12 7v5.5l3.5 2"/>',
  box: '<path d="M3.5 8l8.5-4.5L20.5 8v8.5L12 21l-8.5-4.5z"/><path d="M3.5 8l8.5 4.5L20.5 8M12 12.5V21"/>',
  pill: '<g transform="rotate(-40 12 12)"><rect x="2.5" y="8" width="19" height="8" rx="4"/><path d="M12 8v8"/></g>',
  file: '<path d="M6 3.5h8l4 4V20.5H6z"/><path d="M14 3.5v4h4M9 12h6M9 15.5h6"/>',
  book: '<path d="M4 5.5c3-1 5.5-.8 8 1 2.5-1.8 5-2 8-1V19c-3-1-5.5-.8-8 1-2.5-1.8-5-2-8-1z"/><path d="M12 6.5V20"/>',
  users: '<circle cx="9" cy="8" r="3"/><path d="M3.5 19c0-3 2.5-5 5.5-5s5.5 2 5.5 5"/><circle cx="17" cy="9" r="2.3"/><path d="M16.5 14c2.5 0 4 1.5 4 4"/>',
  sync: '<path d="M4.5 12a7.5 7.5 0 0113-5l2 2M19.5 12a7.5 7.5 0 01-13 5l-2-2"/><path d="M19.5 4v5h-5M4.5 20v-5h5"/>',
  search: '<circle cx="11" cy="11" r="6.5"/><path d="M16 16l4.5 4.5"/>',
  pot: '<path d="M5 10h14v6a4 4 0 01-4 4H9a4 4 0 01-4-4z"/><path d="M3.5 10h17M9 7c0-1.5 1-1.5 1-3M14 7c0-1.5 1-1.5 1-3"/>',
};

function ic(name, size = 5, color = 'currentColor', sw = 2.2) {
  return `<svg width="${size}mm" height="${size}mm" viewBox="0 0 24 24" fill="none" stroke="${color}" stroke-width="${sw}" stroke-linecap="round" stroke-linejoin="round" style="flex:none;vertical-align:middle">${ICONS[name]}</svg>`;
}

const lbl = (t) => `<span class="lbl">${t}</span>`;
const code = (t) => `<span class="code">${t}</span>`;
const btn = (t, kind = '') => `<span class="btn ${kind}">${t}</span>`;
const ur = (t, cls = 'ur') => `<div class="${cls}" dir="rtl">${t}</div>`;

function hero(kicker, title, leadEn, leadUr) {
  return `<div class="hero"><span class="kicker">${kicker}</span><h1>${title}</h1>` +
    (leadEn ? `<p class="lead">${leadEn}</p>` : '') +
    (leadUr ? ur(leadUr) : '') + '</div>';
}

function h2(en, urdu) {
  return `<h2><span class="bar"></span><span>${en}</span>${urdu ? `<span class="h2ur">${urdu}</span>` : ''}</h2>`;
}

function step(n, en, urdu, gold = false) {
  return `<div class="step"><div class="num${gold ? ' gold' : ''}">${n}</div><div class="sc"><div class="en">${en}</div>${urdu ? ur(urdu) : ''}</div></div>`;
}
const steps = (...items) => `<div class="steps">${items.join('')}</div>`;

const CO_ICON = { stop: 'ban', warn: 'alert', tip: 'eye', ok: 'check', rule: 'shield' };
function callout(kind, title, body, urTitle, urBody) {
  const uu = (urTitle || urBody) ? ur(`${urTitle ? `<b>${urTitle}</b> ` : ''}${urBody || ''}`) : '';
  return `<div class="co ${kind}"><div class="ico">${ic(CO_ICON[kind], 5, '#fff', 2.4)}</div>` +
    `<div style="flex:1;min-width:0"><div class="t">${title}</div><div class="x">${body}</div>${uu}</div></div>`;
}

function quick(title, ...tiles) {
  const t = tiles.map(([i, e, uu]) =>
    `<div class="q"><div class="qi">${ic(i, 5.5, '#241900', 2.5)}</div><b>${e}</b><div class="qu">${uu}</div></div>`
  ).join('');
  return `<div class="quick"><div class="qt">${title}</div>${t}</div>`;
}

function pflow(...nodes) {
  return '<div class="flow">' + nodes.map(([t, sm, tone], i) => {
    const arrow = i ? `<div class="fa">${ic('arrow', 5.5, '#146C43', 2.6)}</div>` : '';
    const bg = { ok: 'var(--ok1)', warn: 'var(--warn1)', info: 'var(--info1)' }[tone] || '#fff';
    const bd = { ok: '#7CCB9B', warn: '#E2A33B', info: '#8DB8E8' }[tone] || 'var(--line)';
    return `${arrow}<div class="fb" style="background:${bg};border-color:${bd};text-align:center"><div class="num" style="margin:0 auto 1.2mm">${i + 1}</div><b>${t}</b><div class="small muted nq" style="margin-top:.6mm">${sm}</div></div>`;
  }).join('') + '</div>';
}

function fig(imgSrc, pins = [], caption = '', width = '100%') {
  const ps = pins.map(([n, x, y]) => `<div class="pin" style="left:${x}%;top:${y}%">${n}</div>`).join('');
  const c = caption ? `<div class="cap">${caption}</div>` : '';
  return `<div style="width:${width};margin:0 auto"><div class="fig"><img src="${imgSrc}">${ps}</div>${c}</div>`;
}

function legend(...items) {
  const r = items.map(([n, e, uu]) =>
    `<div class="li"><div class="pn">${n}</div><div>${e}${uu ? ur(uu) : ''}</div></div>`
  ).join('');
  return `<div class="legend">${r}</div>`;
}

function card(title, body, icon = 'box', tone = '', urdu = '') {
  return `<div class="card"><div class="top"><div class="ci ${tone}">${ic(icon, 4.8)}</div>` +
    `<div><div class="ct">${title}</div></div></div><p>${body}</p>${urdu ? ur(urdu) : ''}</div>`;
}

function dodont(doTitle, dos, dontTitle, donts) {
  const li = (icn, col, e, uu) => `<li>${ic(icn, 3.8, col, 3)}<div>${e}${uu ? ur(uu) : ''}</div></li>`;
  return `<div class="dd"><div class="do"><h4>${ic('check', 4.2, '#1E8E4E', 3)}${doTitle}</h4><ul>${dos.map(([e, u]) => li('check', '#1E8E4E', e, u)).join('')}</ul></div>` +
    `<div class="dont"><h4>${ic('x', 4.2, '#C0272D', 3)}${dontTitle}</h4><ul>${donts.map(([e, u]) => li('x', '#C0272D', e, u)).join('')}</ul></div></div>`;
}

function pageWrap(inner, n, total) {
  return `<section class="page">
<header class="hdr">
  <div class="logo"><img src="../kit/img/logo.png"></div>
  <div class="org"><b>${ORG_EN}</b><span>${META.dept}</span></div>
  <div class="meta"><b>${META.ref}</b><br>${META.version_line}<br><span class="tag">${META.tag}</span></div>
</header>
<main class="body">${inner}</main>
<footer class="ftr"><span><b>GMWF</b> · ${META.short}</span><span>Page ${n} / ${total}</span></footer>
</section>`;
}

function buildPages() {
  // PAGE 1: Big Picture (At a Glance + How Updating Works)
  const p1 = (
    hero(
      'New Update Coming Soon · نیا اپ ڈیٹ جلد آ رہا ہے',
      'GMWF 1.6.7 — Simple Visual Guide',
      'Everything new in plain words and pictures, so every staff member knows what to expect.',
      'آنے والے نئے اپ ڈیٹ کی تمام تبدیلیاں آسان الفاظ اور تصویروں کے ساتھ، تاکہ ہر کوئی دیکھ کر سمجھ جائے۔'
    )
    + quick(
      '4 Big Improvements · چار بڑی آسانیاں',
      ['sync', 'No More Freezing', 'ایپ اب رکے گی نہیں'],
      ['box', 'Nothing Is Deleted', 'کوئی ڈیٹا ضائع نہیں ہوگا'],
      ['file', 'WhatsApp & New PDFs', 'واٹس ایپ اور نئی پرچی'],
      ['pill', 'One Stock Everywhere', 'ہر جگہ ایک ہی اسٹاک']
    )
    + h2('How the Update Will Happen', 'اپ ڈیٹ کیسے ہوگا؟')
    + pflow(
      ['1. Close App', 'تمام کمپیوٹر پر ایپ بند کریں', ''],
      ['2. Server PC First', 'پہلے مین سرور پی سی اپ ڈیٹ ہو گا', 'info'],
      ['3. All Desk PCs', 'پھر تمام ڈیسک پی سی اپ ڈیٹ ہوں گے', 'ok'],
      ['4. Start Clinic', 'اب معمول کے مطابق کام شروع کریں', 'ok']
    )
    + h2('What You Will Notice Right Away', 'فوراً نظر آنے والی تبدیلیاں')
    + steps(
      step(1,
        `<b>App is much faster:</b> Reception, Doctor, Dispenser, Madrassa and Office screens open in a blink instead of freezing.`,
        '<b>ایپ بہت تیز ہو گئی ہے:</b> ریسپشن، ڈاکٹر، ڈسپنسر، مدرسہ اور آفس کی اسکرینیں اب رکیں گی نہیں۔'
      ),
      step(2,
        `<b>Old records moved to Archive:</b> Tokens older than 6 months move to an Archive folder automatically. <b>Nothing is deleted</b> — past visits still show up.`,
        '<b>پرانا ریکارڈ آرکائیو میں محفوظ:</b> 6 ماہ سے پرانے ٹوکن محفوظ آرکائیو میں چلے جائیں گے۔ <b>کچھ بھی ڈیلیٹ نہیں ہوگا</b> — مریض کی پرانی ہسٹری ہمیشہ نظر آئے گی۔'
      ),
      step(3,
        `<b>Auto-start on Windows:</b> When you turn on the PC and sign in, GMWF opens automatically.`,
        '<b>کمپیوٹر آن ہوتے ہی خود چلے گی:</b> ونڈوز آن ہونے پر ایپ خود بخود کھل جایا کرے گی۔',
        true
      )
    )
    + callout(
      'stop',
      'IMPORTANT — Update All PCs of a Branch Together',
      'Never run the new version on one desk and the old version on another desk in the same branch.',
      'اہم ہدایت — برانچ کے تمام کمپیوٹر ایک ساتھ اپ ڈیٹ کریں:',
      'ایک ہی برانچ میں پرانا اور نیا ورژن ملا کر نہ چلائیں۔'
    )
  );

  // PAGE 2: Dispensary & Medicine Stock (Real Screenshot + Pins)
  const p2 = (
    hero(
      'Dispensary & Stock · ڈسپنسری اور دوائیوں کا اسٹاک',
      'Medicine Inventory — What You Will See',
      'Doctor and Dispenser now always see the exact same stock numbers. Here is how the screen works.',
      'ڈاکٹر اور ڈسپنسر کو اب ہمیشہ بالکل ایک جیسا اسٹاک نظر آئے گا۔ اسکرین پر ہر چیز کا مطلب دیکھیں:'
    )
    + fig('../kit/img/shot_dashboard.png', [
      [1, 47, 5],
      [2, 50, 17],
      [3, 27, 48],
      [4, 43, 73],
    ], 'Real screen: Medicine Inventory overview · دوائیوں کے اسٹاک کی اصل اسکرین', '58%')
    + legend(
      [1, `<b>Branch Name</b> — Always check your branch here before adding or editing.`, 'ہمیشہ اپنی برانچ کا نام چیک کریں۔'],
      [2, `<b>4 Summary Boxes</b> — Formulas, Total Units, ${lbl('Low Stock')}, ${lbl('Expiring Soon')}.`, 'کل دوائیاں، کم اسٹاک اور جلد ختم ہونے والی دوائیاں۔'],
      [3, `<b>Easy Search</b> — Type ${code('001')}, ${code('1')}, or ${code('TAB-001')} — all find the medicine.`, 'تلاش میں صرف نمبر یا نام لکھیں، فوراً مل جائے گا۔'],
      [4, `<b>Clean Batch List</b> — Each expiry month is in one row; warning tags show duplicates.`, 'ہر ایکسپائری الگ قطار میں واضح نظر آتی ہے۔']
    )
    + h2('Simple New Rules in Dispensary', 'ڈسپنسری کے نئے آسان اصول')
    + steps(
      step(1,
        `<b>Adding a new medicine:</b> Just pick the type (Tablet, Syrup, Injection). The barcode (${code('TAB-001')}) is created automatically.`,
        '<b>نئی دوائی شامل کرنا:</b> صرف قسم چنیں (گولی، شربت، ٹیکہ)۔ بارکوڈ خود بن جائے گا۔'
      ),
      step(2,
        `<b>Auto-counted items:</b> Giving medicine automatically counts <b>1 envelope per patient</b>, <b>1 empty bottle per syrup</b>, and <b>1 drip set + cannula per infusion</b>.`,
        '<b>خودکار گنتی:</b> دوائی دیتے وقت فی مریض <b>1 لفافہ</b>، فی شربت <b>1 خالی بوتل</b>، اور ڈرپ کے ساتھ <b>ڈرپ سیٹ + کینولا</b> خود کم ہو جائیں گے۔'
      )
    )
  );

  // PAGE 3: Editing Stock, Confirmation & Desk Header (Real Screenshots + Mockup)
  const p3 = (
    hero(
      'Stock Requests & Desk Screen · اسٹاک کی درستگی اور ڈیسک اسکرین',
      'Fixing Mistakes & Checking Connection',
      'If stock needs correction, send a quick edit request. Also see the new clean top bar on every desk.',
      'اگر اسٹاک میں کوئی غلطی ہو تو ترمیم کی درخواست بھیجیں۔ ساتھ ہی ڈیسک کی نئی اسکرین دیکھیں:'
    )
    + `<div class="grid2" style="gap:4mm;margin-bottom:2mm">
        <div>
          ${fig('../kit/img/shot_request_edit.png', [[1, 30, 7], [2, 24, 38]], '1. Send Edit Request · ترمیم کی درخواست', '66%')}
        </div>
        <div>
          ${fig('../kit/img/shot_receipt.png', [[3, 52, 4], [4, 72, 93]], '2. Saved & Synced Confirmation · محفوظ ہونے کی تصدیق', '74%')}
        </div>
      </div>`
    + legend(
      [1, `<b>Request Edit:</b> Fix wrong quantity or expiry; goes to Doctor / Manager for approval.`, 'غلط تعداد یا تاریخ درست کر کے منظوری کے لیے بھیجیں۔'],
      [2, `<b>Barcode:</b> Enter ${code('001')}–${code('999')} or scan pack.`, 'بارکوڈ نمبر لکھیں یا اسکین کریں۔'],
      [3, `<b>Saved & Synced:</b> Shows green confirmation when saved on PC & cloud.`, 'محفوظ ہونے پر سبز تصدیقی پیغام نظر آتا ہے۔'],
      [4, `<b>Next Step:</b> Press ${btn('+ Add more medicines')} or ${btn('Back to inventory', 'out')}.`, 'مزید دوائیاں شامل کریں یا واپس جائیں۔']
    )
    + h2('New Desk Top Bar (Doctor · Reception · Dispenser)', 'ڈیسک اسکرین کی نئی اوپری پٹی')
    + `<div class="mock-bar">
        <div class="mock-brand"><b>GMWF Clinic</b><span>Jalalpur Jattan</span></div>
        <div class="mock-pill"><span class="dot-ok"></span> Server ✓ &nbsp;·&nbsp; <span class="dot-ok"></span> Cloud ✓ &nbsp;·&nbsp; <b>4 Waiting</b></div>
        <div class="mock-menu">⋮</div>
      </div>`
    + steps(
      step(1,
        `<b>One connection pill:</b> Green dots mean your PC is connected to the Server PC and Cloud, plus how many patients are waiting.`,
        '<b>سبز نشان:</b> اس کا مطلب ہے کہ آپ کا کمپیوٹر سرور اور کلاؤڈ سے جڑا ہوا ہے، اور کتنے مریض انتظار میں ہیں۔'
      ),
      step(2,
        `<b>Doctor sees real available stock:</b> Shelf stock minus today's prescriptions that are not dispensed yet.`,
        '<b>ڈاکٹر کو اصل دستیاب اسٹاک نظر آتا ہے:</b> یعنی الماری میں موجود دوائی منفی آج کی وہ پرچیاں جو ابھی دی نہیں گئیں۔'
      )
    )
  );

  // PAGE 4: WhatsApp Sending & New Prescription / Receipt PDFs
  const p4 = (
    hero(
      'WhatsApp & New PDFs · واٹس ایپ اور نئی پرچی / رسید',
      'Send Prescriptions & Receipts on WhatsApp',
      'Click one button on Windows desks to send a clean PDF prescription or donation receipt directly on WhatsApp.',
      'اب ونڈوز کمپیوٹر سے ایک کلک پر مریض کی پرچی یا عطیہ کی رسید پی ڈی ایف کی شکل میں واٹس ایپ پر بھیجیں:'
    )
    + `<div class="grid2" style="gap:4mm;margin-bottom:3mm">
        <div class="mock-card">
          <div class="mock-title">1. WhatsApp Live Progress Note · واٹس ایپ پیغام</div>
          <div class="wa-btn-row">
            <span class="wa-btn">WhatsApp PDF</span>
            <span class="wa-btn disabled">No Phone (Grey)</span>
          </div>
          <div class="wa-toast">
            <div class="wa-step done">✓ Confirming name &amp; number…</div>
            <div class="wa-step done">✓ Opening WhatsApp chat…</div>
            <div class="wa-step active">⏳ Attaching PDF — please wait…</div>
            <div class="wa-step">4. Sent! (PDF always goes with message)</div>
          </div>
          <div class="small muted" style="margin-top:1.5mm">A small box stays on top showing each step.</div>
        </div>
        <div class="mock-card">
          <div class="mock-title">2. Redesigned Prescription PDF · نئی پرچی</div>
          <div class="rx-box">
            <div class="rx-hdr"><b>GMWF</b> · Prescription / نسخہ</div>
            <div class="rx-row"><span>Patient: Ahmad Ali (42y)</span><span>BP: 120/80</span></div>
            <div class="rx-diag">Diagnosis: Seasonal Flu</div>
            <div class="rx-med">1. Tab. Panadol 500mg <span class="rx-pill">Morning</span> <span class="rx-pill">Night</span></div>
            <div class="rx-med">2. Syp. Amoxil 15ml <span class="rx-pill">3× Daily</span></div>
            <div class="rx-ur" dir="rtl">دوائی کھانے کے بعد لیں · برانچ ہیلپ لائن</div>
          </div>
        </div>
      </div>`
    + h2('How to Send on WhatsApp (3 Easy Steps)', 'واٹس ایپ پر بھیجنے کا آسان طریقہ')
    + steps(
      step(1,
        `Make sure the phone number is saved (if there is no number, the WhatsApp button stays grey).`,
        'یقینی بنائیں کہ فون نمبر درج ہے (نمبر نہ ہونے پر بٹن ہلکا/بند رہے گا)۔'
      ),
      step(2,
        `Press the green ${btn('WhatsApp', 'gr')} button and check the person's name and number in the popup.`,
        'سبز واٹس ایپ بٹن دبائیں اور نام و نمبر کی تصدیق کریں۔'
      ),
      step(3,
        `<b>Wait quietly</b> while the small on-top box attaches the PDF and sends it. Do not click away until it says <b>Sent</b>.`,
        '<b>تھوڑا انتظار کریں</b> جب تک اوپر والا چھوٹا باکس فائل لگا کر <b>Sent</b> نہ دکھائے۔ اس دوران کی بورڈ یا ماؤس نہ چلائیں۔',
        true
      )
    )
    + callout(
      'tip',
      'New 80mm / 58mm Receipt Printer Support',
      'Donation receipts now support thermal receipt printers (80 mm & 58 mm rolls) and remember your choice per PC.',
      'نئے پرنٹر کی سہولت:',
      'عطیات کی رسید اب چھوٹے تھرمل پرنٹر (80mm / 58mm رول) پر بھی پرنٹ ہو سکتی ہے۔'
    )
  );

  // PAGE 5: Madrassa, Ramadan CNIC Camera, Office & Dasterkhwaan
  const p5 = (
    hero(
      'All Other Departments · مدرسہ، رمضان، دفتر اور دسترخوان',
      'What Changed in Madrassa, Welfare & Office',
      'Important fixes for teachers, parents, Ramadan ration teams, office staff, and kitchen teams.',
      'مدرسہ، رمضان راشن، آفس اور دسترخوان کے عملے کے لیے اہم آسانیاں:'
    )
    + `<div class="grid2" style="gap:3.5mm;margin-bottom:3mm">
        ${card(
          'Madrassa Fees & Daily Log',
          `• <b>No fee on leave, Sundays, or closed days.</b><br>• <b>"Record a payment"</b> previews which months are covered.<br>• <b>Daily Log saves offline</b> and shows "Saved — waiting to upload".<br>• <b>Guardian Portal</b> no longer freezes.`,
          'book', 'g',
          'چھٹی، اتوار یا بند دنوں کی فیس نہیں لگے گی۔ روزانہ حاضری بغیر انٹرنیٹ کے بھی محفوظ ہو جائے گی۔'
        )}
        ${card(
          'Ramadan Rations — CNIC Camera',
          `• Scan CNIC using <b>Live Camera</b>, <b>Barcode/QR</b>, card photo, or USB scanner.<br>• Always verify the <b>"Check card details"</b> box before saving.<br>• Entries are saved per <b>Hijri year</b> (Ramadan 1448).`,
          'search', 'gold',
          'شناختی کارڈ لائیو کیمرے یا بارکوڈ سے اسکین کریں۔ محفوظ کرنے سے پہلے تفصیلات ضرور چیک کریں۔'
        )}
        ${card(
          'Office, Payroll & Users',
          `• <b>Payroll matches payout</b> accurately; salary edits ask for a reason &amp; start date.<br>• <b>Dates are day-first</b> (${code('dd-mm-yyyy')}) everywhere.<br>• Deleted staff or users never "come back" from another PC.`,
          'users', 'info',
          'تنخواہ کا حساب بالکل درست ہو گیا ہے۔ ہر جگہ تاریخ دن-مہینہ-سال کے حساب سے لکھی جائے گی۔'
        )}
        ${card(
          'Dasterkhwaan & Donations',
          `• Food tokens upload reliably with an ${lbl('Upload now')} strip.<br>• Older food history loads from the cloud when needed.<br>• Food log &amp; kitchen stock screens have a cleaner look.`,
          'pot', 'g',
          'کھانے کے ٹوکن آسانی سے اپ لوڈ ہوں گے اور پرانا ریکارڈ بھی کلاؤڈ سے مل جائے گا۔'
        )}
      </div>`
    + callout(
      'ok',
      'Patient Names & Blood Pressure Fixed',
      'Urdu patient names and children are never mixed with the father’s name. Low BP (like 90/50) now correctly shows as LOW, not HIGH.',
      'مریضوں کے نام اور بلڈ پریشر کی درستگی:',
      'بچوں کے نام والد کے نام سے نہیں بدلیں گے، اور کم بلڈ پریشر (مثلاً 90/50) اب صحیح طور پر LOW دکھائی دے گا۔'
    )
  );

  // PAGE 6: Server PC, Biometric Devices & Do's / Don'ts
  const p6 = (
    hero(
      'Server PC & Daily Rules · سرور پی سی اور روزمرہ ہدایات',
      'Server Dashboard, Biometric & Do’s / Don’ts',
      'A quick look at the new Server Dashboard and simple rules so the whole branch runs smoothly.',
      'نیا سرور ڈیش بورڈ اور تمام عملے کے لیے آسان ہدایات تاکہ برانچ میں کوئی مسئلہ نہ ہو:'
    )
    + `<div class="grid2" style="gap:3.5mm;margin-bottom:3mm">
        <div class="mock-card">
          <div class="mock-title">New Server PC Dashboard · سرور ڈیش بورڈ</div>
          <div class="srv-row"><span>Connected Desks</span><b style="color:var(--ok)">4 Online</b></div>
          <div class="srv-row"><span>Cloud Sync</span><b style="color:var(--info)">↑ Uploading 2 · ↓ Done</b></div>
          <div class="srv-row"><span>Branch Health</span><b style="color:var(--ok)">Fast · No Freezes</b></div>
          ${ur('سرور اسکرین پر تمام جڑے ہوئے ڈیسک اور اپ لوڈ کی حالت ایک نظر میں دکھائی دیتی ہے۔')}
        </div>
        <div class="mock-card">
          <div class="mock-title">Biometric Attendance Devices · بائیومیٹرک مشین</div>
          <div class="srv-row"><span>One Reader PC</span><b>Per Branch</b></div>
          <div class="srv-row"><span>Device Clock</span><b style="color:var(--ok)">Auto-Synced</b></div>
          <div class="srv-row"><span>Who Can Edit</span><b>Admin / HQ / Server Only</b></div>
          ${ur('حاضری کی مشین کا وقت خودکار سیٹ ہوگا۔ صرف ایڈمن یا ہیڈ آفس تبدیلی کر سکیں گے۔')}
        </div>
      </div>`
    + h2('Quick Do’s & Don’ts for Everyone', 'تمام عملے کے لیے ضروری ہدایات')
    + dodont(
      'DO THIS · یہ کریں',
      [
        ['Update <b>all PCs of your branch together</b> (Server + all desks).', 'اپنی برانچ کے تمام کمپیوٹر ایک ساتھ اپ ڈیٹ کریں۔'],
        ['Wait for <b>"Sent"</b> when sending a prescription or receipt on WhatsApp.', 'واٹس ایپ پر پرچی بھیجتے وقت Sent آنے تک انتظار کریں۔'],
        ['Check the <b>"Check card details"</b> box when scanning a CNIC.', 'شناختی کارڈ اسکین کرتے وقت تفصیلات ضرور چیک کریں۔'],
        ['Report any freeze by sending <code>gmwf_perf.log</code> from the Server PC.', 'اگر کوئی رکاوٹ آئے تو سرور پی سی سے log فائل بھیجیں۔'],
      ],
      'DO NOT DO THIS · یہ نہ کریں',
      [
        ['Do <b>not</b> mix old and new app versions in the same branch.', 'ایک برانچ میں پرانا اور نیا ورژن ملا کر نہ چلائیں۔'],
        ['Do <b>not</b> panic if 6-month-old tokens are not in today’s list — they are safe in Archive.', 'پرانے ٹوکن نہ دیکھ کر پریشان نہ ہوں، وہ آرکائیو میں محفوظ ہیں۔'],
        ['Do <b>not</b> press keys while WhatsApp is attaching a PDF.', 'جب واٹس ایپ پر فائل لگ رہی ہو تو کی بورڈ نہ چلائیں۔'],
        ['Do <b>not</b> change biometric device settings unless you are Admin / HQ.', 'ایڈمن کی اجازت کے بغیر بائیومیٹرک مشین کی سیٹنگ نہ چھیڑیں۔'],
      ]
    )
  );

  const pages = [p1, p2, p3, p4, p5, p6];
  return pages.map((p, i) => pageWrap(p, i + 1, pages.length)).join('\n');
}

const EXTRA_CSS = `
.hero{margin:0 0 2.5mm!important}
h1{font-size:21pt!important;margin:0 0 1.5mm!important}
h2{margin:3mm 0 1.8mm!important}
.step{margin-bottom:1.6mm!important}
.flow{margin:1mm 0 2mm!important}
.fb{padding:2mm 2.4mm!important}
.co{padding:2.2mm 3.2mm!important;margin-top:1.5mm!important}
.co .ur{line-height:1.8!important}
.step .ur{margin-top:0!important;line-height:1.85!important}
.quick{grid-template-columns:repeat(4,minmax(0,1fr))!important;gap:2.2mm!important;margin-bottom:2.5mm!important}
.quick .q{padding:2.2mm 2mm!important}
.quick .q b{font-size:8.6pt!important}
.quick .q .qu{font-size:9.5pt!important;line-height:1.7!important}
.mock-bar{display:flex;align-items:center;justify-content:space-between;background:var(--g9);color:#fff;
  padding:2.4mm 3.5mm;border-radius:2.4mm;margin:1.5mm 0 3mm;border-bottom:1mm solid var(--gold)}
.mock-brand b{font-size:10.5pt;display:block;line-height:1.1}
.mock-brand span{font-size:7.8pt;color:#BFE3CF}
.mock-pill{background:#164F3C;border:1px solid #3C8E6B;padding:1mm 3mm;border-radius:10mm;font-size:8.5pt;display:flex;align-items:center;gap:1.2mm}
.dot-ok{display:inline-block;width:2.2mm;height:2.2mm;border-radius:50%;background:#4ADE80}
.mock-menu{font-size:13pt;font-weight:800;padding:0 1.5mm}

.mock-card{background:var(--soft);border:1px solid var(--line);border-radius:2.6mm;padding:2.8mm 3.2mm}
.mock-title{font-weight:800;font-size:9.5pt;color:var(--g9);margin-bottom:2mm;border-bottom:1px solid var(--line);padding-bottom:1mm}
.wa-btn-row{display:flex;gap:2mm;margin-bottom:2mm}
.wa-btn{background:#1E8E4E;color:#fff;font-weight:700;font-size:8.2pt;padding:1mm 2.8mm;border-radius:1.6mm}
.wa-btn.disabled{background:#CBD5E1;color:#64748B}
.wa-toast{background:#fff;border:1px solid #A7F3D0;border-left:1.2mm solid #1E8E4E;border-radius:1.6mm;padding:1.8mm 2.4mm;font-size:8pt;line-height:1.5}
.wa-step.done{color:var(--ok);font-weight:600}
.wa-step.active{color:var(--warn);font-weight:700}

.rx-box{background:#fff;border:1px solid var(--line);border-radius:1.8mm;padding:2mm 2.4mm;font-size:7.8pt}
.rx-hdr{background:var(--g9);color:#fff;padding:1mm 2mm;border-radius:1mm;font-weight:700;margin-bottom:1.4mm;font-size:8pt}
.rx-row{display:flex;justify-content:space-between;font-weight:700;color:var(--ink);margin-bottom:1mm}
.rx-diag{background:var(--g0);border-left:1mm solid var(--g7);padding:.7mm 1.5mm;margin-bottom:1.2mm;font-weight:600}
.rx-med{margin-bottom:.8mm;color:var(--ink2)}
.rx-pill{display:inline-block;background:var(--g1);color:var(--g9);font-weight:700;font-size:7pt;padding:.1mm 1.4mm;border-radius:2mm;margin-left:.6mm}
.rx-ur{font-family:'Nastaliq','Inter';font-size:8.5pt;color:var(--g7);border-top:1px dashed var(--line);margin-top:1mm;padding-top:.6mm}

.srv-row{display:flex;justify-content:space-between;background:#fff;border:1px solid var(--line);border-radius:1.4mm;padding:1.2mm 2.2mm;margin-bottom:1.2mm;font-size:8.4pt}
.card p{font-size:8.6pt;line-height:1.45}
.card .ur{font-size:9.8pt;line-height:1.95}
`;

function main() {
  fs.mkdirSync(BUILD_DIR, { recursive: true });
  fs.mkdirSync(path.dirname(OUT_PDF), { recursive: true });

  const body = buildPages();
  const doc = `<!doctype html>
<html lang="en" dir="ltr">
<head>
  <meta charset="utf-8">
  <title>${META.title}</title>
  <link rel="stylesheet" href="../kit/style.css">
  <style>${EXTRA_CSS}</style>
</head>
<body>${body}</body>
</html>`;

  fs.writeFileSync(HTML_PATH, doc, 'utf-8');

  const chrome = findChrome();
  const fileUrl = 'file:///' + HTML_PATH.replace(/\\/g, '/');

  // Check overflow using headless Chrome dump-dom / or print directly
  execFileSync(chrome, [
    '--headless=new',
    '--disable-gpu',
    '--no-sandbox',
    '--print-to-pdf=' + OUT_PDF,
    '--no-pdf-header-footer',
    fileUrl,
  ], { stdio: 'inherit' });

  console.log('Generated PDF:', OUT_PDF);
}

main();
