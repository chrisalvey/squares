-- Football Squares. Everything lives in its own "squares" schema, which the public API cannot see.
-- Phones and the TV only ever call the public.sq_* functions at the bottom of this file.
create schema squares;
revoke all on schema squares from public;

create table squares.config (key text primary key, value jsonb not null);          -- host passcode hash, schedule cache
create table squares.sessions (token_hash text primary key, created_at timestamptz not null default now()); -- signed-in host devices
create table squares.games (
  code text primary key, name text not null check (char_length(name) between 1 and 40),
  price_cents int not null check (price_cents between 0 and 100000),
  payouts int[] not null check (array_length(payouts, 1) = 4 and payouts[1] + payouts[2] + payouts[3] + payouts[4] = 100 and 0 <= all (payouts)),
  event_id text not null, kickoff timestamptz not null,
  info jsonb not null,                       -- live game data from ESPN
  manual jsonb,                              -- scores typed in by an admin; replaces ESPN while set
  cols int[], rows int[], locked_at timestamptz, -- digits: away team across the top, home team down the side
  rev bigint not null default 1, final boolean not null default false,
  checked_at timestamptz not null default now(), created_at timestamptz not null default now()
);
create table squares.players (
  id bigint generated always as identity primary key,
  code text not null references squares.games on delete cascade,
  first text not null, last text not null, icon text not null, color int not null,
  token text not null unique, host boolean not null default false, admin boolean not null default false,
  paid_cents int not null default 0, created_at timestamptz not null default now()
);
create unique index players_name on squares.players (code, lower(first), lower(last));
create table squares.cells (
  code text not null references squares.games on delete cascade,
  idx int not null check (idx between 0 and 99),   -- row * 10 + column
  player_id bigint not null references squares.players on delete cascade,
  n bigint generated always as identity, primary key (code, idx)
);
create index cells_player on squares.cells (player_id);
alter table squares.config enable row level security;
alter table squares.sessions enable row level security;
alter table squares.games enable row level security;
alter table squares.players enable row level security;
alter table squares.cells enable row level security;

/* ---------- helpers ---------- */
create function squares.hash(t text) returns text language sql immutable set search_path = '' as
$$ select encode(sha256(convert_to(t, 'UTF8')), 'hex') $$;
create function squares.is_host(p_host text) returns boolean language sql stable set search_path = '' as
$$ select p_host is not null and exists (select 1 from squares.sessions where token_hash = squares.hash(p_host)) $$;
create function squares.shuffled() returns int[] language sql volatile set search_path = '' as
$$ select array_agg(d order by r) from (select d, gen_random_uuid() r from generate_series(0, 9) d) x $$;
create function squares.oops(m text) returns void language plpgsql set search_path = '' as
$$ begin raise exception '%', m using errcode = 'P0001'; end $$;

-- ESPN's free, unofficial score feed.
create function squares.espn(path text) returns jsonb language plpgsql security definer set search_path = '' as $$
declare r extensions.http_response;
begin
  if path !~ '^scoreboard(/\d+)?(\?[a-z0-9=&]+)?$' then raise exception 'bad path'; end if;
  perform extensions.http_set_curlopt('CURLOPT_TIMEOUT_MS', '7000');
  r := extensions.http_get('https://site.api.espn.com/apis/site/v2/sports/football/nfl/' || path);
  if r.status <> 200 then raise exception 'ESPN %', r.status; end if;
  return r.content::jsonb;
end $$;

-- Boil one ESPN event down to what the game needs. "prev" keeps quarter scores ESPN has briefly dropped.
create function squares.parse(e jsonb, prev jsonb default null) returns jsonb language plpgsql stable set search_path = '' as $$
declare
  c jsonb := e->'competitions'->0; st jsonb := coalesce(e->'status', c->'status'); ty jsonb := st->'type';
  h jsonb; a jsonb; per int := coalesce((st->>'period')::int, 0); state text := ty->>'state';
  resting boolean := (ty->>'name') in ('STATUS_END_PERIOD', 'STATUS_HALFTIME');
  q jsonb := '[]'; i int; hs int; vs int;
