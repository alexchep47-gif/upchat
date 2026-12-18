// Real-browser check of the web app (PWA) built in build/web:
// installable, opens, then opens again with the network cut off.
//   node tool/pwa_check.mjs [screenshot-dir]
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const { chromium } = require('playwright');
const root = path.resolve('build/web');
const shots = process.argv[2];
const types = { '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript', '.json': 'application/json',
  '.wasm': 'application/wasm', '.png': 'image/png', '.otf': 'font/otf', '.ttf': 'font/ttf', '.bin': 'application/octet-stream' };

const server = http.createServer((req, res) => {
  let p = decodeURIComponent(new URL(req.url, 'http://x').pathname);
  if (p.endsWith('/')) p += 'index.html';
  const file = path.join(root, p);
  if (!file.startsWith(root) || !fs.existsSync(file)) { res.writeHead(404); res.end(); return; }
  res.writeHead(200, { 'content-type': types[path.extname(file)] || 'application/octet-stream' });
  fs.createReadStream(file).pipe(res);
});
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const url = `http://127.0.0.1:${server.address().port}/`;

const fail = (m) => { console.error(`::error::${m}`); process.exitCode = 1; };
const browser = await chromium.launch();
const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2 });
// Map tiles come from the internet; they are not part of the app.
await ctx.route(/tile\.openstreetmap\.org/, (r) => r.abort());
const page = await ctx.newPage();
const errors = [];
page.on('pageerror', (e) => errors.push(e.message));

await page.goto(url);
await page.waitForFunction(() => navigator.serviceWorker.controller !== null, null, { timeout: 60000 });
await page.waitForSelector('#splash', { state: 'detached', timeout: 60000 });
await page.waitForTimeout(6000); // the page hands its graphics engine files to the worker
const cdp = await ctx.newCDPSession(page);
const { installabilityErrors } = await cdp.send('Page.getInstallabilityErrors');
if (installabilityErrors.length) fail(`not installable: ${JSON.stringify(installabilityErrors)}`);
const { errors: manifestErrors } = await cdp.send('Page.getAppManifest');
if (manifestErrors.length) fail(`manifest: ${JSON.stringify(manifestErrors)}`);
console.log('installable: yes');
if (shots) await page.screenshot({ path: path.join(shots, 'pwa-online.png') });

await ctx.setOffline(true);
await page.reload();
try {
  await page.waitForSelector('#splash', { state: 'detached', timeout: 60000 });
  console.log('offline start: yes');
} catch (_) {
  fail('the app does not start offline');
}
await page.waitForTimeout(1500);
if (shots) await page.screenshot({ path: path.join(shots, 'pwa-offline.png') });
if (errors.length) fail(`page errors: ${errors.join(' | ')}`);
await browser.close();
server.close();
