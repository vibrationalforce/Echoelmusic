/**
 * Echoelmusic Service Worker
 * Enables offline functionality and caching for PWA
 *
 * It sends nothing to other servers: no push, no background sync. A version check is never
 * cached, and a page is cached under its path alone: the cache holds its latest copy, no history.
 */

const CACHE_NAME = 'echoelmusic-v10.39.10';
const STATIC_ASSETS = [
  '/',
  '/index.html',
  '/404.html',
  '/shared.css',
  '/shared.js',
  '/favicon.svg',
  '/app-icon.svg',
  '/manifest.json',
  '/favicon-192.png',
  '/favicon-512.png',
  '/shop.html',
  '/install.js',
  '/echoelai/',
  '/echoelai/index.html',
  '/echoelai/studio.html',
  '/echoelai/wav-loop.html',
  '/echoelai/rehearsal.html',
  '/live/',
  '/fonts/atkinson-regular.woff2',
  '/fonts/atkinson-bold.woff2',
  '/fonts/atkinson-italic.woff2',
  '/privacy.html',
  '/terms.html',
  '/impressum.html',
  '/features.html',
  '/features.js',
  '/artist.html',
  '/site-menu.css',
  '/studio.css',
  '/beta.html',
  '/faq.html',
  '/support.html',
  '/health.html',
  '/security.html',
  '/accessibility.html',
  '/one-clock.html',
  '/roadmap.html',
  '/press.html',
  '/claims.html',
  '/overview.html',
  '/integrations.html'
];

const MAX_CACHE_ITEMS = 70;
async function trimCache(cacheName, maxItems) {
  const cache = await caches.open(cacheName);
  const keys = await cache.keys();
  if (keys.length > maxItems) {
    const others = keys.filter(k => !STATIC_ASSETS.includes(new URL(k.url).pathname));
    await Promise.all(others.slice(0, keys.length - maxItems).map(k => cache.delete(k)));
  }
}

// Install: Cache static assets
self.addEventListener('install', (event) => {
  event.waitUntil(
    caches.open(CACHE_NAME).then((cache) => {
      console.log('[SW] Caching static assets');
      return cache.addAll(STATIC_ASSETS);
    })
  );
  self.skipWaiting();
});

// Only retire older versions of this site. Never interrupt an active page.
self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys().then((keys) => {
      return Promise.all(
        keys
          .filter((key) => key.startsWith('echoelmusic-v') && key !== CACHE_NAME)
          .map((key) => {
            console.log('[SW] Removing old cache:', key);
            return caches.delete(key);
          })
      );
    }).then(() => {
      // Drop entries stored under a query (earlier version checks with their time) and the
      // version file an earlier worker precached: a version check is never answered from here.
      return caches.open(CACHE_NAME).then((cache) =>
        cache.keys().then((reqs) => Promise.all(
          reqs.filter((r) => {
            const u = new URL(r.url);
            return u.search !== '' || u.pathname === '/version.json';
          }).map((r) => cache.delete(r))
        ))
      );
    }).then(() => {
      // Re-cache fresh copies of all static assets (network fetch, bypass old cache)
      return caches.open(CACHE_NAME).then((cache) => {
        return Promise.all(
          STATIC_ASSETS.map((url) =>
            fetch(url, { cache: 'no-store' })
              .then((response) => {
                if (response.ok) return cache.put(url, response);
              })
              .catch(() => {}) // Offline: skip, install already cached these
          )
        );
      });
    }).then(() => {
      return trimCache(CACHE_NAME, MAX_CACHE_ITEMS);
    })
  );
  self.clients.claim();
});

