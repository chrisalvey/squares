// Plays whole games against the real database code. Run: npm test (see tools/db.mjs for PGURL)
import assert from "node:assert/strict"; import { fresh, event } from "./db.mjs";
const { db, espn, rpc, tick } = await fresh("squares_test");
const bad = (p, re) => assert.rejects(p, (e) => (assert.match(e.message, re), true));
let n = 0; const ok = (m) => console.log("ok", ++n, m);

const soon = new Date(Date.now() + 864e5).toISOString(), ev = (o = {}) => event({ date: soon, ...o });
await espn("scoreboard", { season: { year: 2026, type: 2 }, week: { number: 17 }, events: [ev()] });
await espn("scoreboard?dates=2026&seasontype=2&week=18", { events: [ev({ id: "1000", home: ["TBD", "TBD"], away: ["TBD", "TBD"] })] });
await espn("scoreboard?dates=2026&seasontype=3&week=4", { events: [ev({ id: "1001", home: ["TBD", "TBD"], away: ["TBD", "TBD"], note: "Super Bowl LXI" })] });
await tick();

await db.query("delete from test.espn where path like '%week=18'"); await db.query("delete from squares.config where key = 'schedule'"); await tick(); // one week missing
await bad(rpc("sq_host", { p_first: "Sam", p_last: "Reed" }), /Only the hosts/);
const { host } = await rpc("sq_host", { p_first: " chris ", p_last: "HOST" });
await bad(rpc("sq_home", { p_host: "x" }), /Sign in/); await bad(rpc("sq_create", { p_host: null, p_event: "999", p_name: "x", p_price: 500, p_payouts: [20, 20, 20, 40] }), /Sign in/);
assert.deepEqual((await rpc("sq_home", { p_host: host })).schedule.map((x) => x.id).sort(), ["1001", "999"]); ok("host sign-in and schedule (Super Bowl shown, other undecided games hidden)");

const make = async (o = {}) => (await rpc("sq_create", { p_host: host, p_event: "999", p_name: "Party", p_price: 500, p_payouts: [20, 20, 20, 40], ...o })).code;
await bad(make({ p_payouts: [20, 20, 20, 30] }), /100%/); await bad(make({ p_payouts: [120, -20, 0, 0] }), /100%/); await bad(make({ p_payouts: [null, 20, 20, 40] }), /100%/); await bad(make({ p_event: "5" }), /Choose/);
let code = await make(); assert.match(code, /^[A-Z]{4}$/);
const join = (first, last, icon, k, h = null, c = code) => rpc("sq_join", { p_code: c, p_first: first, p_last: last, p_icon: icon, p_n: k, p_host: h }).then((r) => r.token);
const state = (o = {}, c = code) => rpc("sq_state", { p_code: c, ...o });
const chris = await join("Chris", "Host", "shark", 10), sam = await join("Sam", "Reed", "pizza", 20);
await bad(join(" sam ", "REED", "goat", 1), /already playing/); await bad(join("Al", "Bee", "pizza", 1), /icon/); await bad(join("Al", "Bee", "<x>", 1), /icon/); await bad(join("Al", "", "goat", 1), /name/); await bad(join("Al", "Bee", "goat", 71), /Only 70/); await bad(join("Al", "Bee", "goat", 0), /at least 1/);
await join("Sam", "Rollins", "goat", 5);
let s = await state(); assert.deepEqual(s.players.map((p) => p.name), ["Chris H", "Sam Re", "Sam Ro"]);
assert.equal(s.cells.filter(Boolean).length, 35); assert.equal(s.me, null); assert.equal(s.admin, false); assert.ok(!JSON.stringify(s).includes("Host") && !("paid" in s.players[0])); ok("joining, name clashes, and no private details for strangers");
assert.equal((await state({ p_rev: s.rev })).same, true);

await rpc("sq_add", { p_code: code, p_tok: sam, p_n: 5 }); s = await state({ p_tok: sam }); assert.equal(s.me.cost, 12500); assert.equal(s.players[1].n, 25);
const admin = (p_do, args = {}, tok = null, h = host) => rpc("sq_admin", { p_code: code, p_tok: tok, p_host: h, p_do, p_args: args });
const samId = s.players[1].id, chrisId = s.players[0].id;
await bad(admin("lock", {}, sam, null), /Only admins/);
await admin("paid", { player: samId, on: true }, chris, null); s = await state({ p_tok: chris }); assert.equal(s.admin, true); assert.equal(s.players[1].paid, 12500); assert.equal(s.players[1].full, "Sam Reed");
// Typing a host's name must not open somebody else's game, and a host's name can't join twice.
const fake = (await rpc("sq_host", { p_first: "Chris", p_last: "Host" })).host;
await bad(admin("lock", {}, null, fake), /Only admins/); await bad(admin("delete", {}, null, fake), /Only admins/); assert.equal((await state({ p_host: fake })).admin, false); assert.equal((await rpc("sq_home", { p_host: fake })).games.length, 0); await bad(join("Chris", "Host", "crab", 1), /already playing/);
const pat = await join("Pat", "Host", "crab", 1); s = await state({ p_tok: pat }); assert.equal(s.admin, true); await admin("remove", { player: s.me.id }, chris, null);
await admin("add", { player: samId }); await admin("drop", { player: samId }); assert.equal((await admin("link", { player: samId })).token, sam); ok("admins by name, no access from a typed name alone, paid, add and remove squares");