begin
  select t into h from jsonb_array_elements(c->'competitors') t where t->>'homeAway' = 'home';
  select t into a from jsonb_array_elements(c->'competitors') t where t->>'homeAway' = 'away';
  if h is null or a is null or state is null then raise exception 'unreadable ESPN event'; end if;
  for i in 1..3 loop
    if state = 'pre' or per < i or (per = i and state <> 'post' and not resting) then q := q || 'null'::jsonb; continue; end if;
    if per = i then vs := (a->>'score')::int; hs := (h->>'score')::int;
    elsif jsonb_array_length(coalesce(a->'linescores', '[]')) >= i and jsonb_array_length(coalesce(h->'linescores', '[]')) >= i then
      select sum((x->>'value')::numeric)::int into vs from jsonb_array_elements(a->'linescores') with ordinality t(x, n) where n <= i;
      select sum((x->>'value')::numeric)::int into hs from jsonb_array_elements(h->'linescores') with ordinality t(x, n) where n <= i;
    else q := q || jsonb_build_array(prev->'q'->(i - 1)); continue; end if;
    q := q || jsonb_build_array(jsonb_build_array(vs, hs));
  end loop;
  -- A postponed or cancelled game is "post" but was never finished, so nobody wins the final.
  q := q || jsonb_build_array(case when state = 'post' and coalesce((ty->>'completed')::boolean, false) then jsonb_build_array((a->>'score')::int, (h->>'score')::int) end);
  return jsonb_build_object('state', state, 'period', per, 'clock', st->>'displayClock', 'detail', ty->>'shortDetail', 'resting', resting,
    'tbd', (ty->>'shortDetail') = 'TBD', 'note', c->'notes'->0->>'headline', 'q', q, 'away', squares.team(a), 'home', squares.team(h));
end $$;
create function squares.team(t jsonb) returns jsonb language sql immutable set search_path = '' as $$
  select jsonb_build_object('abbr', t->'team'->>'abbreviation', 'name', coalesce(t->'team'->>'shortDisplayName', t->'team'->>'displayName'),
    'logo', t->'team'->>'logo', 'color', t->'team'->>'color', 'alt', t->'team'->>'alternateColor', 'score', coalesce((t->>'score')::int, 0)) $$;

-- The scores that count right now: what an admin typed in, or ESPN's.
create function squares.live(g squares.games) returns jsonb language plpgsql stable set search_path = '' as $$
declare i jsonb := g.info; m jsonb := g.manual; last int := 0; k int; cur jsonb;
begin
  if m is null then return i || '{"manual":false}'; end if;
  for k in 1..4 loop if jsonb_typeof(m->'q'->(k - 1)) = 'array' then last := k; end if; end loop;
  cur := case when last = 4 then m->'q'->3 when jsonb_typeof(m->'cur') = 'array' then m->'cur' when last > 0 then m->'q'->(last - 1) else '[0,0]'::jsonb end;
  return i || jsonb_build_object('manual', true, 'q', m->'q', 'resting', false, 'clock', null,
    'state', case when last = 4 then 'post' else 'in' end, 'period', least(last + 1, 4),
    'detail', case when last = 4 then 'Final' else (array['1st quarter', '2nd quarter', '3rd quarter', '4th quarter'])[last + 1] end,
    'away', (i->'away') || jsonb_build_object('score', cur->0), 'home', (i->'home') || jsonb_build_object('score', cur->1));
end $$;

-- Which square a score lands on. Null until the digits are drawn.
create function squares.square(g squares.games, away int, home int) returns int language sql immutable set search_path = '' as
$$ select (array_position(g.rows, home % 10) - 1) * 10 + array_position(g.cols, away % 10) - 1 $$;

