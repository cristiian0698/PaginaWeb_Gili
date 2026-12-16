const cacheName = 'paginaweb-gili-v3';
const assets = ['./index.html','./app.webmanifest','./g192.png','./g512.png'];
self.addEventListener('install', event => {
  event.waitUntil(caches.open(cacheName).then(cache => cache.addAll(assets.map(path => new Request(new URL(path, self.registration.scope), {cache:'reload'})))).then(() => self.skipWaiting()));
});
self.addEventListener('activate', event => {
  event.waitUntil(self.clients.claim().then(() => caches.delete('paginaweb-gili-v2')));
});
self.addEventListener('fetch', event => {
  const request = event.request;
  if (request.method !== 'GET') return;
  const url = new URL(request.url);
  const asset = ['./', ...assets].find(path => new URL(path, self.registration.scope).href === url.origin + url.pathname);
  if (!asset) return;
  const key = asset === './' ? './index.html' : asset;
  event.respondWith((async () => {
    const cache = await caches.open(cacheName);
    try {
      const response = await fetch(request, {cache:'no-cache'});
      if (response.ok && !response.redirected) await cache.put(key, response.clone());
      return response;
    } catch (error) {
      return (await cache.match(key)) || Response.error();
    }
  })());
});
