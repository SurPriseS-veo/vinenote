import { createReadStream } from 'node:fs';
import { stat } from 'node:fs/promises';
import { extname, join, resolve, sep } from 'node:path';
import { pipeline } from 'node:stream/promises';

const TYPES = {
  '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.mjs': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8', '.json': 'application/json; charset=utf-8', '.map': 'application/json; charset=utf-8',
  '.wasm': 'application/wasm', '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.webp': 'image/webp',
  '.svg': 'image/svg+xml', '.ico': 'image/x-icon', '.ttf': 'font/ttf', '.otf': 'font/otf', '.woff': 'font/woff',
  '.woff2': 'font/woff2', '.txt': 'text/plain; charset=utf-8',
};
// Points d'entrée à nom fixe : toujours redemandés, pour qu'une mise à jour soit prise à l'ouverture suivante.
const ENTRIES = new Set(['index.html', 'manifest.json', 'version.json', 'flutter_bootstrap.js', 'flutter_service_worker.js']);
// L'application ne charge que ses propres scripts ; les vignettes des articles viennent des serveurs d'images d'Amazon.
const AMAZON_IMAGES = 'https://*.media-amazon.com https://*.ssl-images-amazon.com https://*.images-amazon.com';
export const CONTENT_SECURITY_POLICY = [
  "default-src 'self'", "script-src 'self' 'wasm-unsafe-eval'", "style-src 'self' 'unsafe-inline'",
  `img-src 'self' data: blob: ${AMAZON_IMAGES}`, "font-src 'self' data: https://fonts.gstatic.com",
  // blob: requis pour que Flutter Web (image_picker) puisse lire les octets d'une photo sélectionnée.
  `connect-src 'self' blob: https://fonts.gstatic.com ${AMAZON_IMAGES}`, "worker-src 'self' blob:", "manifest-src 'self'",
  "object-src 'none'", "base-uri 'self'", "form-action 'self'", "frame-ancestors 'none'",
].join('; ');

async function fileAt(path) {
  try {
    const info = await stat(path);
    return info.isFile() ? info : null;
  } catch (error) {
    if (error.code === 'ENOENT' || error.code === 'ENOTDIR') return null;
    throw error;
  }
}

/**
 * Sert l'application web (dossier produit par `flutter build web`) depuis la même origine
 * que l'API : c'est ce qui permet la session par cookie. Renvoie une fonction qui répond
 * à la requête et rend `true`, ou rend `false` si aucun fichier ne correspond.
 */
export function createStaticHandler(directory) {
  const root = resolve(directory);
  return async function serve(request, response, pathname) {
    let relative;
    try { relative = decodeURIComponent(pathname); }
    catch { return false; } // encodage invalide : pas un fichier, la suite répondra 404
    // Aucune remontée hors du dossier, quelle que soit l'écriture du chemin.
    if (relative.includes('\0') || relative.includes('\\') || relative.split('/').includes('..')) return false;
    let path = join(root, relative === '/' ? 'index.html' : relative);
    if (path !== root && !path.startsWith(root + sep)) return false;
    let info = await fileAt(path);
    // Adresse sans fichier ni extension : une page de l'application, donc son point d'entrée.
    if (!info && !extname(relative)) {
      path = join(root, 'index.html');
      info = await fileAt(path);
    }
    if (!info) return false;

    const name = path.slice(root.length + 1).split(sep).join('/');
    const etag = `"${info.size.toString(16)}-${Math.round(info.mtimeMs).toString(16)}"`;
    response.setHeader('ETag', etag);
    response.setHeader('Cache-Control', ENTRIES.has(name) ? 'no-cache' : 'public, max-age=0, must-revalidate');
    // no-referrer : aucun site externe (Amazon) ne reçoit l'adresse de cette instance lors d'un clic ou chargement d'image.
    response.setHeader('Referrer-Policy', 'no-referrer');
    response.setHeader('X-Frame-Options', 'DENY');
    if (name.endsWith('.html')) response.setHeader('Content-Security-Policy', CONTENT_SECURITY_POLICY);
    if (request.headers['if-none-match'] === etag) {
      response.removeHeader('Content-Type');
      response.writeHead(304);
      response.end();
      return true;
    }
    response.setHeader('Content-Type', TYPES[extname(path).toLowerCase()] ?? 'application/octet-stream');
    response.setHeader('Content-Length', info.size);
    response.writeHead(200);
    if (request.method === 'HEAD') response.end();
    else await pipeline(createReadStream(path), response);
    return true;
  };
}