-- Every payout, finished or not. An unsold winning square rolls its money to the next quarter;
-- an unsold final goes to whoever won the most recent quarter.
create function squares.results(g squares.games) returns jsonb language plpgsql stable set search_path = '' as $$
declare
  l jsonb := squares.live(g); pot bigint; carry bigint := 0; amt bigint; spent bigint := 0; base bigint;
  q int; s jsonb; sq int; own bigint; lastwin bigint; upto bigint; out jsonb := '[]'; nowq int;
begin
  select count(*) * g.price_cents into pot from squares.cells where code = g.code;
  if l->>'state' = 'in' then nowq := least((l->>'period')::int + case when (l->>'resting')::boolean then 1 else 0 end, 4); end if;
  for q in 1..4 loop
    base := case when q = 4 then pot - spent else pot * g.payouts[q] / 100 end; spent := spent + base;
    amt := base + carry; s := l->'q'->(q - 1); sq := null; own := null; upto := null;
    if jsonb_typeof(s) = 'array' then
      sq := squares.square(g, (s->>0)::int, (s->>1)::int);
      if sq is not null then
        select player_id into own from squares.cells where code = g.code and idx = sq;
        if own is not null then upto := own; lastwin := own; carry := 0;
        elsif q < 4 then carry := amt;
        else upto := lastwin; end if;
      end if;
    end if;
    out := out || jsonb_build_object('q', q, 'pct', g.payouts[q], 'score', s, 'idx', sq, 'owner', own, 'to', upto, 'cents', amt, 'extra', amt - base,
      'done', jsonb_typeof(s) = 'array', 'now', coalesce(q = nowq, false));
  end loop;
  return out;
end $$;

-- Give a player random free squares. The caller must hold the row lock on the game.
create function squares.deal(p_code text, p_player bigint, p_n int) returns void language plpgsql set search_path = '' as $$
declare free int;
begin
  if p_n is null or p_n < 1 then perform squares.oops('Choose at least 1 square.'); end if;
  select 100 - count(*) into free from squares.cells where code = p_code;
  if free = 0 then perform squares.oops('The board is full.'); end if;
  if p_n > free then perform squares.oops(format('Only %s square%s left.', free, case when free = 1 then ' is' else 's are' end)); end if;
  insert into squares.cells (code, idx, player_id)
    select p_code, i, p_player from generate_series(0, 99) i
    where not exists (select 1 from squares.cells c where c.code = p_code and c.idx = i) order by gen_random_uuid() limit p_n;
end $$;

-- Lock the game row so two people joining at once can't collide.
create function squares.grab(p_code text) returns squares.games language plpgsql set search_path = '' as $$
declare g squares.games;
begin
  select * into g from squares.games where code = upper(trim(p_code)) for update;
  if g.code is null then perform squares.oops('No game with that code.'); end if;
  return g;
end $$;

