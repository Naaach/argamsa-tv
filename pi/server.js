const http = require("http");
const fs = require("fs");
const crypto = require("crypto");
const zlib = require("zlib");

const DATA = process.env.TV_DATA || "/srv/tv/data";
const PORT = Number(process.env.PORT) || 3000;
const CAT = DATA + "/catalogo.json";
const CFG = DATA + "/canales.json";

const EST = DATA + "/estado.json";
const INFO = DATA + "/info.json";   // titulos, sinopsis y faltantes (lo genera faltan.ps1 en el PC con TMDB; es opcional)

const PAGE = fs.readFileSync(__dirname + "/index.html");

let state = null, stamp = "";

// info.json trae todos los capitulos emitidos; aqui se cruza con el catalogo de la Pi para saber lo que tiene y lo que falta
const VACIO = { txt: "{}", gz: zlib.gzipSync("{}"), obj: { series: {}, eps: {} }, key: "" };
let info = VACIO;
function loadInfo(cat) {
  try {
    const key = fs.statSync(INFO).mtimeMs + "-" + stamp;
    if (key === info.key) return info;
    const obj = JSON.parse(fs.readFileSync(INFO, "utf8"));
    for (const [k, s] of Object.entries(obj.series || {})) {
      const falta = (s.todos || []).filter(id => !cat[k + "/" + id]);
      s.total = (s.todos || []).length; s.tengo = s.total - falta.length;
      s.faltan = falta.map(id => ({ id, t: ((obj.eps || {})[k + "/" + id] || {}).t || "" }));
      delete s.todos;
    }
    const txt = JSON.stringify(obj);
    info = { txt, gz: zlib.gzipSync(txt), obj, key };
  } catch (e) { info = VACIO; }
  return info;
}

