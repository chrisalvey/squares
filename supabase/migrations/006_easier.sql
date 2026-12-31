-- "I already paid", and names that stay on the list for next time.

-- What the player says they have paid so far. Only an admin's "Paid" counts as money collected.
alter table squares.players add column said_cents int not null default 0;

-- People who typed their name because they weren't on Football Bingo's list.
create table squares.people (id uuid primary key default gen_random_uuid(), first text not null, last text not null, created_at timestamptz not null default now());
create unique index on squares.people (lower(first), lower(last));
alter table squares.people enable row level security;

-- Everyone who can be chosen: Bingo's list first, then the names typed here.
create function squares.known() returns table (id uuid, first text, last text) language sql stable set search_path = '' as $$
  select b.id, b.first, b.last from squares.bingo_people() b
  union all
  select w.id, w.first, w.last from squares.people w where not exists (select 1 from squares.bingo_people() b where lower(b.first) = lower(w.first) and lower(b.last) = lower(w.last)) $$;

insert into squares.people (first, last) select distinct on (lower(p.first), lower(p.last)) p.first, p.last from squares.players p
  where not exists (select 1 from squares.bingo_people() b where lower(b.first) = lower(p.first) and lower(b.last) = lower(p.last));

create function public.sq_said(p_code text, p_tok text, p_on boolean) returns jsonb language plpgsql security definer set search_path = '' as $$
declare g squares.games; pid bigint;
begin
  g := squares.grab(p_code);
  select id into pid from squares.players where code = g.code and token = p_tok;
  if pid is null then perform squares.oops('Join the game first.'); end if;
  update squares.players set said_cents = case when p_on then (select count(*) * g.price_cents from squares.cells where player_id = pid) else 0 end where id = pid;
  update squares.games set rev = rev + 1 where code = g.code;
  return '{"ok":true}';
end $$;

revoke all on function squares.known(), public.sq_said(text, text, boolean) from public;
grant execute on function public.sq_said(text, text, boolean) to anon, authenticated;

-- The rest are the same functions as before, plus the two features above.
create or replace function public.sq_join(p_code text, p_first text, p_last text, p_icon text, p_n int, p_host text default null, p_key text default null) returns jsonb language plpgsql security definer set search_path = '' as $$
declare g squares.games; f text := regexp_replace(trim(coalesce(p_first, '')), '\s+', ' ', 'g'); l text := regexp_replace(trim(coalesce(p_last, '')), '\s+', ' ', 'g'); t text; id bigint; host boolean; col int; who uuid;
begin
  g := squares.grab(p_code); host := squares.is_admin_name(f, l);
  if p_key is not null and exists (select 1 from squares.players where code = g.code and token = p_key) then return jsonb_build_object('token', p_key); end if;
  if g.locked_at is not null then perform squares.oops('The board is locked, so nobody else can join.'); end if;
  if char_length(f) not between 1 and 20 or char_length(l) not between 1 and 30 then perform squares.oops('Enter your first and last name.'); end if;
  if coalesce(p_icon, '') !~ '^[a-z0-9-]{1,30}$' then perform squares.oops('Pick an icon.'); end if;
  if exists (select 1 from squares.players where code = g.code and lower(first) = lower(f) and lower(last) = lower(l)) then
    perform squares.oops(f || ' ' || l || ' is already playing. If that''s you, ask the host to send you your link.'); end if;
  -- Icons are one per person until they have all been used.
  if exists (select 1 from squares.players where code = g.code and icon = p_icon) and (select count(distinct icon) from squares.players where code = g.code) < 72 then
    perform squares.oops('Someone just took that icon. Pick another one.'); end if;
  select min(i) into col from generate_series(0, 100) i where not exists (select 1 from squares.players where code = g.code and color = i);
  t := case when p_key ~ '^[0-9a-f]{24}$' then p_key else encode(extensions.gen_random_bytes(12), 'hex') end;
  insert into squares.players (code, first, last, icon, color, token, host, admin) values (g.code, f, l, p_icon, col, t, host, host) returning players.id into id;
  perform squares.deal(g.code, id, p_n);
  update squares.games set rev = rev + 1 where code = g.code;
  -- Remember a new name, so it's on the list next time.
  select k.id into who from squares.known() k where lower(k.first) = lower(f) and lower(k.last) = lower(l) limit 1;
  if who is null then insert into squares.people (first, last) values (f, l) returning squares.people.id into who; end if;
  return jsonb_build_object('token', t, 'person', who);
end $$;

create or replace function public.sq_names(p_code text) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare g squares.games; out jsonb;
begin
  select * into g from squares.games where code = upper(trim(p_code));
  if g.code is null then perform squares.oops('No game with that code.'); end if;
  with a as (
    select b.id person, p.id player, coalesce(p.first, b.first) f, coalesce(p.last, b.last) l, coalesce(p.admin, false) admin
    from squares.known() b full join (select * from squares.players where code = g.code) p on lower(p.first) = lower(b.first) and lower(p.last) = lower(b.last)),
  n as (
    -- As many letters of the last name as it takes to tell two people apart.
    select a.*, f || ' ' || left(l, (select min(k) from generate_series(1, char_length(a.l)) k where k = char_length(a.l) or not exists (
      select 1 from a o where lower(o.f) = lower(a.f) and lower(o.l) <> lower(a.l) and lower(left(o.l, k)) = lower(left(a.l, k))))) name from a)
  select coalesce(jsonb_agg(jsonb_build_object('person', person, 'player', player, 'name', name, 'admin', admin) order by lower(name)), '[]') into out from n;
  return out;