/* ---------- score updates ---------- */
create function squares.tick() returns void language plpgsql security definer set search_path = '' as $$
declare g squares.games; e jsonb; n jsonb; k timestamptz; fin boolean; s jsonb; evs jsonb; yr text; ty int; wk int; part text; got jsonb := '{}';
begin
  -- The list of games a host can choose from: this week, next week and the Super Bowl.
  select value into s from squares.config where key = 'schedule';
  if s is null or (s->>'at')::timestamptz < now() - interval '3 hours' then
    begin
      e := squares.espn('scoreboard'); evs := e->'events'; yr := e->'season'->>'year'; ty := (e->'season'->>'type')::int; wk := (e->'week'->>'number')::int;
      foreach part in array array[case when ty = 2 and wk < 18 then '2&week=' || wk + 1 when ty = 2 then '3&week=1' when ty = 3 and wk < 3 then '3&week=' || wk + 1 end, '3&week=4'] loop
        -- One missing week shouldn't empty the whole list.
        begin if part is not null then evs := evs || coalesce(squares.espn('scoreboard?dates=' || yr || '&seasontype=' || part)->'events', '[]'); end if;
        exception when others then raise warning 'squares schedule %: %', part, sqlerrm; end;
      end loop;
      insert into squares.config values ('schedule', jsonb_build_object('at', now(), 'games', (
        select jsonb_agg(ev order by ev->>'kickoff', ev->>'id') from (
          select distinct on (x->>'id') jsonb_build_object('id', x->>'id', 'kickoff', x->>'date') || squares.parse(x) ev from jsonb_array_elements(evs) x
          where x->'competitions'->0->'notes'->0->>'headline' ilike 'super bowl%' or not x @> '{"competitions":[{"competitors":[{"team":{"abbreviation":"TBD"}}]}]}') y)))
      on conflict (key) do update set value = excluded.value;
    exception when others then
      raise warning 'squares schedule: %', sqlerrm;
      -- Try again in 10 minutes, keeping the old list.
      insert into squares.config values ('schedule', jsonb_build_object('at', now() - interval '170 minutes', 'games', '[]'::jsonb))
      on conflict (key) do update set value = squares.config.value || jsonb_build_object('at', now() - interval '170 minutes');
    end;
  end if;
  -- Fetch everything before updating anything, so a slow reply never holds a lock that blocks someone joining.
  for g in select * from squares.games where not final and
    ((kickoff < now() + interval '10 minutes' and checked_at < now() - interval '10 seconds') or checked_at < now() - interval '30 minutes') loop
    begin got := got || jsonb_build_object(g.code, squares.espn('scoreboard/' || g.event_id));
    exception when others then raise warning 'squares %: %', g.code, sqlerrm; end;
  end loop;
  for g in select * from squares.games where got ? code loop
    begin
      e := got->g.code; n := squares.parse(e, g.info); k := (e->>'date')::timestamptz;
      -- Ignore a half-empty reply that would rewind a game in progress.
      if g.info->>'state' <> 'pre' and n->>'state' = 'pre' and k < now() then continue; end if;
      -- Keep checking for 20 minutes after the end in case ESPN corrects something.
      if n->>'state' = 'post' then n := n || jsonb_build_object('over', coalesce(g.info->>'over', now()::text)); end if;
      fin := n->>'state' = 'post' and (n->>'over')::timestamptz < now() - interval '20 minutes';
      update squares.games set info = n, kickoff = k, final = fin, checked_at = now(),
        rev = rev + case when info is distinct from n or kickoff <> k then 1 else 0 end where code = g.code;
    exception when others then raise warning 'squares %: %', g.code, sqlerrm; end;
  end loop;
end $$;

/* ---------- what phones and the TV can call ---------- */
create function public.sq_login(p_pass text) returns jsonb language plpgsql security definer set search_path = '' as $$
declare h text; t text;
begin
  select value #>> '{}' into h from squares.config where key = 'passcode';
  if h is null or extensions.crypt(lower(regexp_replace(trim(coalesce(p_pass, '')), '[\s-]+', '-', 'g')), h) <> h then
    perform pg_sleep(1); perform squares.oops('That passcode isn''t right.'); end if;
  t := encode(extensions.gen_random_bytes(24), 'hex');
  insert into squares.sessions values (squares.hash(t));
  return jsonb_build_object('host', t);
end $$;

create function public.sq_home(p_host text) returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not squares.is_host(p_host) then perform squares.oops('Sign in as host first.'); end if;
  return jsonb_build_object(
    'schedule', (select coalesce(jsonb_agg(x), '[]') from squares.config c, jsonb_array_elements(c.value->'games') x where c.key = 'schedule' and (x->>'kickoff')::timestamptz > now() - interval '5 hours'),
    'games', (select coalesce(jsonb_agg(jsonb_build_object('code', code, 'name', name, 'away', info->'away'->>'name', 'home', info->'home'->>'name', 'kickoff', kickoff, 'locked', locked_at is not null,
      'sold', (select count(*) from squares.cells c where c.code = g.code)) order by created_at desc), '[]') from squares.games g));
