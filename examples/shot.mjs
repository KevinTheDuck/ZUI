// Screenshots a page through Chromium's DevTools protocol, for pages scrolled before capture,
// which headless --screenshot misplaces, and with the mouse moved or pressed first.
// Usage: node shot.mjs <url> <w,h> <scale> <out.png> ["move:x,y down:x,y up:x,y wait:ms"]
import { spawn } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const [url, size, scale, out, mouse = ''] = process.argv.slice(2);
const [width, height] = size.split(',').map(Number);
const profile = mkdtempSync(join(tmpdir(), 'shot-'));
const browser = spawn('chromium', [
  '--headless', '--disable-gpu', '--remote-debugging-port=0', `--user-data-dir=${profile}`,
  `--window-size=${width},${height}`, `--force-device-scale-factor=${scale}`, 'about:blank',
], { stdio: 'ignore' });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

try {
  const portFile = join(profile, 'DevToolsActivePort');
  for (let i = 0; !existsSync(portFile) || !readFileSync(portFile, 'utf8').includes('\n'); i++) {
    if (i > 200) throw new Error('chromium did not start');
    await sleep(50);
  }
  const port = readFileSync(portFile, 'utf8').split('\n')[0];
  const targets = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json();
  const ws = new WebSocket(targets.find((t) => t.type === 'page').webSocketDebuggerUrl);
  await new Promise((r, e) => { ws.onopen = r; ws.onerror = e; });
  let id = 0;
  const waiting = new Map();
  const events = [];
  ws.onmessage = (m) => {
    const msg = JSON.parse(m.data);
    if (msg.id && waiting.has(msg.id)) {
      const { resolve, reject } = waiting.get(msg.id);
      waiting.delete(msg.id);
      if (msg.error) reject(new Error(msg.error.message)); else resolve(msg.result);
    } else if (msg.method) events.push(msg.method);
  };
  const send = (method, params = {}) => new Promise((resolve, reject) => {
    waiting.set(++id, { resolve, reject });
    ws.send(JSON.stringify({ id, method, params }));
  });

  await send('Page.enable');
  await send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: +scale, mobile: false });
  await send('Page.navigate', { url });
  for (let i = 0; !events.includes('Page.loadEventFired'); i++) {
    if (i > 200) throw new Error('page did not load');
    await sleep(25);
  }
  await send('Runtime.evaluate', {
    expression: 'document.fonts.ready.then(() => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))))',
    awaitPromise: true,
  });
  const types = { move: 'mouseMoved', down: 'mousePressed', up: 'mouseReleased' };
  for (const step of mouse.split(' ').filter(Boolean)) {
    const [kind, at] = step.split(':');
    if (kind === 'wait') { await sleep(+at); continue; }
    const [x, y] = at.split(',').map(Number);
    const pressed = kind === 'move' ? 'none' : 'left';
    await send('Input.dispatchMouseEvent', { type: types[kind], x, y, button: pressed, buttons: kind === 'down' ? 1 : 0, clickCount: kind === 'move' ? 0 : 1 });
  }
  await send('Runtime.evaluate', {
    expression: 'new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)))',
    awaitPromise: true,
  });
  const shot = await send('Page.captureScreenshot', { format: 'png' });
  writeFileSync(out, Buffer.from(shot.data, 'base64'));
  ws.close();
} finally {
  browser.kill();
  await sleep(100);
  rmSync(profile, { recursive: true, force: true });
}
