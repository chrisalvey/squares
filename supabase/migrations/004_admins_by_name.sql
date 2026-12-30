-- No passcode. The people named in squares.config 'admins' (lowercase "first last") can start games, and are
-- admins of any game they join. Names can be typed by anyone, so a typed name alone never opens an existing game:
-- a game answers only to the phone that created it and to admins who have joined it. A name can join a game once.
alter table squares.games add column owner text;                               -- the session that created it
alter table squares.sessions add column every_game boolean not null default false;
update squares.sessions set every_game = true;                                 -- phones that signed in with the old passcode
delete from squares.config where key = 'passcode';
create function squares.is_admin_name(f text, l text) returns boolean language sql stable set search_path = '' as
$$ select exists (select 1 from squares.config where key = 'admins' and value ? lower(regexp_replace(trim(coalesce(f, '')) || ' ' || trim(coalesce(l, '')), '\s+', ' ', 'g'))) $$;
create function squares.runs(p_host text, p_owner text) returns boolean language sql stable set search_path = '' as
$$ select p_host is not null and exists (select 1 from squares.sessions where token_hash = squares.hash(p_host) and (every_game or token_hash = p_owner)) $$;
revoke all on function squares.is_admin_name(text, text), squares.runs(text, text) from public;
drop function public.sq_login(text); drop function public.sq_delete(text, text);

create function public.sq_host(p_first text, p_last text) returns jsonb language plpgsql security definer set search_path = '' as $$
declare t text := encode(extensions.gen_random_bytes(24), 'hex');
begin
  if not squares.is_admin_name(p_first, p_last) then perform squares.oops('Only the hosts can start a game.'); end if;
  insert into squares.sessions values (squares.hash(t));
  return jsonb_build_object('host', t);
end $$;
revoke all on function public.sq_host(text, text) from public;
grant execute on function public.sq_host(text, text) to anon, authenticated;

create or replace function public.sq_home(p_host text) returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not squares.is_host(p_host) then perform squares.oops('Sign in as host first.'); end if;
  return jsonb_build_object(
    'schedule', (select coalesce(jsonb_agg(x), '[]') from squares.config c, jsonb_array_elements(c.value->'games') x where c.key = 'schedule' and (x->>'kickoff')::timestamptz > now() - interval '5 hours'),
    'games', (select coalesce(jsonb_agg(jsonb_build_object('code', code, 'name', name, 'away', info->'away'->>'name', 'home', info->'home'->>'name', 'kickoff', kickoff, 'locked', locked_at is not null,
      'sold', (select count(*) from squares.cells c where c.code = g.code)) order by created_at desc), '[]') from squares.games g where squares.runs(p_host, g.owner)));
end $$;

create or replace function public.sq_create(p_host text, p_event text, p_name text, p_price int, p_payouts int[]) returns jsonb language plpgsql security definer set search_path = '' as $$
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
  insert into squares.games (code, name, price_cents, payouts, event_id, kickoff, info, checked_at, owner)
    values (c, trim(p_name), p_price, p_payouts, p_event, (ev->>'kickoff')::timestamptz, ev - 'id' - 'kickoff', now() - interval '1 day', squares.hash(p_host));
  return jsonb_build_object('code', c);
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
      || case when adm then jsonb_build_object('full', first || ' ' || last, 'cost', n * g.price_cents, 'paid', paid_cents) else '{}' end order by id), '[]') from p),
    'me', case when me.id is not null then (select jsonb_build_object('id', id, 'cost', n * g.price_cents, 'paid', paid_cents) from p where id = me.id) end,
    'admin', adm) into out;
  return out;
end $$;

create or replace function public.sq_join(p_code text, p_first text, p_last text, p_icon text, p_n int, p_host text default null, p_key text default null) returns jsonb language plpgsql security definer set search_path = '' as $$
declare g squares.games; f text := regexp_replace(trim(coalesce(p_first, '')), '\s+', ' ', 'g'); l text := regexp_replace(trim(coalesce(p_last, '')), '\s+', ' ', 'g'); t text; id bigint; host boolean; col int;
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
  return jsonb_build_object('token', t);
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
  elsif p_do in ('add', 'drop', 'remove', 'paid', 'link') then perform squares.oops('Choose a player.');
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
    when 'remove' then delete from squares.players where id = pl.id;
    when 'paid' then
      update squares.players set paid_cents = case when (p_args->>'on')::boolean then (select count(*) * g.price_cents from squares.cells where player_id = pl.id) else 0 end where id = pl.id;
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
