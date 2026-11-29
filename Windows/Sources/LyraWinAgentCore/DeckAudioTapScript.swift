import CLyraWinWebView
import Foundation

/// The document-created script (main world, top frame) that captures the deck's audio INSIDE the page, so the
/// media element plays nowhere else (the Windows counterpart of the Mac CoreAudio tap's `mutedWhenTapped`).
///
/// For every media element that plays, the script calls `createMediaElementSource(el)` once on a 48 kHz
/// `AudioContext` and routes `source -> mix -> AudioWorkletNode('lyra-tap') -> GainNode(0) -> destination`.
/// The destination is connected so the graph is pulled, but the gain makes it silent at the speakers. The
/// worklet posts 512-frame interleaved Float32 stereo blocks (transferable) to the main thread, which writes
/// them into the WebView2 shared buffer ring the host posts (`sharedbufferreceived`); the host's drain thread
/// republishes them for the app. The element's own `volume`, `muted`, `playbackRate` and `preservesPitch` all
/// apply upstream of the source node.
///
/// Protected media cannot be tapped: an EME element (or cross-origin media without CORS, or a tap that comes
/// back all-zero) outputs silence through a media element source, and once an element has a source node it
/// can never play directly again. So the decision is made BEFORE the node is created (`mediaKeys`,
/// `setMediaKeys` / `encrypted` hooks, CORS), the element is then left alone and the page reports
/// `mode = DRM` / `UNAVAILABLE` in the ring header; the app falls back to process loopback and the helper
/// routes the direct audio to a second endpoint (see `DeckAgent+DeckAudio.swift`). A tap that nevertheless
/// produces digital silence for 4 s while an element plays is treated the same way (tap switched off for the
/// tab's session and the page reloaded once).
enum DeckAudioTapScript {
    /// The script text. `layoutJSON` comes from `lyra_deckaudio_layout_json()` (the C header's offsets).
    static func source(layoutJSON: String) -> String {
        prefix.replacingOccurrences(of: "__LAYOUT__", with: layoutJSON) + body
    }

    static var current: String {
        source(layoutJSON: String(cString: lyra_deckaudio_layout_json()))
    }

    private static let prefix = "(() => { const L = __LAYOUT__;\n"

    private static let body = #"""
    'use strict';
    if (window.__lyraTap || window !== window.top) return;
    const TARGET_RATE = L.rate;
    const BLOCK = 512;
    const SILENT_MS = 4000;
    const OFF = L.off;
    const tapOff = (() => { try { return sessionStorage.getItem('__lyraTapOff') === '1'; } catch (e) { return false; } })();

    // ---- shared ring (written here, drained by the host) ----
    let hdr = null, ring = null, wpos = 0, mask = 0;
    const I = (name) => OFF[name] >> 2;
    function attach(buffer) {
      try {
        const h = new Int32Array(buffer, 0, L.hdr >> 2);
        if ((Atomics.load(h, I('magic')) >>> 0) !== (L.magic >>> 0)) return;
        const cap = Atomics.load(h, I('capacity')) >>> 0;
        if (!cap || (cap & (cap - 1)) !== 0 || buffer.byteLength < L.hdr + cap * 8) return;
        hdr = h;
        ring = new Float32Array(buffer, L.hdr, cap * 2);
        mask = cap - 1;
        wpos = Atomics.load(h, I('writeIndex')) >>> 0;
        Atomics.store(h, I('sampleRate'), ctx ? Math.round(ctx.sampleRate) : 0);
        Atomics.store(h, I('attach'), 1);
        publish();
      } catch (e) {}
    }
    try {
      const wv = window.chrome && window.chrome.webview;
      if (wv && wv.addEventListener) {
        wv.addEventListener('sharedbufferreceived', (e) => {
          try {
            const d = e.additionalData;
            if (d && d.kind === 'lyra-deckaudio') attach(e.getBuffer());
          } catch (err) {}
        });
      }
    } catch (e) {}

    function writeBlock(block) {
      if (!ring) return;
      const frames = block.length >> 1;
      let pos = wpos & mask;
      const cap = mask + 1;
      const first = Math.min(frames, cap - pos);
      ring.set(block.subarray(0, first * 2), pos * 2);
      if (frames > first) ring.set(block.subarray(first * 2), 0);
      wpos = (wpos + frames) >>> 0;
      Atomics.store(hdr, I('writeIndex'), wpos | 0);
    }