const esc = s => String(s).replace(/[<>&"]/g, ch => ({ "<": "&lt;", ">": "&gt;", "&": "&amp;", '"': "&quot;" }[ch]));

// Orden aleatorio pero fijo: anadir un capitulo no cambia el orden relativo de los demas
const mezcla = k => crypto.createHash("md5").update(k).digest("hex");

// Donde va el canal en el segundo t (desde el anchor)
function at(ch, t) {
  const v = t + ch.off;
  const cyc = Math.floor(v / ch.dur), tin = v - cyc * ch.dur;
  let lo = 0, hi = ch.N - 1;
  while (lo < hi) { const m = (lo + hi + 1) >> 1; if (ch.flat[m].start <= tin) lo = m; else hi = m - 1; }
  return { cyc, lo, tin };
}

// Al cambiar el bucle (video nuevo), sigue el mismo capitulo en el mismo minuto
// y los numeros HLS no retroceden
function seguir(nu, old, t) {
  const p = at(old, t), f = old.flat[p.lo], into = p.tin - old.epStart[f.n].start;
  let n = -1;
  nu.epStart.forEach((e, i) => { if (e.key === f.k && (n < 0 || Math.abs(i - f.n) < Math.abs(n - f.n))) n = i; });
  if (n < 0) return Object.assign(nu, { off: old.off, seq: old.seq, dseq: old.dseq }); // el capitulo ya no esta
  nu.off = nu.epStart[n].start + Math.min(into, nu.epStart[n].dur - 0.001) - t;
  const q = at(nu, t);
  nu.seq = p.cyc * old.N + p.lo + old.seq - (q.cyc * nu.N + q.lo);
  nu.dseq = p.cyc * old.E + f.n + old.dseq - (q.cyc * nu.E + nu.flat[q.lo].n);
}

// Construye el bucle de un canal: bloques de N episodios por serie, hasta que
// todas las series hayan dado una vuelta completa. "orden": true = sin mezclar
function build(c, cat) {
  const by = {};
  const orden = c.orden ? (a, b) => a.localeCompare(b, "en", { numeric: true }) : (a, b) => mezcla(a).localeCompare(mezcla(b));
  for (const k of Object.keys(cat).sort(orden)) (by[cat[k].serie] = by[cat[k].serie] || []).push(k);
  const bl = (c.bloques || []).filter(b => by[b.serie]);
  if (!bl.length) return null;
  const need = new Set(bl.map(b => b.serie));
  const ptr = {}, wrapped = new Set(), eps = [];
  while (wrapped.size < need.size && eps.length < 20000) {
    for (const b of bl) {
      const l = by[b.serie];
      for (let i = 0; i < (b.episodios || 1); i++) {
        const p = ptr[b.serie] || 0;
        eps.push(l[p]);
        ptr[b.serie] = (p + 1) % l.length;
        if (p + 1 === l.length) wrapped.add(b.serie);
      }
    }
  }
  const flat = [], epStart = [];
  let t = 0;
  eps.forEach((k, n) => {
    const t0 = t;
    cat[k].segs.forEach((d, j) => { flat.push({ k, j, d, n, start: t }); t += d; });
    epStart.push({ key: k, start: t0, dur: t - t0 });
  });
  return { nombre: c.nombre || c.id, flat, epStart, E: eps.length, N: flat.length, dur: t };
}

function load() {
  const s = fs.statSync(CAT).mtimeMs + "-" + fs.statSync(CFG).mtimeMs;
  if (state && s === stamp) return state;
  const cat = JSON.parse(fs.readFileSync(CAT, "utf8"));
  const cfg = JSON.parse(fs.readFileSync(CFG, "utf8"));
  const anchor = Date.parse(cfg.anchor || "2026-01-01T00:00:00Z") / 1000;
  let target = 6;
  for (const k in cat) for (const d of cat[k].segs) target = Math.max(target, Math.ceil(d));
  const canales = {};
  // shortcut: tras reiniciar solo se recupera el desfase; si el catalogo cambio con el servidor parado, hay un salto
  let saved = {};
  if (!state) try { saved = JSON.parse(fs.readFileSync(EST, "utf8")); } catch (e) {}
  const t = Date.now() / 1000 - anchor;
  for (const c of cfg.canales || []) {
    const b = build(c, cat);
    if (!b) continue;
    Object.assign(b, { off: 0, seq: 0, dseq: 0 }, saved[c.id]);
    if (state && state.canales[c.id]) seguir(b, state.canales[c.id], t);
    canales[c.id] = b;
  }
  try {
    const est = {};
    for (const [id, c] of Object.entries(canales)) est[id] = { off: c.off, seq: c.seq, dseq: c.dseq };
    fs.writeFileSync(EST, JSON.stringify(est));
  } catch (e) { console.error(e); }
  stamp = s;
  state = { anchor, canales, target, cat };
  return state;
}

// Lista HLS "en directo": ventana de 6 trozos alrededor del que suena ahora
function media(ch, st) {
  const { cyc, lo } = at(ch, Date.now() / 1000 - st.anchor);
  const g = cyc * ch.N + lo;
  const g0 = Math.max(0, g - 2);
  const seg = gg => { const c = Math.floor(gg / ch.N); const f = ch.flat[gg - c * ch.N]; return { f, ep: c * ch.E + f.n }; };
  const o = ["#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:" + st.target,
    "#EXT-X-MEDIA-SEQUENCE:" + (g0 + ch.seq), "#EXT-X-DISCONTINUITY-SEQUENCE:" + (seg(g0).ep + ch.dseq)];
  for (let gg = g0; gg < g0 + 6; gg++) {
    const f = seg(gg).f;
    if (f.j === 0 && gg > g0) o.push("#EXT-X-DISCONTINUITY");
    o.push("#EXTINF:" + f.d.toFixed(3) + ",", "/media/" + f.k + "/seg_" + String(f.j).padStart(3, "0") + ".ts");
  }
  return o.join("\n") + "\n";
}

function m3u(st, host) {
  let o = '#EXTM3U x-tvg-url="http://' + host + '/guia.xml"\n';
  for (const [id, ch] of Object.entries(st.canales))
    o += '#EXTINF:-1 tvg-id="' + id + '" tvg-name="' + esc(ch.nombre) + '" tvg-logo="http://' + host + '/media/_img/' + id + '.jpg" group-title="Argamasa TV",' + ch.nombre + "\nhttp://" + host + "/canal/" + id + ".m3u8\n";
  return o;
}

function xmltv(st, host) {
  const inf = loadInfo(st.cat).obj;
  const now = Date.now() / 1000, from = now - 3600, to = now + 7 * 86400;
  const fmt = s => new Date(s * 1000).toISOString().replace(/[-:T]/g, "").slice(0, 14) + " +0000";
  let x = '<?xml version="1.0" encoding="UTF-8"?>\n<tv generator-info-name="canal-tv">\n';
  for (const [id, ch] of Object.entries(st.canales)) x += '<channel id="' + id + '"><display-name>' + esc(ch.nombre) + "</display-name></channel>\n";
  for (const [id, ch] of Object.entries(st.canales)) {
    let c = Math.floor((from - st.anchor + ch.off) / ch.dur);
    outer: for (;; c++) {
      for (const e of ch.epStart) {
        const a = st.anchor - ch.off + c * ch.dur + e.start, b = a + e.dur;
        if (b < from) continue;
        if (a > to) break outer;
        const [serie, ep] = e.key.split("/"), S = (inf.series || {})[serie], E = (inf.eps || {})[e.key], num = ep.toUpperCase();
        x += '<programme start="' + fmt(a) + '" stop="' + fmt(b) + '" channel="' + id + '"><title lang="es">' + esc(S ? S.nombre : serie + " " + num) + "</title>";
        if (S) x += '<sub-title lang="es">' + esc(num + (E && E.t ? " - " + E.t : "")) + "</sub-title>";
        if (E && E.s) x += '<desc lang="es">' + esc(E.s) + "</desc>";
        if (S && S.poster) x += '<icon src="http://' + host + esc(S.poster) + '"/>';
        x += '<episode-num system="onscreen">' + num + '</episode-num><episode-num system="canal-tv">' + esc(e.key) + "</episode-num></programme>\n";
      }
    }
  }
  return x + "</tv>\n";
}

function send(res, code, type, body) {
  res.writeHead(code, { "Content-Type": type, "Cache-Control": "no-cache", "Access-Control-Allow-Origin": "*" });
  res.end(body);
}

http.createServer((req, res) => {
  try {
    const p = new URL(req.url, "http://x").pathname;
    const host = req.headers.host || "localhost";
    const st = load();
    if (p.startsWith("/canal/") && p.endsWith(".m3u8")) {
      const ch = st.canales[p.slice(7, -5)];
      if (!ch) return send(res, 404, "text/plain", "canal no encontrado");
      return send(res, 200, "application/vnd.apple.mpegurl", media(ch, st));
    }
    if (p === "/playlist.m3u") return send(res, 200, "audio/x-mpegurl", m3u(st, host));
    if (p === "/guia.xml") return send(res, 200, "application/xml; charset=utf-8", xmltv(st, host));
    if (p === "/canales.json") return send(res, 200, "application/json", JSON.stringify(Object.entries(st.canales).map(([id, c]) => ({ id, nombre: c.nombre }))));
    if (p === "/info.json") {
      const i = loadInfo(st.cat), gz = /\bgzip\b/.test(req.headers["accept-encoding"] || "");
      res.writeHead(200, { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-cache", "Access-Control-Allow-Origin": "*", ...(gz && { "Content-Encoding": "gzip" }), Vary: "Accept-Encoding" });
      return res.end(gz ? i.gz : i.txt);
    }
    if (p === "/") return send(res, 200, "text/html; charset=utf-8", PAGE);
    send(res, 404, "text/plain", "no existe");
  } catch (e) {
    console.error(e);
    send(res, 500, "text/plain", String(e.message));
  }
}).listen(PORT, "127.0.0.1", () => console.log("canal-tv escuchando en " + PORT));
