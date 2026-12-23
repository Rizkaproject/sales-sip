// Service worker sederhana supaya web bisa dipasang sebagai aplikasi.
// Halaman selalu diambil dari internet dulu (data tidak pernah basi);
// salinan hanya dipakai kalau HP sedang tidak ada sinyal.
// Data Supabase / Accurate (domain lain) tidak pernah disimpan di sini.
const CACHE = 'sip-v2';
const SHELL = ['./', 'index.html', 'manifest.webmanifest', 'logo.webp', 'icon-192.png', 'icon-512.png', 'favicon.png'];

self.addEventListener('install', e => {
  e.waitUntil(caches.open(CACHE).then(c => c.addAll(SHELL)).then(() => self.skipWaiting()));
});

self.addEventListener('activate', e => {
  e.waitUntil(caches.keys()
    .then(ks => Promise.all(ks.filter(k => k !== CACHE).map(k => caches.delete(k))))
    .then(() => self.clients.claim()));
});

self.addEventListener('fetch', e => {
  const req = e.request;
  if (req.method !== 'GET' || new URL(req.url).origin !== location.origin) return;
  e.respondWith(
    fetch(req).then(res => {
      if (res.ok && !new URL(req.url).search) {
        const copy = res.clone();
        caches.open(CACHE).then(c => c.put(req, copy));
      }
      return res;
    }).catch(() => caches.match(req).then(r => r || (req.mode === 'navigate' ? caches.match('./') : Response.error())))
  );
});

// Notifikasi pencapaian sore (dikirim edge function daily-push jam 17.00 WIB)
self.addEventListener('push', e => {
  let d = {};
  try { d = e.data ? e.data.json() : {}; } catch (_) { d = { body: e.data && e.data.text() }; }
  e.waitUntil(self.registration.showNotification(d.title || 'Pencapaian hari ini', {
    body: d.body || '', icon: 'icon-192.png', badge: 'icon-192.png',
    tag: d.tag || 'pencapaian', renotify: true, data: { url: d.url || './?v=capai' }
  }));
});

// Ketuk notifikasi → buka halaman yang dituju (Pencapaian, atau pesanan yang tertahan)
self.addEventListener('notificationclick', e => {
  e.notification.close();
  const url = new URL(e.notification.data && e.notification.data.url || './?v=capai', self.registration.scope).href;
  e.waitUntil(self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then(ws => {
    const w = ws.find(x => x.url.startsWith(self.registration.scope));
    const id = new URL(url).searchParams.get('pesanan');
    if (w) { w.postMessage(id ? { go: 'pesanan', id: +id } : { go: 'capai' }); return w.focus(); }
    return self.clients.openWindow(url);
  }));
});
