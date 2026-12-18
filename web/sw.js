// UpChat service worker: the app opens with no network at all, which is
// the whole point of a mesh messenger. Files are served from the cache
// first; the page and version.json are checked online first so a new
// release is seen as soon as the phone has a connection.
'use strict';

const VERSION = '__UPCHAT_VERSION__';
const CORE = __UPCHAT_CORE__;
const CACHE = `upchat-${VERSION}`;

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches.open(CACHE).then((cache) => cache.addAll(CORE.map((f) => new Request(f, { cache: 'reload' })))),
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    (async () => {
      for (const key of await caches.keys()) {
        if (key.startsWith('upchat-') && key !== CACHE) await caches.delete(key);
      }
      await self.clients.claim();
    })(),
  );
});

self.addEventListener('message', (event) => {
  const data = event.data || {};
  if (data.type === 'activate') self.skipWaiting();
  // The page lists the files it loaded before this worker was in control
  // (the graphics engine picked for this browser), so they work offline too.
  if (data.type === 'keep' && Array.isArray(data.urls)) {
    event.waitUntil(
      caches.open(CACHE).then(async (cache) => {
        for (const url of data.urls) {
          if (new URL(url).origin !== self.location.origin) continue;
          if (await cache.match(url, { ignoreSearch: true })) continue;
          try {
            await cache.add(new Request(url, { cache: 'reload' }));
          } catch (_) {}
        }
      }),
    );
  }
});

self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  if (url.origin !== self.location.origin) return;

  const online = req.mode === 'navigate' || url.pathname.endsWith('/version.json');
  if (online) {
    // Every page of the app is the app itself ('./'), whatever its query;
    // another page (twin.html) is kept under its own name.
    const appPage = /\/(index\.html)?$/.test(url.pathname);
    const key = req.mode === 'navigate' && appPage ? './' : req;
    event.respondWith(
      fetch(req)
        .then((res) => {
          if (res.ok) caches.open(CACHE).then((c) => c.put(key, res.clone()));
          return res;
        })
        .catch(async () => (await caches.match(key, { ignoreSearch: true })) || Response.error()),
    );
    return;
  }

  event.respondWith(
    caches.match(req, { ignoreSearch: true }).then(
      (hit) =>
        hit ||
        fetch(req).then((res) => {
          if (res.ok && res.type === 'basic') caches.open(CACHE).then((c) => c.put(req, res.clone()));
          return res;
        }),
    ),
  );
});
