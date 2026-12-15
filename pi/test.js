// node pi/test.js : anadir un video no cambia lo que se esta emitiendo ni la guia de ahora
const fs = require("fs"), os = require("os"), path = require("path"), assert = require("assert");
const { spawn } = require("child_process");
const dir = fs.mkdtempSync(path.join(os.tmpdir(), "tv-")), port = 3917;
const cat = {};
const add = (s, i) => { cat[s + "/s01e" + i] = { serie: s, dur: 600, segs: Array(100).fill(6) }; };
for (let i = 10; i < 20; i++) { add("a", i); add("b", i); }
const save = () => fs.writeFileSync(dir + "/catalogo.json", JSON.stringify(cat));
save();
fs.writeFileSync(dir + "/canales.json", JSON.stringify({ canales: [{ id: "c", bloques: [{ serie: "a" }, { serie: "b" }] }, { id: "a", orden: true, bloques: [{ serie: "a" }] }] }));
const start = () => spawn(process.execPath, [path.join(__dirname, "server.js")], { env: { ...process.env, TV_DATA: dir, PORT: port }, stdio: "ignore" });
const get = async p => (await fetch("http://127.0.0.1:" + port + p)).text();
const sleep = ms => new Promise(r => setTimeout(r, ms));
async function now() {
  const l = (await get("/canal/c.m3u8")).split("\n");
  const g = await get("/guia.xml"), t = Date.now();
  const d = s => Date.parse(s.replace(/(....)(..)(..)(..)(..)(..).*/, "$1-$2-$3T$4:$5:$6Z"));
  const prog = [...g.matchAll(/start="([^"]+)" stop="([^"]+)"[^>]*><title lang="es">([^<]+)/g)].find(m => d(m[1]) <= t && t < d(m[2]));
  return { seg: l.filter(x => x.startsWith("/media"))[2], seq: +l.find(x => x.includes("MEDIA-SEQ")).split(":")[1], prog: prog[3] };
}
(async () => {
  let srv = start();
  try {
    await sleep(700);
    const a = await now();
    const guia = [...(await get("/guia.xml")).matchAll(/channel="a"><title lang="es">a S01E(\d+)/g)].map(m => +m[1]);
    assert(guia.length > 20);
    guia.forEach((e, i) => i && assert.strictEqual(e, guia[i - 1] === 19 ? 10 : guia[i - 1] + 1, "fuera de orden"));
    for (let i = 20; i < 25; i++) add("a", i);
    await sleep(20); save();
    const b = await now();
    srv.kill(); await sleep(300); srv = start(); await sleep(700);
    const c = await now();
    for (const x of [b, c]) {
      assert.strictEqual(x.prog, a.prog);
      assert.strictEqual(x.seg.split("/seg_")[0], a.seg.split("/seg_")[0]);
      assert(x.seq >= a.seq && x.seq <= a.seq + 1, "secuencia " + a.seq + " -> " + x.seq);
    }
    // con info.json la guia lleva nombre, titulo del capitulo, sinopsis y poster; sin el, queda como antes
    assert.strictEqual(await get("/info.json"), "{}");
    fs.writeFileSync(dir + "/info.json", JSON.stringify({ series: { a: { nombre: "Serie <A>", poster: "/media/_img/poster/a.jpg" } }, eps: { "a/s01e10": { t: "Piloto", s: "Sinopsis & mas" }, "a/s01e30": { t: "Falta" } } }));
    const g = await get("/guia.xml");
    assert(g.includes('channel="a"><title lang="es">Serie &lt;A&gt;</title><sub-title lang="es">S01E10 - Piloto</sub-title><desc lang="es">Sinopsis &amp; mas</desc><icon src="http://127.0.0.1:' + port + '/media/_img/poster/a.jpg"/>'), "guia sin datos");
    assert(g.includes('<episode-num system="canal-tv">a/s01e10</episode-num>') && g.includes("<title lang=\"es\">b S01E1"), "guia mal");
    assert((await get("/info.json")).includes("Piloto"));
    assert((await get("/playlist.m3u")).includes('tvg-id="a" tvg-name="a" tvg-logo="http://127.0.0.1:' + port + '/media/_img/poster/a.jpg"') && (await get("/playlist.m3u")).includes('tvg-id="c" tvg-name="c" tvg-logo="http://127.0.0.1:' + port + '/media/_img/c.jpg"'), "logos IPTV mal");
    console.log("Test OK");
  } finally { srv.kill(); fs.rmSync(dir, { recursive: true, force: true }); }
})();