function fetchBypassCache(request, timeout = 5000) {
  // Create a no-cache request to bypass browser HTTP cache AND CDN edge cache
  // A navigation cannot be rebuilt with mode 'navigate' (the Request constructor throws),
  // so a page load is fetched as a same-origin request. Its redirects stay manual: the
  // browser then follows a redirect itself, also one to another site.
  const isNavigation = request.mode === 'navigate';
  const noCacheRequest = new Request(request.url, {
    method: request.method,
    headers: request.headers,
    mode: isNavigation ? 'same-origin' : request.mode,
    credentials: request.credentials,
    redirect: isNavigation ? 'manual' : request.redirect,
    cache: 'no-store'
  });
  return Promise.race([
    fetch(noCacheRequest),
    new Promise((_, reject) => setTimeout(() => reject(new Error('Network timeout')), timeout))
  ]);
}

function fetchWithTimeout(request, timeout = 5000) {
  return Promise.race([
    fetch(request),
    new Promise((_, reject) => setTimeout(() => reject(new Error('Network timeout')), timeout))
  ]);
}

// Fetch: Network-first with cache fallback
self.addEventListener('fetch', (event) => {
  // Skip non-GET requests
  if (event.request.method !== 'GET') return;

  // Skip cross-origin requests
  if (new URL(event.request.url).origin !== self.location.origin) return;

  const url = new URL(event.request.url);

  // Cache-first for immutable assets (fonts, images)
  if (url.pathname.startsWith('/fonts/') || url.pathname.endsWith('.svg') || url.pathname.endsWith('.png')) {
    event.respondWith(
      caches.match(event.request).then((cached) => {
        if (cached) return cached;
        return fetch(event.request).then((response) => {
          if (response.status === 200) {
            const clone = response.clone();
            caches.open(CACHE_NAME).then((cache) => cache.put(event.request, clone));
          }
          return response;
        });
      })
    );
    return;
  }

  // HTML + version.json: Network-first with cache:no-store (bypasses CDN)
  const isHTML = event.request.mode === 'navigate' || url.pathname.endsWith('.html') || url.pathname === '/';
  const isVersionCheck = url.pathname === '/version.json';

  if (isVersionCheck) {
    event.respondWith(
      fetchBypassCache(event.request)
    );
    return;
  }

  if (isHTML) {
    // One entry per page, keyed by its path without query, so the cache holds a page's
    // latest copy and nothing about when it was opened.
    const key = url.origin + url.pathname;
    event.respondWith(
      fetchBypassCache(event.request)
        .then((response) => {
          if (response.redirected) return Response.redirect(response.url, 302);
          if (response.status === 200) {
            const clone = response.clone();
            caches.open(CACHE_NAME).then((cache) => cache.put(key, clone));
          }
          return response;
        })
        .catch(() => {
          // Kept copy first; without one, a slow network still gets its answer, and only a
          // failed network shows the not-found page.
          return caches.match(key).then((cached) => cached ||
            fetch(event.request).catch(() => caches.match('/404.html')));
        })
    );
    return;
  }

  // Static files are precached under their paths. A versioned link must work offline too.
  if (url.pathname.endsWith('.css') || url.pathname.endsWith('.js')) {
    const key = STATIC_ASSETS.includes(url.pathname) ? url.pathname : event.request;
    event.respondWith((async () => {
      const cache = await caches.open(CACHE_NAME);
      try {
        const response = await fetchBypassCache(event.request);
        if (response.ok) await cache.put(key, response.clone()).catch(() => {});
        return response;
      } catch {
        return (await cache.match(key)) || Response.error();
      }
    })());
    return;
  }

  // Everything else: Network-first with cache fallback
  event.respondWith(
    fetchWithTimeout(event.request)
      .then((response) => {
        if (response.status === 200) {
          const clone = response.clone();
          caches.open(CACHE_NAME).then((cache) => cache.put(event.request, clone));
        }
        return response;
      })
      .catch(() => {
        return caches.match(event.request).then((cached) => {
          if (cached) return cached;
          if (event.request.mode === 'navigate') return caches.match('/404.html');
        });
      })
  );
});

// Message handler: a page may ask a waiting worker to take over
self.addEventListener('message', (event) => {
  if (event.data && event.data.type === 'SKIP_WAITING') {
    self.skipWaiting();
  }

});

console.log('[SW] Echoelmusic Service Worker loaded');