end $$;

create function public.sq_create(p_host text, p_event text, p_name text, p_price int, p_payouts int[]) returns jsonb language plpgsql security definer set search_path = '' as $$
declare ev jsonb; c text; abc text := 'ABCDEFGHJKMNPQRSTUVWXYZ'; i int; b bytea;
begin
  if not squares.is_host(p_host) then perform squares.oops('Sign in as host first.'); end if;
  select x into ev from squares.config k, jsonb_array_elements(k.value->'games') x where k.key = 'schedule' and x->>'id' = p_event;
  if ev is null then perform squares.oops('Choose an NFL game.'); end if;
  if p_price is null or p_price not between 0 and 100000 then perform squares.oops('Enter a price from $0 to $1,000.'); end if;
  if p_payouts is null or array_length(p_payouts, 1) is distinct from 4 or not (0 <= all (p_payouts)) or p_payouts[1] + p_payouts[2] + p_payouts[3] + p_payouts[4] is distinct from 100
    then perform squares.oops('Payouts must add up to 100%.'); end if;
  if char_length(trim(coalesce(p_name, ''))) not between 1 and 40 then perform squares.oops('Give the game a name, up to 40 characters.'); end if;
  loop
    c := ''; b := extensions.gen_random_bytes(4);
    for i in 0..3 loop c := c || substr(abc, get_byte(b, i) % 23 + 1, 1); end loop;
    exit when not exists (select 1 from squares.games where code = c);
  end loop;
  insert into squares.games (code, name, price_cents, payouts, event_id, kickoff, info, checked_at)
    values (c, trim(p_name), p_price, p_payouts, p_event, (ev->>'kickoff')::timestamptz, ev - 'id' - 'kickoff', now() - interval '1 day');
  return jsonb_build_object('code', c);
end $$;

create function public.sq_delete(p_host text, p_code text) returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not squares.is_host(p_host) then perform squares.oops('Sign in as host first.'); end if;
  delete from squares.games where code = p_code;
  return '{"ok":true}';
end $$;

-- Everything a screen needs. Full names, money owed by others and paid status only go to admins.
create function public.sq_state(p_code text, p_tok text default null, p_host text default null, p_rev bigint default null) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare g squares.games; me squares.players; host boolean; adm boolean; out jsonb;
begin
  select * into g from squares.games where code = upper(trim(p_code));
  if g.code is null then perform squares.oops('No game with that code.'); end if;
  if g.rev = p_rev then return jsonb_build_object('same', true, 'checked', g.checked_at, 'now', now()); end if;
  if p_tok is not null then select * into me from squares.players where token = p_tok and code = g.code; end if;
  host := squares.is_host(p_host); adm := host or coalesce(me.admin, false);
  with p as (
    select p.*, (select count(*) from squares.cells c where c.player_id = p.id) n,
      -- "Chris A", or as many more letters as it takes to tell two people apart.
      p.first || ' ' || left(p.last, (select min(k) from generate_series(1, char_length(p.last)) k where k = char_length(p.last) or not exists (
        select 1 from squares.players o where o.code = p.code and o.id <> p.id and lower(o.first) = lower(p.first) and lower(left(o.last, k)) = lower(left(p.last, k))))) short
    from squares.players p where p.code = g.code)
  select jsonb_build_object('rev', g.rev, 'checked', g.checked_at, 'now', now(), 'code', g.code, 'name', g.name, 'price', g.price_cents, 'kickoff', g.kickoff,
    'locked', g.locked_at is not null, 'cols', g.cols, 'rows', g.rows, 'final', g.final, 'live', squares.live(g), 'results', squares.results(g),
    'square', case when g.locked_at is not null and squares.live(g)->>'state' = 'in' then squares.square(g, (squares.live(g)->'away'->>'score')::int, (squares.live(g)->'home'->>'score')::int) end,
    'cells', (select jsonb_agg(c.player_id order by i) from generate_series(0, 99) i left join squares.cells c on c.code = g.code and c.idx = i),
    'players', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', short, 'icon', icon, 'color', color, 'n', n, 'admin', admin, 'host', p.host)
      || case when adm then jsonb_build_object('full', first || ' ' || last, 'cost', n * g.price_cents, 'paid', paid_cents) else '{}' end order by id), '[]') from p),
    'me', case when me.id is not null then (select jsonb_build_object('id', id, 'cost', n * g.price_cents, 'paid', paid_cents) from p where id = me.id) end,
    'admin', adm, 'host', host) into out;
  return out;
