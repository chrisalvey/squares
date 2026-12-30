// Local preview with a pretend database and a pretend NFL game. No internet needed.
// Run: npm run dev   then open http://localhost:8098   (sign in to host as Chris Host)
// Change the pretend game: curl localhost:8098/sim -d '{"state":"in","period":2,"q":[[7,3],[3,0]],"detail":"8:12 - 2nd"}'
import http from "node:http"; import fs from "node:fs"; import { fresh, event } from "./db.mjs";
const port = +(process.env.PORT || 8098), root = new URL("..", import.meta.url).pathname, { rpc, espn, tick } = await fresh("squares_dev");
const TYPES = { html: "text/html", js: "text/javascript", css: "text/css", svg: "image/svg+xml", woff2: "font/woff2" };
const sim = async (o) => { const e = event({ date: new Date(Date.now() + (o.state && o.state !== "pre" ? -1 : 1) * 36e5).toISOString(), ...o }); for (const p of ["scoreboard/999"]) await espn(p, e); await tick(); };
const e0 = event({ date: new Date(Date.now() + 36e5).toISOString() });
await espn("scoreboard", { season: { year: 2026, type: 2 }, week: { number: 17 }, events: [e0] }); await sim({});
const body = async (q) => { let b = ""; for await (const c of q) b += c; return b ? JSON.parse(b) : {}; };
http.createServer(async (q, r) => {
  const p = q.url.split("?")[0], json = (c, o) => { r.writeHead(c, { "Content-Type": "application/json" }); r.end(JSON.stringify(o)); };
  try {
    if (p.startsWith("/rest/v1/rpc/")) { try { return json(200, await rpc(p.slice(13), await body(q))); } catch (e) { if (e.code !== "P0001") console.error(e); return json(400, { code: e.code, message: e.message }); } }
    if (p === "/sim") { await sim(await body(q)); return json(200, { ok: true }); }
    const f = root + p.slice(1) + (p.endsWith("/") ? "index.html" : "");
    if (p.includes("..") || !fs.existsSync(f)) { r.statusCode = 404; return r.end(); }
    r.setHeader("Content-Type", TYPES[f.split(".").pop()] || "text/plain"); const d = fs.readFileSync(f);
    r.end(p === "/common.js" ? String(d).replace(/var URL_ = "[^"]+"/, 'var URL_ = ""') : d);
  } catch (e) { console.error(e); json(500, {}); }
}).listen(port, () => console.log("http://localhost:" + port));
