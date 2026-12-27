// gpsminer progress: receives snapshots from minerhub and serves the page.
//
//   POST /api/status   minerhub sends a snapshot (header X-Miner-Key)
//   GET  /api/status   the newest snapshot
//   GET  /api/health   "ok"
//   everything else    the built page (dist/), unknown paths -> index.html
//
// Settings (environment): PORT (3000), DATA_DIR (/data), MINER_KEY (no
// default: without it every snapshot is refused and a warning is logged),
// VIEW_PASSWORD (optional: the page asks for it; the hub's POST does not
// need it, it has the key).
// Only Node's own modules are used.
import http from "node:http";
import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { fileURLToPath } from "node:url";

const PORT = Number(process.env.PORT || 3000);
const DATA_DIR = process.env.DATA_DIR || "/data";
const KEY = process.env.MINER_KEY || "";
const VIEW_PASSWORD = process.env.VIEW_PASSWORD || "";
const DIST = path.join(path.dirname(fileURLToPath(import.meta.url)), "..", "dist");
const MAX_BODY = 1024 * 1024; // a snapshot is a few KB

if (!KEY) console.warn("WARNING: MINER_KEY is not set - every snapshot from minerhub is refused. Put MINER_KEY=... in the .env file.");
fs.mkdirSync(DATA_DIR, { recursive: true });
const STATUS_FILE = path.join(DATA_DIR, "status.json");

const readJson = (file, fallback) => {
  try { return JSON.parse(fs.readFileSync(file, "utf8")); } catch { return fallback; }
};
// write a new file, then rename: a crash never leaves half a file
const writeJson = (file, value) => {
  const tmp = `${file}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(value));
  fs.renameSync(tmp, file);
};

let latest = readJson(STATUS_FILE, null);

const same = (given, secret) => {
  const a = Buffer.from(String(given || "")), b = Buffer.from(secret);
  return secret !== "" && a.length === b.length && crypto.timingSafeEqual(a, b);
};
const sameKey = (given) => same(given, KEY);

// Basic auth: any user name, the password is VIEW_PASSWORD
function viewAllowed(req) {
  if (!VIEW_PASSWORD) return true;
  const m = /^Basic\s+(.+)$/i.exec(req.headers.authorization || "");
  if (!m) return false;
  const text = Buffer.from(m[1], "base64").toString("utf8");
  return same(text.slice(text.indexOf(":") + 1), VIEW_PASSWORD);
}

const TYPES = { ".html": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8", ".css": "text/css; charset=utf-8",
  ".svg": "image/svg+xml", ".png": "image/png", ".ico": "image/x-icon", ".json": "application/json", ".woff2": "font/woff2" };

function send(res, code, body, type = "application/json; charset=utf-8", extra = {}) {
  res.writeHead(code, { "Content-Type": type, "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff", ...extra });
  res.end(body);
}

function serveFile(req, res) {
  let url;
  try { url = decodeURIComponent(new URL(req.url, "http://x").pathname); } catch { return send(res, 400, "Bad address", "text/plain"); }
  let file = path.normalize(path.join(DIST, url));
  if (file !== DIST && !file.startsWith(DIST + path.sep)) return send(res, 404, "Not found", "text/plain");
  if (!fs.existsSync(file) || fs.statSync(file).isDirectory()) file = path.join(DIST, "index.html");
  fs.readFile(file, (err, data) => {
    if (err) return send(res, 500, "The page is not built (npm run build)", "text/plain");
    const cache = file.includes(`${path.sep}assets${path.sep}`) ? "public, max-age=31536000, immutable" : "no-cache";
    res.writeHead(200, { "Content-Type": TYPES[path.extname(file)] || "application/octet-stream", "Cache-Control": cache });
    res.end(data);
  });
}

function receive(req, res) {
  if (!sameKey(req.headers["x-miner-key"])) return send(res, 403, '{"error":"wrong key"}');
  let size = 0;
  const chunks = [];
  req.on("data", (c) => {
    size += c.length;
    if (size > MAX_BODY) { send(res, 413, '{"error":"too big"}'); req.destroy(); return; }
    chunks.push(c);
  });
  req.on("end", () => {
    if (size > MAX_BODY) return;
    let snap;
    try {
      snap = JSON.parse(Buffer.concat(chunks).toString("utf8"));
      if (!snap || typeof snap !== "object" || !("areas" in snap)) throw new Error("not a snapshot");
    } catch (e) {
      return send(res, 400, JSON.stringify({ error: `bad JSON: ${e.message}` }));
    }
    snap.received = Date.now(); // the server's clock: the page compares with it
    latest = snap;
    try {
      writeJson(STATUS_FILE, snap);
    } catch (e) {
      console.error("Cannot save the snapshot:", e.message);
    }
    send(res, 200, '{"ok":true}');
  });
}

const server = http.createServer((req, res) => {
  const p = new URL(req.url, "http://x").pathname;
  if (p === "/api/status" && req.method === "POST") return receive(req, res);
  if (p === "/api/health") return send(res, 200, '{"ok":true}');
  if (!viewAllowed(req)) {
    return send(res, 401, "Password needed", "text/plain; charset=utf-8", { "WWW-Authenticate": 'Basic realm="Mining progress", charset="UTF-8"' });
  }
  if (p === "/api/status" && req.method === "GET") {
    return latest ? send(res, 200, JSON.stringify(latest)) : send(res, 404, '{"error":"no data from the hub yet"}');
  }
  if (p.startsWith("/api/")) return send(res, 404, '{"error":"unknown"}');
  if (req.method !== "GET" && req.method !== "HEAD") return send(res, 405, "Method not allowed", "text/plain");
  serveFile(req, res);
});

// a broken request must never stop the server
process.on("uncaughtException", (e) => console.error("Unexpected error:", e));

server.listen(PORT, "0.0.0.0", () => console.log(`gpsminer progress on port ${PORT}, data in ${DATA_DIR}`));
