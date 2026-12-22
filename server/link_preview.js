'use strict';

// Link previews for chat messages, like WhatsApp's: the SENDER's app asks this
// server for a page's title, description and picture, then puts them inside
// its end-to-end encrypted message. The receiver never contacts the website.
//
// Safety: only http/https on ports 80/443, every DNS answer is checked so the
// server can't be pointed at itself or a private network (also after
// redirects), small size and time limits, and pictures are only served for
// addresses this server signed in a preview.

const crypto = require('crypto');
const dns = require('dns');
const fs = require('fs');
const http = require('http');
const https = require('https');
const net = require('net');
const path = require('path');

const SECRET_PATH = path.join(__dirname, 'link_preview_secret.txt');
const HTML_MAX_BYTES = 512 * 1024;
const IMAGE_MAX_BYTES = 3 * 1024 * 1024;
const TIMEOUT_MS = 6000;
const MAX_REDIRECTS = 3;
const USER_AGENT = 'Mozilla/5.0 (compatible; ZymoCallLinkPreview/1.0; +https://zymoweb.com)';

function loadSecret() {
  if (process.env.LINK_PREVIEW_SECRET) return process.env.LINK_PREVIEW_SECRET;
  try {
    const saved = fs.readFileSync(SECRET_PATH, 'utf8').trim();
    if (saved.length >= 32) return saved;
  } catch (_) {}
  const fresh = crypto.randomBytes(32).toString('hex');
  try {
    fs.writeFileSync(SECRET_PATH, fresh, { mode: 0o600 });
  } catch (err) {
    console.warn('[LinkPreview] Could not save secret:', err.message);
  }
  return fresh;
}
const SECRET = loadSecret();

function sign(url) {
  return crypto.createHmac('sha256', SECRET).update(url).digest('hex').slice(0, 32);
}

function verify(url, sig) {
  if (typeof sig !== 'string' || sig.length !== 32) return false;
  const expected = Buffer.from(sign(url));
  const given = Buffer.from(sig);
  return expected.length === given.length && crypto.timingSafeEqual(expected, given);
}

// --- Address checks -----------------------------------------------------------

function isPrivateIp(ip) {
  if (net.isIPv4(ip)) {
    const [a, b] = ip.split('.').map(Number);
    return (
      a === 0 || a === 10 || a === 127 ||
      (a === 100 && b >= 64 && b <= 127) || // carrier-grade NAT
      (a === 169 && b === 254) ||
      (a === 172 && b >= 16 && b <= 31) ||
      (a === 192 && b === 168) ||
      (a === 192 && b === 0) ||
      (a === 198 && (b === 18 || b === 19)) ||
      a >= 224 // multicast and reserved
    );
  }
  if (net.isIPv6(ip)) {
    const v = ip.toLowerCase();
    if (v === '::' || v === '::1') return true;
    const mapped = v.match(/^::ffff:(\d+\.\d+\.\d+\.\d+)$/);
    if (mapped) return isPrivateIp(mapped[1]);
    return /^(fc|fd|fe8|fe9|fea|feb|ff)/.test(v) || v.startsWith('64:ff9b:') || v.startsWith('2001:db8');
  }
  return true;
}

// Used as the socket's DNS lookup, so the address actually connected to is the
// one that was checked (no DNS-rebinding gap).
function safeLookup(hostname, options, callback) {
  dns.lookup(hostname, { all: true }, (err, addresses) => {
    if (err) return callback(err);
    const allowed = addresses.filter((a) => !isPrivateIp(a.address));
    if (!allowed.length || allowed.length !== addresses.length) {
      return callback(Object.assign(new Error('BLOCKED_ADDRESS'), { code: 'BLOCKED_ADDRESS' }));
    }
    if (options && options.all) return callback(null, allowed);
    callback(null, allowed[0].address, allowed[0].family);
  });
}

