-- Choose your name from a list instead of typing it. The list is Football Bingo's people (public.people, same project),
-- read live so both games stay in step, plus anyone already in this game. Others only ever see "Chris A".
create function squares.bingo_people() returns table (id uuid, first text, last text) language plpgsql stable set search_path = '' as $$
begin
  if to_regclass('public.people') is null then return; end if; -- Squares also works without Bingo
  return query select p.id, regexp_replace(trim(p.first), '\s+', ' ', 'g'), regexp_replace(trim(p.last), '\s+', ' ', 'g') from public.people p
    where char_length(trim(p.first)) between 1 and 20 and char_length(trim(p.last)) between 1 and 30;
end $$;

-- person: their Bingo id. player: their id in this game, if they have joined it.
create function public.sq_names(p_code text) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare g squares.games; out jsonb;
begin
  select * into g from squares.games where code = upper(trim(p_code));
  if g.code is null then perform squares.oops('No game with that code.'); end if;
  with a as (
    select b.id person, p.id player, coalesce(p.first, b.first) f, coalesce(p.last, b.last) l, coalesce(p.admin, false) admin
    from squares.bingo_people() b full join (select * from squares.players where code = g.code) p on lower(p.first) = lower(b.first) and lower(p.last) = lower(b.last)),
  n as (
    -- As many letters of the last name as it takes to tell two people apart.
    select a.*, f || ' ' || left(l, (select min(k) from generate_series(1, char_length(a.l)) k where k = char_length(a.l) or not exists (
      select 1 from a o where lower(o.f) = lower(a.f) and lower(o.l) <> lower(a.l) and lower(left(o.l, k)) = lower(left(a.l, k))))) name from a)
  select coalesce(jsonb_agg(jsonb_build_object('person', person, 'player', player, 'name', name, 'admin', admin) order by lower(name)), '[]') into out from n;
  return out;
end $$;

-- Join as someone on the Bingo list. sq_join does all the checking.
create function public.sq_pick(p_code text, p_person uuid, p_icon text, p_n int, p_key text default null) returns jsonb language plpgsql security definer set search_path = '' as $$
declare f text; l text;
begin
  select b.first, b.last into f, l from squares.bingo_people() b where b.id = p_person;
  if f is null then perform squares.oops('That name isn''t on the list any more. Choose your name again.'); end if;
  return public.sq_join(p_code, f, l, p_icon, p_n, null, p_key);
end $$;

-- Back in on another phone by choosing your name. This is a game among friends, so a name is enough for players.
-- Admins can lock and delete games, so they still need the code from "Use another phone".
create function public.sq_back(p_code text, p_player bigint) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare p squares.players;
begin
  select * into p from squares.players where code = upper(trim(p_code)) and id = p_player;
  if p.id is null then perform squares.oops('That player is no longer in the game.'); end if;
  if p.admin then perform squares.oops('Admins sign in with the code from "Use another phone".'); end if;
  return jsonb_build_object('token', p.token);
end $$;

revoke all on function squares.bingo_people(), public.sq_names(text), public.sq_pick(text, uuid, text, int, text), public.sq_back(text, bigint) from public;
grant execute on function public.sq_names(text), public.sq_pick(text, uuid, text, int, text), public.sq_back(text, bigint) to anon, authenticated;
