// Rooster voice DSP worker.
//
// Runs rust/audio_dsp (audio_dsp.wasm) for the AudioWorklet in
// audio_dsp.worklet.js, off the audio rendering thread. DeepFilterNet, the
// noise suppressor, takes about 4 ms of every 10 ms block in wasm on a 2017
// laptop, and a worklet has 2.67 ms per 128-sample quantum: run there, one
// quantum in four would miss its deadline. The worklet sends each 10 ms
// block here and plays what comes back a block later.
//
// From the page (audio_dsp.js):
//   {type: "init", wasm, params, port}  instantiate, create the DSP (which
//                                       builds the model, about half a
//                                       second), then serve the worklet's
//                                       blocks arriving on port
//   {type: "probe", wasm}               check the wasm and answer
//   {type: "params", params}
// To the page: {type: "ready"}, {type: "report", report},
// {type: "error", message}, {type: "probe", ok, reason},
// {type: "deepFilterOff", averageMs, benchSeconds}, {type: "deepFilterOn"}.
//
// On port, from the worklet: {buf, far}, buf an ArrayBuffer of 2 * BLOCK
// floats (the microphone, then the far end), far whether the far end was
// connected. Answered with {buf}, the same buffer, its microphone half
// processed. To the worklet once the DSP runs: {type: "ready"}.

// Mirrors rust/audio_dsp/src/ffi.rs, like audio_dsp.js does.
const ABI_VERSION = 4;
const PARAMS_SIZE = 28;
const REPORT_SIZE = 32;
const BLOCK = 480;
const I16_SCALE = 32768;
const REPORT_EVERY_BLOCKS = 10; // 100 ms
// DeepFilterNet gives way to RNNoise for a while when most blocks in a 1 s
// window take longer than this (RNNoise takes a tenth of it). A block has
// 10 ms before the next one arrives; the worklet plays late blocks late, so
// a slow one costs a little delay, but a worker that stays slow falls
// further behind. Matches native dfn::CostMeter: sits out 5 s, doubling up
// to 30 s, and comes back automatically (or right away when toggled off/on).
const BUDGET_MS = 8;
const COST_WINDOW_BLOCKS = 100;
// Blocks timed before the guard starts judging: the first ones compile and
// allocate.
const SETTLE_BLOCKS = 100;
const BENCH_BLOCKS = 500;
const BENCH_BLOCKS_MAX = 3000;
const BENCH_FORGIVEN_WINDOWS = 15;

// Every export this worker calls. tools/voice_dsp/check_contracts.py keeps
// the list in step with the calls below and with ffi.rs.
const EXPORTS = [
  "rooster_dsp_abi_version",
  "rooster_dsp_params_size",
  "rooster_dsp_report_size",
  "rooster_dsp_create",
  "rooster_dsp_set_params",
  "rooster_dsp_get_report",
  "rooster_dsp_process_block",
  "rooster_dsp_feed_render",
  "rooster_dsp_disable_deep_filter",
  "rooster_dsp_enable_deep_filter",
  "rooster_dsp_alloc_f32",
  "rooster_dsp_params_alloc",
  "rooster_dsp_report_alloc",
];

// Why these exports cannot run the DSP, or null.
function incompatible(ex) {
  for (const name of EXPORTS) {
    if (typeof ex[name] !== "function") return "audio_dsp.wasm has no " + name;
  }
  const abi = ex.rooster_dsp_abi_version();
  if (abi !== ABI_VERSION) return "audio_dsp.wasm is ABI " + abi + ", expected " + ABI_VERSION;
  if (ex.rooster_dsp_params_size() !== PARAMS_SIZE || ex.rooster_dsp_report_size() !== REPORT_SIZE) {
    return "audio_dsp.wasm struct sizes do not match";
  }
  return null;
}