const key = "ab".repeat(12), again = () => rpc("sq_join", { p_code: code, p_first: "Wi", p_last: "Fi", p_icon: "robot", p_n: 1, p_key: key });
assert.equal((await again()).token, key); assert.equal((await again()).token, key); s = await state({ p_tok: key }); assert.equal(s.cells.filter((x) => x === s.me.id).length, 1); await admin("remove", { player: s.me.id }); ok("joining twice after a dropped connection keeps one spot");

// Twenty people grabbing the last squares at once must never collide or oversell.
const race = await Promise.allSettled(Array.from({ length: 20 }, (_, i) => join("Racer", "N" + i, "icon-" + i, 4)));
s = await state(); assert.equal(race.filter((r) => r.status === "fulfilled").length, 15); assert.equal(s.cells.filter(Boolean).length, 100); assert.equal(new Set(s.players.map((p) => p.color)).size, s.players.length); ok("20 people joining at once: no oversell, no shared squares");

assert.equal(s.cols, null); await admin("lock", {}, chris, null); s = await state();
for (const d of [s.cols, s.rows]) assert.deepEqual([...d].sort((a, b) => a - b), [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]);
await bad(join("Late", "Guy", "goat", 1), /locked/); await bad(rpc("sq_add", { p_code: code, p_tok: sam, p_n: 1 }), /locked/); await bad(admin("remove", { player: samId }), /Reopen/); await bad(admin("lock"), /already/);
await admin("reopen"); assert.equal((await state()).cols, null); await admin("lock"); s = await state(); ok("lock draws digits 0-9 on both sides; reopen clears them");

const at = (st, away, home) => st.rows.indexOf(home % 10) * 10 + st.cols.indexOf(away % 10);
const play = async (o) => { await espn("scoreboard/999", ev({ date: new Date(Date.now() - 36e5).toISOString(), ...o })); await tick(); return state(); };
s = await play({ state: "in", period: 1, name: "STATUS_IN_PROGRESS", q: [[7, 3]] }); assert.equal(s.square, at(s, 7, 3)); assert.equal(s.results[0].now, true); assert.equal(s.results[0].done, false);
await bad(admin("reopen"), /started/);
s = await play({ state: "in", period: 1, name: "STATUS_END_PERIOD", q: [[7, 3]] }); assert.equal(s.results[0].idx, at(s, 7, 3)); assert.equal(s.results[0].to, s.cells[at(s, 7, 3)]); assert.equal(s.results[0].cents, 10000); assert.equal(s.results[1].now, true);
s = await play({ state: "in", period: 2, name: "STATUS_HALFTIME", q: [[7, 3], [10, 14]] }); assert.deepEqual(s.results[1].score, [17, 17]);
s = await play({ state: "in", period: 3, q: [] }); assert.deepEqual(s.results[1].score, [17, 17]); // linescores briefly missing
s = await play({ state: "pre", q: [] }); assert.equal(s.live.state, "in"); // half-empty reply
s = await play({ state: "in", period: 5, name: "STATUS_IN_PROGRESS", q: [[7, 3], [10, 14], [0, 0], [3, 3], [0, 0]] }); assert.deepEqual(s.results.map((r) => r.done), [true, true, true, false]); assert.equal(s.results[3].now, true);
s = await play({ state: "post", period: 5, name: "STATUS_FINAL", q: [[7, 3], [10, 14], [0, 0], [3, 3], [3, 0]] }); assert.deepEqual(s.results[3].score, [23, 20]); assert.equal(s.square, null); assert.equal(s.results.reduce((a, r) => a + r.cents, 0), 50000); ok("a full game: quarter ends, halftime, feed glitches, overtime counts in the final");

await admin("score", { manual: { q: [[0, 7], null, null, null], cur: [3, 7] } }); s = await state(); assert.equal(s.live.manual, true); assert.equal(s.live.period, 2); assert.equal(s.square, at(s, 3, 7)); assert.equal(s.results[0].idx, at(s, 0, 7));
await bad(admin("score", { manual: { q: [null, [1, 2], null, null], cur: null } }), /earlier/); await bad(admin("score", { manual: { q: ["x", null, null, null] } }), /Check/); await bad(admin("score", { manual: {} }), /Check/);
await admin("auto"); assert.equal((await state()).live.away.score, 23); ok("typing scores by hand and switching back");