end $$;

create function public.sq_join(p_code text, p_first text, p_last text, p_icon text, p_n int, p_host text default null) returns jsonb language plpgsql security definer set search_path = '' as $$
declare g squares.games; f text := regexp_replace(trim(coalesce(p_first, '')), '\s+', ' ', 'g'); l text := regexp_replace(trim(coalesce(p_last, '')), '\s+', ' ', 'g'); t text; id bigint; host boolean; col int;
begin
  g := squares.grab(p_code); host := squares.is_host(p_host);
  if g.locked_at is not null then perform squares.oops('The board is locked, so nobody else can join.'); end if;
  if char_length(f) not between 1 and 20 or char_length(l) not between 1 and 30 then perform squares.oops('Enter your first and last name.'); end if;
  if coalesce(p_icon, '') !~ '^[a-z0-9-]{1,30}$' then perform squares.oops('Pick an icon.'); end if;
  if exists (select 1 from squares.players where code = g.code and lower(first) = lower(f) and lower(last) = lower(l)) then
    perform squares.oops(f || ' ' || l || ' is already playing. If that''s you, ask the host to send you your link.'); end if;
  -- Icons are one per person until they have all been used.
  if exists (select 1 from squares.players where code = g.code and icon = p_icon) and (select count(distinct icon) from squares.players where code = g.code) < 72 then
    perform squares.oops('Someone just took that icon. Pick another one.'); end if;
  select min(i) into col from generate_series(0, 100) i where not exists (select 1 from squares.players where code = g.code and color = i);
  t := encode(extensions.gen_random_bytes(12), 'hex');
  insert into squares.players (code, first, last, icon, color, token, host, admin) values (g.code, f, l, p_icon, col, t, host, host) returning players.id into id;
  perform squares.deal(g.code, id, p_n);
  update squares.games set rev = rev + 1 where code = g.code;
  return jsonb_build_object('token', t);
end $$;

create function public.sq_add(p_code text, p_tok text, p_n int) returns jsonb language plpgsql security definer set search_path = '' as $$
declare g squares.games; pid bigint;
begin
  g := squares.grab(p_code);
  select id into pid from squares.players where code = g.code and token = p_tok;
  if pid is null then perform squares.oops('Join the game first.'); end if;
  if g.locked_at is not null then perform squares.oops('The board is locked, so squares can''t be added.'); end if;
  perform squares.deal(g.code, pid, p_n);
  update squares.games set rev = rev + 1 where code = g.code;
  return '{"ok":true}';
end $$;

create function squares.good_score(s jsonb) returns boolean language sql immutable set search_path = '' as
$$ select s is null or jsonb_typeof(s) = 'null' or s::text ~ '^\[\d{1,3}, \d{1,3}\]$' $$;

