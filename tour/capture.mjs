// capture.mjs —— 用 Edge 无头 + CDP 逐帧抓图（零依赖，Node 22 自带 fetch / WebSocket）
// 用法:
//   node capture.mjs --still 1.2,5.5,12 --out build/stills
//   node capture.mjs --all --fps 60 --out build/promo-frames
import { spawn } from "node:child_process";
import fs from "node:fs";
import path from "node:path";

const argv = process.argv.slice(2);
const opt = (name, def) => {
  const i = argv.indexOf("--" + name);
  return i >= 0 ? argv[i + 1] : def;
};
const flag = (name) => argv.includes("--" + name);

const EDGE = "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge";
const PORT = parseInt(opt("port", "9333"), 10);
const W = 1920, H = 1080;
const fps = parseInt(opt("fps", "60"), 10);
const outDir = path.resolve(opt("out", "build/promo-frames"));
const pageUrl = "file://" + path.resolve(opt("page", "index.html")) + "?capture=1";
fs.mkdirSync(outDir, { recursive: true });

const profile = "/tmp/mg-promo-profile-" + PORT;
fs.rmSync(profile, { recursive: true, force: true });

const child = spawn(EDGE, [
  "--headless=new",
  `--remote-debugging-port=${PORT}`,
  `--user-data-dir=${profile}`,
  `--window-size=${W},${H}`,
  "--force-device-scale-factor=1",
  "--no-sandbox",
  "--disable-gpu",
  "--disable-dev-shm-usage",
  "--disable-extensions",
  "--hide-scrollbars",
  "--allow-file-access-from-files",
  "--no-first-run",
  "--no-default-browser-check",
  "--disable-background-timer-throttling",
  "--disable-backgrounding-occluded-windows",
  "--disable-renderer-backgrounding",
  "--disable-features=CalculateNativeWinOcclusion",
  "--font-render-hinting=none",
  "--force-color-profile=srgb",
  "--mute-audio",
  pageUrl,
], { stdio: ["ignore", "ignore", "ignore"] });

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function getWs() {
  for (let i = 0; i < 100; i++) {
    try {
      const r = await fetch(`http://127.0.0.1:${PORT}/json/list`);
      const list = await r.json();
      const page = list.find((t) => t.type === "page" && t.webSocketDebuggerUrl);
      if (page) return page.webSocketDebuggerUrl;
    } catch {}
    await sleep(200);
  }
  throw new Error("no devtools target");
}

const ws = new WebSocket(await getWs());
let id = 0;
const pending = new Map();
ws.onmessage = (ev) => {
  const msg = JSON.parse(ev.data);
  if (msg.id && pending.has(msg.id)) {
    const { resolve, reject } = pending.get(msg.id);
    pending.delete(msg.id);
    msg.error ? reject(new Error(JSON.stringify(msg.error))) : resolve(msg.result);
  }
};
await new Promise((r) => { ws.onopen = r; });
await sleep(350);

function send(method, params = {}) {
  const mid = ++id;
  return new Promise((resolve, reject) => {
    pending.set(mid, { resolve, reject });
    ws.send(JSON.stringify({ id: mid, method, params }));
  });
}

await send("Page.enable");
await send("Runtime.enable");
await send("Emulation.setDeviceMetricsOverride", {
  width: W, height: H, deviceScaleFactor: 1, mobile: false,
});
await send("Page.navigate", { url: pageUrl });
await sleep(1200);

// 等页面自报就绪
for (let i = 0; i < 60; i++) {
  const r = await send("Runtime.evaluate", {
    expression: "window.__ready ? window.__ready.then(()=>true).catch(()=>false) : false",
    awaitPromise: true, returnByValue: true,
  });
  if (r.result && r.result.value === true) break;
  await sleep(250);
}

async function grab(t, file) {
  await send("Runtime.evaluate", { expression: `window.__seek(${t})`, returnByValue: true });
  const { data } = await send("Page.captureScreenshot", {
    format: "jpeg", quality: 94, captureBeyondViewport: false, optimizeForSpeed: false,
  });
  fs.writeFileSync(file, Buffer.from(data, "base64"));
}

const t0 = Date.now();
if (flag("still")) {
  const times = opt("still", "1").split(",").map(Number);
  for (const t of times) {
    const f = path.join(outDir, `still_${t.toFixed(2)}.jpg`);
    await grab(t, f);
    console.log("still", t, f);
  }
} else if (flag("all")) {
  const dur = await send("Runtime.evaluate", { expression: "window.__duration", returnByValue: true });
  const D = dur.result.value;
  const total = Math.round(D * fps);
  console.log(`duration ${D}s  frames ${total} @${fps}fps`);
  for (let i = 0; i < total; i++) {
    await grab(i / fps, path.join(outDir, `f${String(i).padStart(5, "0")}.jpg`));
    if (i % 120 === 0) {
      const el = (Date.now() - t0) / 1000;
      console.log(`  ${i}/${total}  ${el.toFixed(0)}s  eta ${(el / (i + 1) * (total - i - 1)).toFixed(0)}s`);
    }
  }
}
console.log("done in", ((Date.now() - t0) / 1000).toFixed(1), "s");
ws.close();
child.kill("SIGTERM");
setTimeout(() => process.exit(0), 400);