    // ---- state ----
    let ctx = null, mix = null, node = null, sp = null, sink = null, graph = 'none'; // none | pending | ready | failed
    let blocks = 0, lastNonZero = 0, silentSince = 0, probeTime = 0;
    let epochBumped = false;
    const recs = [];                 // { ref: WeakRef<el>, el (strong while tapped), src, kind: 'tap' | 'direct', why }
    const known = new WeakMap();     // el -> rec
    let sinkLabel = null, sinkId = null;
    const origPlay = HTMLMediaElement.prototype.play;
    const origSetKeys = HTMLMediaElement.prototype.setMediaKeys;

    const WORKLET = `
      class LyraTap extends AudioWorkletProcessor {
        constructor() { super(); this.n = 0; this.buf = new Float32Array(${BLOCK} * 2); this.peak = 0; }
        process(inputs) {
          const inp = inputs[0] || [];
          const l = inp[0], r = inp.length > 1 ? inp[1] : inp[0];
          for (let i = 0; i < 128; i++) {
            const a = l ? l[i] : 0, b = r ? r[i] : 0;
            this.buf[this.n * 2] = a; this.buf[this.n * 2 + 1] = b;
            const m = Math.abs(a) > Math.abs(b) ? Math.abs(a) : Math.abs(b);
            if (m > this.peak) this.peak = m;
            if (++this.n === ${BLOCK}) {
              this.port.postMessage({ d: this.buf.buffer, peak: this.peak }, [this.buf.buffer]);
              this.buf = new Float32Array(${BLOCK} * 2);
              this.n = 0; this.peak = 0;
            }
          }
          return true;
        }
      }
      registerProcessor('lyra-tap', LyraTap);`;

    function onBlock(data, peak) {
      blocks++;
      if (peak > 1e-9) { lastNonZero = performance.now(); silentSince = 0; }
      if (!epochBumped && ring) { epochBumped = true; Atomics.add(hdr, I('epoch'), 1); }
      writeBlock(new Float32Array(data));
    }

    function ensureGraph() {
      if (graph === 'ready' || graph === 'pending') return true;
      if (graph === 'failed') return false;
      try {
        const AC = window.AudioContext || window.webkitAudioContext;
        try { ctx = new AC({ sampleRate: TARGET_RATE, latencyHint: 'interactive' }); } catch (e) { ctx = new AC(); }
        mix = ctx.createGain();
        sink = ctx.createGain();
        sink.gain.value = 0;           // pulled, but silent at the speakers
        sink.connect(ctx.destination);
        mix.connect(sink);             // until the worklet is up
        graph = 'pending';
        if (hdr) Atomics.store(hdr, I('sampleRate'), Math.round(ctx.sampleRate));
        ctx.onstatechange = () => { if (ctx.state === 'suspended') resume(); };
        const useScriptProcessor = () => {
          try {
            sp = ctx.createScriptProcessor(1024, 2, 2);
            sp.onaudioprocess = (ev) => {
              const a = ev.inputBuffer.getChannelData(0);
              const b = ev.inputBuffer.numberOfChannels > 1 ? ev.inputBuffer.getChannelData(1) : a;
              const out = new Float32Array(a.length * 2);
              let peak = 0;
              for (let i = 0; i < a.length; i++) {
                out[i * 2] = a[i]; out[i * 2 + 1] = b[i];
                const m = Math.max(Math.abs(a[i]), Math.abs(b[i]));
                if (m > peak) peak = m;
              }
              onBlock(out.buffer, peak);
            };
            mix.disconnect(); mix.connect(sp); sp.connect(sink);
            graph = 'ready';
          } catch (e) { noWorklet(); }
        };
        if (ctx.audioWorklet && window.Blob && URL.createObjectURL) {
          const url = URL.createObjectURL(new Blob([WORKLET], { type: 'text/javascript' }));
          ctx.audioWorklet.addModule(url).then(() => {
            URL.revokeObjectURL(url);
            node = new AudioWorkletNode(ctx, 'lyra-tap', {
              numberOfInputs: 1, numberOfOutputs: 1, outputChannelCount: [2],
              channelCount: 2, channelCountMode: 'explicit', channelInterpretation: 'speakers'
            });
            node.port.onmessage = (ev) => onBlock(ev.data.d, ev.data.peak);
            mix.disconnect(); mix.connect(node); node.connect(sink);
            graph = 'ready';
          }).catch(() => { try { URL.revokeObjectURL(url); } catch (e) {} useScriptProcessor(); });
        } else {
          useScriptProcessor();
        }
        resume();
        return true;
      } catch (e) { graph = 'failed'; return false; }
    }