let ex = null;
let handle = 0;
let micPtr = 0;
let farPtr = 0;
let paramsPtr = 0;
let reportPtr = 0;
let params = {};
let blocks = 0;
let deepFilterOn = true;
let windowBlocks = 0;
let windowSumMs = 0;
let slowBlocks = 0;
let benchBlocks = 0;
let nextBenchBlocks = BENCH_BLOCKS;
let goodWindows = 0;
let wasSuppressing = false;

function resetCostGuard() {
  windowBlocks = 0;
  windowSumMs = 0;
  slowBlocks = 0;
  benchBlocks = 0;
  nextBenchBlocks = BENCH_BLOCKS;
  goodWindows = 0;
  if (!deepFilterOn) {
    deepFilterOn = true;
    if (ex && handle) {
      ex.rooster_dsp_enable_deep_filter(handle);
    }
    self.postMessage({ type: "deepFilterOn" });
  }
}

function fail(message) {
  self.postMessage({ type: "error", message: String(message) });
}

function num(v, fallback) {
  return typeof v === "number" && isFinite(v) ? v : fallback;
}

function applyParams() {
  if (!ex) return;
  const p = params;
  const view = new DataView(ex.memory.buffer, paramsPtr, PARAMS_SIZE);
  view.setUint8(0, p.noiseSuppression ? 1 : 0);
  view.setUint8(1, p.gateMode | 0);
  view.setUint8(2, p.farEndDucking ? 1 : 0);
  // Only WebRTC playout is visible to a browser, so this acts on the remote
  // participants coming back out of the speakers, not on anything else
  // playing on the machine.
  view.setUint8(3, p.speakerBleed ? 1 : 0);
  view.setFloat32(4, I16_SCALE, true);
  view.setFloat32(8, num(p.gateThresholdDb, -50), true);
  view.setFloat32(12, num(p.gateFloorDb, -40), true);
  view.setFloat32(16, num(p.duckDepthDb, -20), true);
  view.setFloat32(20, num(p.duckFarThresholdDb, -45), true);
  view.setUint32(24, p.keepVocalSounds ? 1 : 0, true);
  ex.rooster_dsp_set_params(handle, paramsPtr);
}

function postReport() {
  ex.rooster_dsp_get_report(handle, reportPtr);
  const v = new DataView(ex.memory.buffer, reportPtr, REPORT_SIZE);
  self.postMessage({
    type: "report",
    report: {
      levelDb: v.getFloat32(0, true),
      vad: v.getFloat32(4, true),
      farLevelDb: v.getFloat32(8, true),
      gainDb: v.getFloat32(12, true),
      sampleRate: v.getInt32(16, true),
      frames: v.getUint32(20, true),
      flags: v.getUint32(24, true),
      gateThresholdDb: v.getFloat32(28, true),
    },
  });
}

// A DSP that throws (a wasm trap) must not take the microphone with it:
// the block goes back as it came, the frame counter stops, and the app's
// microphone watch sees that and builds a new graph. Told at most once
// every ERROR_EVERY_MS: a trap on every block is a hundred a second.
const ERROR_EVERY_MS = 5000;
let lastErrorAt = -Infinity;

