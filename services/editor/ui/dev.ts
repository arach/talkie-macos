/** Local UI iteration against the running TalkieAgent, without repackaging it. */
import { watch } from 'node:fs';
import { resolve, sep } from 'node:path';

const host = '127.0.0.1';
const port = Number(process.env.TALKIE_UI_PORT ?? 43129);
const upstream = new URL(process.env.TALKIE_EDITOR_URL ?? 'http://127.0.0.1:43128');
if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error('Invalid TALKIE_UI_PORT');
if (upstream.protocol !== 'http:' || !['127.0.0.1', 'localhost'].includes(upstream.hostname)) {
  throw new Error('TALKIE_EDITOR_URL must be a local HTTP editor service');
}
const origin = `http://${host}:${port}`;
const directory = import.meta.dir;
const dist = resolve(directory, 'dist');
let assetVersion = Date.now();
let building = false;
let queued = false;
async function build() {
  if (building) { queued = true; return; }
  building = true;
  do {
    queued = false;
    const code = await Bun.spawn(['bun', 'run', 'build'], { cwd: directory, stdout: 'inherit', stderr: 'inherit' }).exited;
    if (code === 0) assetVersion = Date.now();
    console.info(code === 0 ? 'UI ready. Refresh the browser.' : 'UI build failed; inspect the errors above.');
  } while (queued);
  building = false;
}
await build();

Bun.serve({ hostname: host, port, async fetch(request) {
  const url = new URL(request.url);
  if (url.origin !== origin) return new Response('Invalid host', { status: 403 });
  const callerOrigin = request.headers.get('origin');
  if (callerOrigin && callerOrigin !== origin) return new Response('Invalid origin', { status: 403 });
  if (url.pathname.startsWith('/api/')) {
    // Preserve the caller's authorization. This proxy never reads or supplies a token.
    const headers = new Headers(request.headers);
    headers.delete('host');
    if (callerOrigin) headers.set('origin', upstream.origin);
    const destination = new URL(upstream);
    destination.pathname = url.pathname;
    destination.search = url.search;
    try {
      return await fetch(new Request(destination, {
        method: request.method, headers,
        body: ['GET', 'HEAD'].includes(request.method) ? undefined : await request.arrayBuffer(),
        redirect: 'manual',
      }));
    } catch { return new Response('Start TalkieAgent to connect to its editor service.', { status: 502 }); }
  }
  if (!['GET', 'HEAD'].includes(request.method)) return new Response('Method not allowed', { status: 405 });
  if (url.pathname === '/') {
    const html = (await Bun.file(resolve(dist, 'index.html')).text()).replace(/(href|src)="\//g, `$1="/__preview/${assetVersion}/`);
    return new Response(html, { headers: { 'Content-Type': 'text/html', 'Cache-Control': 'no-store' } });
  }
  let path: string;
  try { path = decodeURIComponent(url.pathname).replace(/^\/__preview\/\d+\//, '/'); } catch { return new Response('Invalid path', { status: 400 }); }
  const filePath = path === '/style.css' ? resolve(directory, 'style.css') : resolve(dist, `.${path === '/' ? '/index.html' : path}`);
  if (path !== '/style.css' && !filePath.startsWith(dist + sep)) return new Response('Not found', { status: 404 });
  const file = Bun.file(filePath);
  if (!await file.exists()) return new Response('Not found', { status: 404 });
  return new Response(file, { headers: { 'Cache-Control': 'no-store' } });
} });
let timer: ReturnType<typeof setTimeout>;
watch(directory, (_event, name) => {
  if (!name || name === 'dev.ts' || name === 'runtime-models.json' || !/\.(ts|html)$/.test(name)) return;
  clearTimeout(timer);
  timer = setTimeout(() => void build(), 150);
});
console.info(`Talkie UI preview: ${origin} — CSS is live; TypeScript rebuilds on save. Refresh to see changes.`);