    // Neither an AudioWorklet nor a ScriptProcessor: let the tapped elements play through the context's own
    // destination (audible; the app falls back to loopback).
    function noWorklet() {
      graph = 'failed';
      try { mix.disconnect(); mix.connect(ctx.destination); } catch (e) {}
      for (const r of recs) if (r.kind === 'tap') { r.kind = 'direct'; r.why = L.detail.noworklet; }
    }

    function resume() {
      try { if (ctx && ctx.state === 'suspended') ctx.resume().catch(() => {}); } catch (e) {}
    }

    // ---- per-element decision ----
    function classify(el) {
      try {
        if (tapOff) return [false, L.detail.tapoff];
        if (el.__lyraDrm || el.mediaKeys) return [false, L.detail.mediakeys];
        if (el.srcObject) return [true, 0];
        const s = el.currentSrc || '';
        if (!s) return [null, 0];                       // not loaded yet: decide at loadedmetadata / play
        if (/^(blob|data):/i.test(s)) return [true, 0];
        const u = new URL(s, location.href);
        if (u.origin === location.origin) return [true, 0];
        if (el.crossOrigin !== null) return [true, 0];  // CORS request: readable when it loads at all
        return [false, L.detail.cors];
      } catch (e) { return [true, 0]; }
    }

    function consider(el) {
      try {
        if (!el || known.has(el)) return;
        const [ok, why] = classify(el);
        if (ok === null) return;
        const rec = { ref: new WeakRef(el), el: null, src: null, kind: 'direct', why: why };
        known.set(el, rec);
        recs.push(rec);
        if (ok && ensureGraph()) {
          rec.src = ctx.createMediaElementSource(el);
          rec.src.connect(mix);
          rec.el = el;
          rec.kind = graph === 'failed' ? 'direct' : 'tap';
          if (rec.kind === 'direct') rec.why = L.detail.noworklet;
        }
        if (rec.kind === 'direct') applySink(el);
        resume();
        publish();
      } catch (e) {}
    }

    function activeRec() {
      let best = null;
      for (const r of recs) {
        const el = r.ref.deref();
        if (!el) continue;
        if (!el.paused && !el.ended) return r;
        best = r;
      }
      return best;
    }

    function publish() {
      if (!hdr) return;
      try {
        for (let i = recs.length - 1; i >= 0; i--) if (!recs[i].ref.deref()) recs.splice(i, 1);
        const a = activeRec();
        let mode = L.mode.none, detail = 0;
        if (a) {
          if (a.kind === 'tap') mode = L.mode.inpage;
          else { mode = a.why === L.detail.mediakeys ? L.mode.drm : L.mode.unavailable; detail = a.why; }
        } else if (tapOff) { mode = L.mode.unavailable; detail = L.detail.tapoff; }
        Atomics.store(hdr, I('detail'), detail);
        Atomics.store(hdr, I('sources'), recs.filter(r => r.kind === 'tap').length);
        Atomics.store(hdr, I('blocks'), blocks | 0);
        if (ctx) Atomics.store(hdr, I('sampleRate'), Math.round(ctx.sampleRate));
        Atomics.store(hdr, I('mode'), mode);
        Atomics.store(hdr, I('attach'), 1);
      } catch (e) {}
    }

    // A tap that comes back silent while an element plays: protected / unreadable media we failed to predict.
    function checkSilence() {
      if (graph !== 'ready' || !ctx || ctx.state !== 'running') { silentSince = 0; return; }
      const now = performance.now();
      const playing = recs.filter(r => {
        const el = r.kind === 'tap' && r.ref.deref();
        return el && !el.paused && !el.ended && !el.muted && el.volume > 0.01 && el.readyState >= 3;
      });
      if (!playing.length) { silentSince = 0; probeTime = 0; return; }
      if (now - lastNonZero < 1000) { silentSince = 0; return; }
      const el = playing[0].ref.deref();
      if (!silentSince) { silentSince = now; probeTime = el.currentTime; return; }
      if (now - silentSince >= SILENT_MS && el.currentTime - probeTime >= SILENT_MS / 1000 * 0.5) {
        for (const r of playing) { r.kind = 'direct'; r.why = L.detail.silent; }
        try { sessionStorage.setItem('__lyraTapOff', '1'); } catch (e) {}
        publish();
        if (hdr) Atomics.store(hdr, I('detail'), L.detail.silent);
        // The elements keep their (silent) source nodes until the page is reloaded without the tap.
        try {
          if (sessionStorage.getItem('__lyraTapReloaded') !== '1') {
            sessionStorage.setItem('__lyraTapReloaded', '1');
            setTimeout(() => { try { location.reload(); } catch (e) {} }, 300);
          }
        } catch (e) {}
      }
    }

