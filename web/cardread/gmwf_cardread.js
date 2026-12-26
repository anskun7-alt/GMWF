// GMWF card reading in the browser. Everything is served from this folder
// (no outside site): English text = tesseract.js, barcode / QR = the
// browser's own reader or zxing-wasm, Urdu = onnxruntime-web (used by the
// app's Urdu line reader). Nothing here is loaded until a card is read.
(function () {
  const base = new URL('cardread/', document.baseURI).href;
  const loading = {};
  function script(name) {
    return (loading[name] ??= new Promise((ok, bad) => {
      const s = document.createElement('script');
      s.src = base + name;
      s.onload = () => ok();
      s.onerror = () => { delete loading[name]; bad(new Error('Could not load ' + name)); };
      document.head.appendChild(s);
    }));
  }

  let worker = null;
  async function textWorker() {
    if (worker) return worker;
    await script('tesseract.min.js');
    return (worker ??= Tesseract.createWorker('eng', 1, {
      workerPath: base + 'worker.min.js',
      corePath: base,
      langPath: base,
      gzip: true,
      workerBlobURL: false,
    }).then(async (w) => {
      // One block of text with gaps (a card), spaces kept between words.
      await w.setParameters({ tessedit_pageseg_mode: '11', preserve_interword_spaces: '1' });
      return w;
    }).catch((e) => { worker = null; throw e; }));
  }

  // Lines that sit on one row are joined left to right (sparse text gives
  // every word group as its own "line").
  function rows(lines) {
    lines.sort((a, b) => (a.y0 + a.y1) - (b.y0 + b.y1));
    const out = [];
    for (const l of lines) {
      const mid = (l.y0 + l.y1) / 2, h = l.y1 - l.y0;
      const row = out.find((r) => Math.abs((r.y0 + r.y1) / 2 - mid) < Math.min(h, r.y1 - r.y0) * 0.5
        && (l.x0 - r.x1) < h * 2.2 && (r.x0 - l.x1) < h * 2.2);
      if (!row) { out.push({ ...l, words: [...l.words] }); continue; }
      const left = l.x0 < row.x0;
      row.text = left ? l.text + ' ' + row.text : row.text + ' ' + l.text;
      row.words = left ? [...l.words, ...row.words] : [...row.words, ...l.words];
      row.x0 = Math.min(row.x0, l.x0); row.x1 = Math.max(row.x1, l.x1);
      row.y0 = Math.min(row.y0, l.y0); row.y1 = Math.max(row.y1, l.y1);
    }
    return out.sort((a, b) => a.y0 - b.y0 || a.x0 - b.x0);
  }

  window.gmwfCardRead = {
    /// Text of a picture (bytes of a JPEG / PNG) as JSON: {text, lines:[{text,x0,y0,x1,y1,words:[...]}]}.
    /// `text` is the reader's own plain text (best for the details), `lines` say where things are.
    async text(bytes) {
      const w = await textWorker();
      const { data } = await w.recognize(new Blob([bytes]), {}, { blocks: true, text: true });
      const lines = [];
      for (const b of data.blocks || []) for (const p of b.paragraphs || []) for (const l of p.lines || []) {
        const words = (l.words || []).filter((x) => x.confidence > 25 && x.text.trim())
          .map((x) => ({ text: x.text.trim(), x0: x.bbox.x0, y0: x.bbox.y0, x1: x.bbox.x1, y1: x.bbox.y1 }));
        if (!words.length) continue;
        lines.push({
          text: words.map((x) => x.text).join(' '),
          x0: Math.min(...words.map((x) => x.x0)), y0: Math.min(...words.map((x) => x.y0)),
          x1: Math.max(...words.map((x) => x.x1)), y1: Math.max(...words.map((x) => x.y1)), words,
        });
      }
      return JSON.stringify({ text: data.text || '', lines: rows(lines) });
    },

    /// The content of a QR / PDF417 code in a picture, or ''.
    async code(bytes) {
      const blob = new Blob([bytes]);
      try {
        if ('BarcodeDetector' in window) {
          const kinds = await BarcodeDetector.getSupportedFormats();
          const want = ['qr_code', 'pdf417'].filter((k) => kinds.includes(k));
          if (want.length) {
            const found = await new BarcodeDetector({ formats: want }).detect(await createImageBitmap(blob));
            if (found.length && found[0].rawValue) return found[0].rawValue;
          }
        }
      } catch (_) { /* the other reader below */ }
      await script('zxing_reader.js');
      ZXingWASM.prepareZXingModule({ overrides: { locateFile: (p, prefix) => p.endsWith('.wasm') ? base + 'zxing_reader.wasm' : prefix + p } });
      const got = await ZXingWASM.readBarcodes(blob, { tryHarder: true, tryRotate: true, tryInvert: true, formats: ['QRCode', 'PDF417'] });
      const hit = got.find((g) => g.isValid !== false && g.text);
      return hit ? hit.text : '';
    },

    /// Loads the engine the Urdu line reader runs on.
    async urduEngine() {
      await script('ort.wasm.min.js');
      ort.env.wasm.wasmPaths = base;
      ort.env.wasm.numThreads = 1;
      return true;
    },
  };
})();