function checkUrl(raw) {
  let u;
  try {
    u = new URL(raw);
  } catch (_) {
    return null;
  }
  if (u.protocol !== 'http:' && u.protocol !== 'https:') return null;
  if (u.port && u.port !== '80' && u.port !== '443') return null;
  if (u.username || u.password) return null;
  const host = u.hostname.replace(/^\[|\]$/g, '');
  if (!host || host === 'localhost' || host.endsWith('.localhost') || host.endsWith('.local') || host.endsWith('.internal')) return null;
  if (net.isIP(host) && isPrivateIp(host)) return null;
  return u;
}

// --- Fetching -----------------------------------------------------------------

function fetchLimited(rawUrl, { maxBytes, accept, truncateOk }, redirectsLeft = MAX_REDIRECTS) {
  return new Promise((resolve, reject) => {
    const u = checkUrl(rawUrl);
    if (!u) return reject(new Error('BAD_URL'));
    const lib = u.protocol === 'https:' ? https : http;
    const req = lib.request(
      u,
      {
        method: 'GET',
        lookup: safeLookup,
        timeout: TIMEOUT_MS,
        headers: {
          'User-Agent': USER_AGENT,
          Accept: accept,
          'Accept-Language': 'en,fa;q=0.8',
          'Accept-Encoding': 'identity',
        },
      },
      (res) => {
        const status = res.statusCode || 0;
        if (status >= 300 && status < 400 && res.headers.location) {
          res.resume();
          if (redirectsLeft <= 0) return reject(new Error('TOO_MANY_REDIRECTS'));
          let next;
          try {
            next = new URL(res.headers.location, u).toString();
          } catch (_) {
            return reject(new Error('BAD_REDIRECT'));
          }
          return fetchLimited(next, { maxBytes, accept, truncateOk }, redirectsLeft - 1).then(resolve, reject);
        }
        if (status < 200 || status >= 300) {
          res.resume();
          return reject(new Error(`HTTP_${status}`));
        }
        const declared = Number(res.headers['content-length'] || 0);
        if (!truncateOk && declared > maxBytes) {
          res.resume();
          return reject(new Error('TOO_LARGE'));
        }
        const chunks = [];
        let size = 0;
        let done = false;
        const finish = () => {
          if (done) return;
          done = true;
          resolve({
            buffer: Buffer.concat(chunks),
            contentType: String(res.headers['content-type'] || ''),
            finalUrl: u.toString(),
          });
        };
        res.on('data', (chunk) => {
          if (done) return;
          size += chunk.length;
          if (size > maxBytes) {
            if (truncateOk) {
              chunks.push(chunk.subarray(0, chunk.length - (size - maxBytes)));
              finish();
              req.destroy();
            } else {
              done = true;
              req.destroy();
              reject(new Error('TOO_LARGE'));
            }
            return;
          }
          chunks.push(chunk);
        });
        res.on('end', finish);
        res.on('error', (err) => {
          if (!done) {
            done = true;
            reject(err);
          }
        });
      },
    );
    req.on('timeout', () => req.destroy(new Error('TIMEOUT')));
    req.on('error', reject);
    req.end();
  });
}

// --- HTML parsing -----------------------------------------------------------------