end $$;

create or replace function public.sq_pick(p_code text, p_person uuid, p_icon text, p_n int, p_key text default null) returns jsonb language plpgsql security definer set search_path = '' as $$
declare f text; l text;
begin
  select b.first, b.last into f, l from squares.known() b where b.id = p_person;
  if f is null then perform squares.oops('That name isn''t on the list any more. Choose your name again.'); end if;
  return public.sq_join(p_code, f, l, p_icon, p_n, null, p_key);
end $$;

create or replace function public.sq_state(p_code text, p_tok text default null, p_host text default null, p_rev bigint default null) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare g squares.games; me squares.players; adm boolean; out jsonb;
begin
  select * into g from squares.games where code = upper(trim(p_code));
  if g.code is null then perform squares.oops('No game with that code.'); end if;
  if g.rev = p_rev then return jsonb_build_object('same', true, 'checked', g.checked_at, 'now', now()); end if;
  if p_tok is not null then select * into me from squares.players where token = p_tok and code = g.code; end if;
  adm := squares.runs(p_host, g.owner) or coalesce(me.admin, false);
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
    'players', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', short, 'icon', icon, 'color', color, 'n', n, 'admin', admin)
      || case when adm then jsonb_build_object('full', first || ' ' || last, 'cost', n * g.price_cents, 'paid', paid_cents, 'said', said_cents) else '{}' end order by id), '[]') from p),
    'me', case when me.id is not null then (select jsonb_build_object('id', id, 'cost', n * g.price_cents, 'paid', paid_cents, 'said', said_cents) from p where id = me.id) end,
    'admin', adm) into out;
  return out;
end $$;

create or replace function public.sq_admin(p_code text, p_tok text, p_host text, p_do text, p_args jsonb default '{}') returns jsonb language plpgsql security definer set search_path = '' as $$
declare g squares.games; adm boolean; pl squares.players; m jsonb; k int; gap boolean := false;
begin
  g := squares.grab(p_code);
  adm := squares.runs(p_host, g.owner) or exists (select 1 from squares.players where code = g.code and token = p_tok and admin);
  if not adm then perform squares.oops('Only admins can do that.'); end if;
  if p_args ? 'player' then
    select * into pl from squares.players where code = g.code and id = (p_args->>'player')::bigint;
    if pl.id is null then perform squares.oops('That player is no longer in the game.'); end if;
  elsif p_do in ('add', 'drop', 'remove', 'paid', 'unsaid', 'link') then perform squares.oops('Choose a player.');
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
      delete from squares.players where id = pl.id;
      -- A name typed by mistake shouldn't stay on the list. Keep it if they have played another game.
      delete from squares.people w where lower(w.first) = lower(pl.first) and lower(w.last) = lower(pl.last)
        and not exists (select 1 from squares.players o where lower(o.first) = lower(pl.first) and lower(o.last) = lower(pl.last));
    when 'paid' then
      update squares.players set paid_cents = case when (p_args->>'on')::boolean then (select count(*) * g.price_cents from squares.cells where player_id = pl.id) else 0 end,
        said_cents = case when (p_args->>'on')::boolean then said_cents else 0 end where id = pl.id;
    when 'unsaid' then update squares.players set said_cents = 0 where id = pl.id;
    when 'names' then return (select coalesce(jsonb_agg(jsonb_build_object('id', w.id, 'name', w.first || ' ' || w.last) order by lower(w.first), lower(w.last)), '[]') from squares.people w);
    when 'forget' then delete from squares.people where id = (p_args->>'person')::uuid;
    when 'link' then return jsonb_build_object('token', pl.token);
    when 'score' then
      m := p_args->'manual';
      if jsonb_typeof(m->'q') is distinct from 'array' or jsonb_array_length(m->'q') <> 4 or not squares.good_score(m->'cur') then perform squares.oops('Check the scores and try again.'); end if;
      for k in 0..3 loop
        if not squares.good_score(m->'q'->k) then perform squares.oops('Check the scores and try again.'); end if;
        if jsonb_typeof(m->'q'->k) = 'null' then gap := true; elsif gap then perform squares.oops('Fill in the earlier quarters first.'); end if;
      end loop;
      update squares.games set manual = jsonb_build_object('q', m->'q', 'cur', m->'cur') where code = g.code;
    when 'delete' then delete from squares.games where code = g.code; return '{"ok":true}';
    when 'auto' then update squares.games set manual = null where code = g.code;
    else perform squares.oops('Unknown action.');
  end case;
  update squares.games set rev = rev + 1 where code = g.code;
  return '{"ok":true}';
end $$;
