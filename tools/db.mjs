// Shared by the test and the local preview: a fresh local database plus a fake ESPN.
// Set PGURL to any Postgres you don't mind using, for example postgres://postgres@localhost:5432/postgres
import fs from "node:fs"; import pg from "pg";
const here = new URL("..", import.meta.url).pathname, url = process.env.PGURL || "postgres://postgres@localhost:5432/postgres";
export async function fresh(name) {
  const root = new pg.Client(url); await root.connect();
  await root.query(`drop database if exists ${name} with (force)`); await root.query(`create database ${name}`); await root.end();
  const u = new URL(url); u.pathname = "/" + name; const db = new pg.Pool({ connectionString: u.href });
  await db.query(fs.readFileSync(here + "tools/local-db.sql", "utf8")); for (const f of ["001_squares", "003_join_retry", "004_admins_by_name", "005_name_list", "006_easier"]) await db.query(fs.readFileSync(`${here}supabase/migrations/${f}.sql`, "utf8")); // 002 only sets the timer
  await db.query(`insert into squares.config values ('admins', '["chris host", "pat host"]')`);
  const espn = (path, body) => db.query("insert into test.espn values ($1,$2) on conflict (path) do update set body=excluded.body", [path, JSON.stringify(body)]);
  // Call a public function the way the website does: as the "anon" role, with named arguments.
  const rpc = async (fn, args = {}) => {
    if (!/^sq_[a-z]+$/.test(fn)) throw new Error("bad function");
    const k = Object.keys(args).filter((x) => /^p_[a-z]+$/.test(x)), c = await db.connect();
    try {
      await c.query("set role anon");
      return (await c.query(`select public.${fn}(${k.map((x, i) => `${x} => $${i + 1}`).join(",")}) r`, k.map((x) => (args[x] && typeof args[x] === "object" && !Array.isArray(args[x]) ? JSON.stringify(args[x]) : args[x])))).rows[0].r;
    } finally { await c.query("reset role").catch(() => {}); c.release(); }
  };
  const tick = async () => { await db.query("update squares.games set checked_at = now() - interval '1 hour'"); await db.query("select squares.tick()"); };
  return { db, espn, rpc, tick };
}
// A fake ESPN event. q = points scored in each period so far, as [away, home].
export function event({ id = "999", date = new Date().toISOString(), state = "pre", period = 0, name = "", detail = "", clock = "", q = [], away = ["DEN", "Broncos", "0a2343", "fc4c02"], home = ["NE", "Patriots", "002a5c", "c60c30"], done = state === "post", note = "" }) {
  const side = (t, i, h) => ({ homeAway: h, score: String(q.reduce((s, x) => s + x[i], 0)), linescores: q.map((x) => ({ value: x[i] })), team: { abbreviation: t[0], shortDisplayName: t[1], color: t[2], alternateColor: t[3], logo: null } });
  return { id, date, status: { period, displayClock: clock, type: { state, name, completed: done, shortDetail: detail } }, competitions: [{ notes: note ? [{ headline: note }] : [], competitors: [side(home, 1, "home"), side(away, 0, "away")] }] };
}
