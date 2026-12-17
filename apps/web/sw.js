// Tally Web Client Service Worker
// Caches static UI assets & the lazy-loaded WASM core for instant reopen + desktop PWA installability.

const CACHE_NAME = "tally-web-v1.0.0";
const PRECACHE_URLS = [
  "./",
  "./index.html",
  "./popup.html",
  "./styles.css",
  "./i18n.js",
  "./keymap.js",
  "./media.js",
  "./stun.js",
  "./transport.js",
  "./app.js",
  "./manifest.webmanifest",
  "./assets/favicon.png",
  "./assets/icon-192.png",
  "./assets/tally.png",
  "./assets/tally-maskable.png",
];

self.addEventListener("install", (event) => {
  event.waitUntil(
    caches.open(CACHE_NAME).then((cache) => cache.addAll(PRECACHE_URLS).catch(() => {}))
  );
});

self.addEventListener("message", (event) => {
  if (event.data && event.data.type === "SKIP_WAITING") {
    self.skipWaiting();
  }
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    caches
      .keys()
      .then((keys) =>
        Promise.all(
          keys
            .filter((k) => k.startsWith("tally-web-") && k !== CACHE_NAME)
            .map((k) => caches.delete(k))
        )
      )
      .then(() => self.clients.claim())
  );
});

self.addEventListener("fetch", (event) => {
  const req = event.request;
  if (req.method !== "GET") return;

  const url = new URL(req.url);
  if (url.origin !== self.location.origin) return;
  // Never intercept coord API requests
  if (url.pathname.startsWith("/v1/") || url.pathname === "/health") return;

  // Network-first for HTML navigations so updated ?v= asset manifests apply on first reload
  if (req.mode === "navigate" || url.pathname === "/" || url.pathname === "/web/" || url.pathname.endsWith(".html")) {
    event.respondWith(
      caches.open(CACHE_NAME).then(async (cache) => {
        try {
          const fresh = await fetch(req);
          if (fresh && fresh.ok) {
            cache.put(req, fresh.clone());
          }
          return fresh;
        } catch {
          return (await cache.match(req)) || Response.error();
        }
      })
    );
    return;
  }

  // Cache-first for versioned WASM binary; stale-while-revalidate for other versioned JS/CSS assets
  if (url.pathname.endsWith(".wasm")) {
    event.respondWith(
      caches.open(CACHE_NAME).then(async (cache) => {
        const cached = await cache.match(req);
        if (cached) return cached;
        const fresh = await fetch(req);
        if (fresh.ok) cache.put(req, fresh.clone());
        return fresh;
      })
    );
    return;
  }

  if (url.pathname.startsWith("/web/")) {
    event.respondWith(
      caches.open(CACHE_NAME).then(async (cache) => {
        const cached = await cache.match(req);
        const fetchPromise = fetch(req)
          .then((resp) => {
            if (resp && resp.ok) {
              cache.put(req, resp.clone());
            }
            return resp;
          })
          .catch(() => cached);
        return cached || fetchPromise;
      })
    );
  }
});