// Unsold squares: money rolls forward, and an unsold final goes to the last quarter's winner.
await espn("scoreboard/999", ev()); code = await make({ p_price: 333 }); const solo = await join("Solo", "Player", "goat", 1); await join("Other", "Person", "duck", 6); await admin("lock"); s = await state();
const mine = s.cells.findIndex((x) => x === s.players[0].id), empty = s.cells.findIndex((x) => !x), score = (i) => [s.cols[i % 10], s.rows[Math.floor(i / 10)]];
await admin("score", { manual: { q: [score(empty), score(mine), score(empty), score(empty)], cur: null } }); s = await state(); const pot = 7 * 333, cut = Math.floor(pot * 0.2);
assert.deepEqual(s.results.map((r) => r.to), [null, s.players[0].id, null, s.players[0].id]); assert.equal(s.results[1].cents, 2 * cut); assert.equal(s.results[1].cents + s.results[3].cents, pot); ok("unsold winners roll over and every cent is paid out");

await bad(db.query("set role anon; select * from squares.players"), /permission denied/); await db.query("reset role").catch(() => {});
await bad(rpc("sq_state", { p_code: "ZZZZZ" }), /No game/); await admin("delete"); await bad(state(), /No game/); ok("tables are closed to the public; deleting works");

await espn("scoreboard/999", ev()); code = await make(); await db.query("delete from squares.people"); const list = async () => rpc("sq_names", { p_code: code }), called = async (x) => (await list()).find((p) => p.name === x);
await join("Chris", "Host", "crown", 2); await join("New", "Person", "duck", 1); let l = await list();
assert.deepEqual(l.map((p) => p.name), ["Chris H", "Jamie F", "New P", "Pat H", "Robin St", "Robin Sw", "Taylor R"]); assert.ok(!JSON.stringify(l).includes("Stone"));
const jamie = await called("Jamie F"), pick = (person, icon, o = {}) => rpc("sq_pick", { p_code: code, p_person: person, p_icon: icon, p_n: 3, ...o }); assert.equal(jamie.player, null);
const jt = (await pick(jamie.person, "fox")).token; s = await state({ p_tok: jt }); assert.equal(s.me.cost, 1500); assert.equal(s.admin, false); await bad(pick(jamie.person, "owl"), /already playing/); await bad(pick("00000000-0000-0000-0000-000000000000", "owl"), /isn't on the list/);
assert.equal((await rpc("sq_back", { p_code: code, p_player: (await called("Jamie F")).player })).token, jt); await rpc("sq_back", { p_code: code, p_player: (await called("New P")).player });
await bad(rpc("sq_back", { p_code: code, p_player: (await called("Chris H")).player }), /Use another phone/); await admin("lock"); await bad(pick((await called("Taylor R")).person, "owl"), /locked/);
assert.equal((await rpc("sq_back", { p_code: code, p_player: (await called("Jamie F")).player })).token, jt); await db.query("drop table public.people"); assert.equal((await list()).length, 3); ok("names from the Bingo list; players get back in by name, admins don't");

// "I already paid" is only a claim until an admin confirms it. (Bingo's table is gone by now, so this also covers running without it.)
code = await make(); const lee = await join("Morgan", "Lee", "owl", 3), said = (on, t = lee) => rpc("sq_said", { p_code: code, p_tok: t, p_on: on }), myself = async () => (await state({ p_tok: lee })).me;
await bad(said(true, "x"), /Join/); await said(true); assert.equal((await myself()).said, 1500); assert.equal((await myself()).paid, 0); assert.ok(!("said" in (await state()).players[0])); assert.equal((await state({ p_host: host })).players[0].said, 1500);
await rpc("sq_add", { p_code: code, p_tok: lee, p_n: 1 }); s = await myself(); assert.equal(s.cost - s.said, 500); await said(false); assert.equal((await myself()).said, 0); await said(true); const leeId = (await myself()).id;
await bad(rpc("sq_admin", { p_code: code, p_tok: lee, p_host: null, p_do: "names", p_args: {} }), /Only admins/); await admin("unsaid", { player: leeId }); assert.equal((await myself()).said, 0);
await said(true); await admin("paid", { player: leeId, on: true }); assert.equal((await myself()).paid, 2000); await admin("paid", { player: leeId, on: false }); s = await myself(); assert.deepEqual([s.paid, s.said], [0, 0]); ok("saying you paid, and the host confirming it");

const saved = async () => (await admin("names")).map((p) => p.name); assert.ok((await saved()).includes("Morgan Lee")); code = await make(); const again2 = await called("Morgan L"); assert.equal(again2.player, null);
const r2 = await rpc("sq_pick", { p_code: code, p_person: again2.person, p_icon: "owl", p_n: 1 }); assert.equal(r2.person, again2.person); assert.equal((await saved()).filter((x) => x === "Morgan Lee").length, 1);
await admin("remove", { player: (await called("Morgan L")).player }); assert.ok((await saved()).includes("Morgan Lee")); // still in the other game
await join("Tpyo", "Name", "fox", 1); assert.ok((await saved()).includes("Tpyo Name")); await admin("remove", { player: (await called("Tpyo N")).player }); assert.ok(!(await saved()).includes("Tpyo Name"));
await admin("forget", { person: again2.person }); assert.ok(!(await saved()).includes("Morgan Lee")); ok("typed names are saved for next time, and can be removed");
await db.end(); console.log("all passed");