create function public.sq_admin(p_code text, p_tok text, p_host text, p_do text, p_args jsonb default '{}') returns jsonb language plpgsql security definer set search_path = '' as $$
declare g squares.games; host boolean := squares.is_host(p_host); adm boolean; pl squares.players; m jsonb; k int; gap boolean := false;
begin
  g := squares.grab(p_code);
  adm := host or exists (select 1 from squares.players where code = g.code and token = p_tok and admin);
  if not adm then perform squares.oops('Only admins can do that.'); end if;
  if p_args ? 'player' then
    select * into pl from squares.players where code = g.code and id = (p_args->>'player')::bigint;
    if pl.id is null then perform squares.oops('That player is no longer in the game.'); end if;
  elsif p_do in ('add', 'drop', 'remove', 'paid', 'admin', 'link') then perform squares.oops('Choose a player.');
  end if;
  if p_do in ('add', 'drop', 'remove') and g.locked_at is not null then perform squares.oops('Reopen the board to change squares.'); end if;
  case p_do
    when 'lock' then
      if g.locked_at is not null then perform squares.oops('The board is already locked.'); end if;
      if not exists (select 1 from squares.cells where code = g.code) then perform squares.oops('Nobody has a square yet.'); end if;
      update squares.games set locked_at = now(), cols = squares.shuffled(), rows = squares.shuffled() where code = g.code;
    when 'reopen' then
      if squares.live(g)->>'state' <> 'pre' then perform squares.oops('The game has started, so the board can''t be reopened.'); end if;
      update squares.games set locked_at = null, cols = null, rows = null where code = g.code;
    when 'add' then perform squares.deal(g.code, pl.id, 1);
    when 'drop' then
      if (select count(*) from squares.cells where player_id = pl.id) < 2 then perform squares.oops('That''s their only square. Remove the player instead.'); end if;
      delete from squares.cells where code = g.code and idx = (select idx from squares.cells where player_id = pl.id order by n desc limit 1);
    when 'remove' then
      if pl.host and not host then perform squares.oops('Only the host can remove the host.'); end if;
      delete from squares.players where id = pl.id;
    when 'paid' then
      update squares.players set paid_cents = case when (p_args->>'on')::boolean then (select count(*) * g.price_cents from squares.cells where player_id = pl.id) else 0 end where id = pl.id;
    when 'admin' then
      if not host then perform squares.oops('Only the host can choose admins.'); end if;
      if pl.host then perform squares.oops('The host is always an admin.'); end if;
      update squares.players set admin = (p_args->>'on')::boolean where id = pl.id;
    when 'link' then
      if pl.admin and not host then perform squares.oops('Only the host can get an admin''s link.'); end if;
      return jsonb_build_object('token', pl.token);
    when 'score' then
      m := p_args->'manual';
      if jsonb_typeof(m->'q') is distinct from 'array' or jsonb_array_length(m->'q') <> 4 or not squares.good_score(m->'cur') then perform squares.oops('Check the scores and try again.'); end if;
      for k in 0..3 loop
        if not squares.good_score(m->'q'->k) then perform squares.oops('Check the scores and try again.'); end if;
        if jsonb_typeof(m->'q'->k) = 'null' then gap := true; elsif gap then perform squares.oops('Fill in the earlier quarters first.'); end if;
      end loop;
      update squares.games set manual = jsonb_build_object('q', m->'q', 'cur', m->'cur') where code = g.code;
    when 'auto' then update squares.games set manual = null where code = g.code;
    else perform squares.oops('Unknown action.');
  end case;
  update squares.games set rev = rev + 1 where code = g.code;
  return '{"ok":true}';
end $$;

-- Lock everything down, then open only the public entry points.
revoke all on all functions in schema squares from public;
do $$ declare f text; begin
  foreach f in array array['sq_login(text)', 'sq_home(text)', 'sq_create(text,text,text,int,int[])', 'sq_delete(text,text)', 'sq_state(text,text,text,bigint)',
    'sq_join(text,text,text,text,int,text)', 'sq_add(text,text,int)', 'sq_admin(text,text,text,text,jsonb)'] loop
    execute format('revoke all on function public.%s from public', f);
    execute format('grant execute on function public.%s to anon, authenticated', f);
  end loop;
end $$;