function decodeEntities(text) {
  return text
    .replace(/&#x([0-9a-f]+);/gi, (_, h) => safeChar(parseInt(h, 16)))
    .replace(/&#(\d+);/g, (_, d) => safeChar(parseInt(d, 10)))
    .replace(/&quot;/g, '"')
    .replace(/&#39;|&apos;/g, "'")
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&nbsp;/g, ' ')
    .replace(/&amp;/g, '&');
}

function safeChar(code) {
  try {
    return code > 0 && code < 0x110000 ? String.fromCodePoint(code) : '';
  } catch (_) {
    return '';
  }
}

function clean(text, max) {
  if (!text) return '';
  const t = decodeEntities(String(text))
    .replace(/[\u0000-\u001F\u007F\u200E\u200F\u202A-\u202E\u2066-\u2069]/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
  return t.length > max ? `${t.slice(0, max - 1)}…` : t;
}

function parseMeta(html) {
  const head = html.slice(0, HTML_MAX_BYTES);
  const meta = {};
  const tagRe = /<meta\b[^>]*>/gi;
  const attrRe = /([a-zA-Z_:.-]+)\s*=\s*("([^"]*)"|'([^']*)'|([^\s"'>]+))/g;
  let tag;
  while ((tag = tagRe.exec(head))) {
    const attrs = {};
    let a;
    attrRe.lastIndex = 0;
    while ((a = attrRe.exec(tag[0]))) {
      attrs[a[1].toLowerCase()] = a[3] ?? a[4] ?? a[5] ?? '';
    }
    const key = (attrs.property || attrs.name || '').toLowerCase();
    if (key && attrs.content !== undefined && meta[key] === undefined) meta[key] = attrs.content;
  }
  const titleTag = head.match(/<title[^>]*>([\s\S]*?)<\/title>/i);
  return {
    title: meta['og:title'] || meta['twitter:title'] || (titleTag ? titleTag[1] : ''),
    description: meta['og:description'] || meta['twitter:description'] || meta.description || '',
    siteName: meta['og:site_name'] || '',
    image: meta['og:image:secure_url'] || meta['og:image'] || meta['og:image:url'] || meta['twitter:image'] || meta['twitter:image:src'] || '',
  };
}

// --- Public API -------------------------------------------------------------------

const cache = new Map(); // url -> { at, result }
const CACHE_MS = 60 * 60 * 1000;

async function preview(rawUrl) {
  const u = checkUrl(rawUrl);
  if (!u) throw new Error('BAD_URL');
  const key = u.toString();
  const hit = cache.get(key);
  if (hit && Date.now() - hit.at < CACHE_MS) return hit.result;

  const page = await fetchLimited(key, {
    maxBytes: HTML_MAX_BYTES,
    accept: 'text/html,application/xhtml+xml;q=0.9,*/*;q=0.5',
    truncateOk: true,
  });
  if (!/html|xml/i.test(page.contentType)) throw new Error('NOT_HTML');
  const meta = parseMeta(page.buffer.toString('utf8'));
  const title = clean(meta.title, 200);
  if (!title) throw new Error('NO_TITLE');

  let image = null;
  if (meta.image) {
    try {
      const abs = new URL(decodeEntities(meta.image.trim()), page.finalUrl);
      if (checkUrl(abs.toString())) {
        const s = abs.toString();
        image = `/api/link-preview/image?u=${encodeURIComponent(s)}&s=${sign(s)}`;
      }
    } catch (_) {}
  }
  const result = {
    url: key,
    title,
    description: clean(meta.description, 300),
    siteName: clean(meta.siteName, 80) || new URL(page.finalUrl).hostname.replace(/^www\./, ''),
    image,
  };
  if (cache.size > 500) cache.delete(cache.keys().next().value);
  cache.set(key, { at: Date.now(), result });
  return result;
}

function sniffImage(buf) {
  if (buf.length < 12) return null;
  if (buf[0] === 0x89 && buf[1] === 0x50 && buf[2] === 0x4e && buf[3] === 0x47) return 'image/png';
  if (buf[0] === 0xff && buf[1] === 0xd8 && buf[2] === 0xff) return 'image/jpeg';
  if (buf.toString('ascii', 0, 6) === 'GIF87a' || buf.toString('ascii', 0, 6) === 'GIF89a') return 'image/gif';
  if (buf.toString('ascii', 0, 4) === 'RIFF' && buf.toString('ascii', 8, 12) === 'WEBP') return 'image/webp';
  if (buf.toString('ascii', 4, 12) === 'ftypavif') return 'image/avif';
  return null; // SVG and everything else: not served
}

async function image(url, sig) {
  if (!verify(url, sig)) throw new Error('BAD_SIGNATURE');
  const res = await fetchLimited(url, {
    maxBytes: IMAGE_MAX_BYTES,
    accept: 'image/avif,image/webp,image/png,image/jpeg,image/gif;q=0.9',
    truncateOk: false,
  });
  const type = sniffImage(res.buffer);
  if (!type) throw new Error('NOT_AN_IMAGE');
  return { buffer: res.buffer, type };
}

module.exports = { preview, image, isPrivateIp, checkUrl, parseMeta };