// One block from the worklet: processed in place and sent back.
function processBlock(port, msg) {
  const buf = msg.buf;
  if (!ex || !(buf instanceof ArrayBuffer)) return;
  const block = new Float32Array(buf);
  let took;
  try {
    if (msg.far) {
      new Float32Array(ex.memory.buffer, farPtr, BLOCK).set(block.subarray(BLOCK));
      ex.rooster_dsp_feed_render(handle, farPtr, BLOCK);
    }
    new Float32Array(ex.memory.buffer, micPtr, BLOCK).set(block.subarray(0, BLOCK));
    const started = performance.now();
    ex.rooster_dsp_process_block(handle, micPtr, BLOCK);
    took = performance.now() - started;
    // memory.buffer is replaced when the module grows its memory.
    block.set(new Float32Array(ex.memory.buffer, micPtr, BLOCK));
  } catch (err) {
    port.postMessage({ buf }, [buf]);
    const now = performance.now();
    if (now - lastErrorAt >= ERROR_EVERY_MS) {
      lastErrorAt = now;
      self.postMessage({ type: "error", message: "processing a block: " + ((err && err.message) || err) });
    }
    return;
  }
  port.postMessage({ buf }, [buf]);

  blocks++;
  if (params.noiseSuppression) {
    if (!deepFilterOn) {
      benchBlocks = Math.max(0, benchBlocks - 1);
      if (benchBlocks === 0) {
        deepFilterOn = true;
        windowBlocks = 0;
        windowSumMs = 0;
        slowBlocks = 0;
        ex.rooster_dsp_enable_deep_filter(handle);
        self.postMessage({ type: "deepFilterOn" });
      }
    } else if (blocks > SETTLE_BLOCKS) {
      windowBlocks++;
      windowSumMs += took;
      if (took > BUDGET_MS) slowBlocks++;
      if (windowBlocks >= COST_WINDOW_BLOCKS) {
        const avg = windowSumMs / windowBlocks;
        const tooSlow = slowBlocks * 2 > windowBlocks;
        windowBlocks = 0;
        windowSumMs = 0;
        slowBlocks = 0;
        if (tooSlow) {
          benchBlocks = nextBenchBlocks;
          nextBenchBlocks = Math.min(nextBenchBlocks * 2, BENCH_BLOCKS_MAX);
          goodWindows = 0;
          deepFilterOn = false;
          ex.rooster_dsp_disable_deep_filter(handle);
          self.postMessage({
            type: "deepFilterOff",
            averageMs: avg,
            benchSeconds: benchBlocks / 100,
          });
        } else {
          goodWindows++;
          if (goodWindows >= BENCH_FORGIVEN_WINDOWS) {
            goodWindows = 0;
            nextBenchBlocks = Math.max(BENCH_BLOCKS, Math.floor(nextBenchBlocks / 2));
          }
        }
      }
    }
  }
  if (blocks % REPORT_EVERY_BLOCKS === 0) postReport();
}

async function instantiateWasm(wasm) {
  const result = await WebAssembly.instantiate(wasm, {});
  return result instanceof WebAssembly.Instance ? result : result.instance;
}

async function init(msg) {
  const instance = await instantiateWasm(msg.wasm);
  const exports = instance.exports;
  const why = incompatible(exports);
  if (why) throw new Error(why);
  params = msg.params || {};
  wasSuppressing = !!params.noiseSuppression;
  paramsPtr = exports.rooster_dsp_params_alloc();
  reportPtr = exports.rooster_dsp_report_alloc();
  micPtr = exports.rooster_dsp_alloc_f32(BLOCK);
  farPtr = exports.rooster_dsp_alloc_f32(BLOCK);
  // Builds DeepFilterNet's model: this is why it happens here and not on
  // the audio thread.
  handle = exports.rooster_dsp_create(0);
  ex = exports;
  applyParams();
  const port = msg.port;
  port.onmessage = (e) => processBlock(port, e.data || {});
  port.postMessage({ type: "ready" });
  self.postMessage({ type: "ready" });
}

self.onmessage = (e) => {
  const msg = e.data || {};
  if (msg.type === "init") {
    init(msg).catch((err) => fail((err && err.message) || err));
  } else if (msg.type === "probe") {
    instantiateWasm(msg.wasm)
      .then((instance) => {
        const why = incompatible(instance.exports);
        self.postMessage({ type: "probe", ok: !why, reason: why || "" });
      })
      .catch((err) => self.postMessage({ type: "probe", ok: false, reason: String((err && err.message) || err) }));
  } else if (msg.type === "params") {
    params = msg.params || {};
    const nowSuppressing = !!params.noiseSuppression;
    if (nowSuppressing && !wasSuppressing) {
      resetCostGuard();
    }
    wasSuppressing = nowSuppressing;
    applyParams();
  }
};