    // ---- direct audio: send it to a second endpoint (the helper mutes that endpoint) ----
    function applySink(el) {
      try { if (sinkId && el.setSinkId && el.sinkId !== sinkId) el.setSinkId(sinkId).catch(() => {}); } catch (e) {}
    }
    async function route(label) {
      const out = { ok: false, reason: '', devices: 0, labelled: 0 };
      try {
        sinkLabel = label || null;
        if (!label) { sinkId = null; return Object.assign(out, { ok: true, reason: 'cleared' }); }
        const devices = (await navigator.mediaDevices.enumerateDevices()).filter(d => d.kind === 'audiooutput');
        out.devices = devices.length;
        out.labelled = devices.filter(d => d.label).length;
        const want = label.toLowerCase();
        const match = devices.find(d => d.label && d.label.toLowerCase() === want)
          || devices.find(d => d.label && (d.label.toLowerCase().includes(want) || want.includes(d.label.toLowerCase())));
        if (!match) { out.reason = out.labelled ? 'no-match' : 'no-labels'; return out; }
        sinkId = match.deviceId;
        let applied = 0, failed = 0;
        for (const r of recs) {
          const el = r.ref.deref();
          if (!el || r.kind !== 'direct') continue;
          try { await el.setSinkId(sinkId); applied++; } catch (e) { failed++; }
        }
        out.ok = failed === 0;
        out.reason = failed ? 'setsinkid-failed' : 'ok';
        out.applied = applied;
        return out;
      } catch (e) { out.reason = 'error:' + (e && e.name); return out; }
    }

    // ---- hooks ----
    HTMLMediaElement.prototype.play = function () {
      consider(this);
      return origPlay.apply(this, arguments);
    };
    if (origSetKeys) {
      HTMLMediaElement.prototype.setMediaKeys = function (keys) {
        if (keys) { try { this.__lyraDrm = true; } catch (e) {} }
        return origSetKeys.apply(this, arguments);
      };
    }
    // Not loadstart / loadedmetadata: for EME media the keys are set only after those, and a media element
    // source can never be undone.
    for (const type of ['play', 'playing']) {
      document.addEventListener(type, (ev) => { if (ev.target instanceof HTMLMediaElement) consider(ev.target); }, true);
    }
    document.addEventListener('encrypted', (ev) => { try { ev.target.__lyraDrm = true; } catch (e) {} }, true);
    const all = () => {
      try { return window.__lyraAllMedia ? window.__lyraAllMedia() : Array.from(document.querySelectorAll('audio, video')); }
      catch (e) { return []; }
    };
    setInterval(() => {
      for (const el of all()) if (!known.has(el) && !el.paused) consider(el);
      resume();
      checkSilence();
      publish();
    }, 200);

    // ExecuteScript does not wait for promises: start the route, read `routeResult` afterwards.
    let routeResult = { pending: false, ok: false, reason: 'none' };
    window.__lyraTap = {
      routeStart: (label) => { routeResult = { pending: true, ok: false, reason: 'pending' }; route(label).then(r => { routeResult = r; }); return routeResult; },
      routeResult: () => routeResult,
      state: () => ({
        graph: graph, ctxState: ctx ? ctx.state : null, rate: ctx ? ctx.sampleRate : 0, blocks: blocks, attached: !!hdr,
        recs: recs.map(r => ({ kind: r.kind, why: r.why, drm: !!(r.ref.deref() && (r.ref.deref().mediaKeys || r.ref.deref().__lyraDrm)) })),
        tapOff: tapOff, sinkLabel: sinkLabel, sinkId: sinkId
      })
    };
    })();
    """#
}
