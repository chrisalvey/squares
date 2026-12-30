-- The phone makes up its own sign-in key before joining. If the wifi drops and it tries again,
-- it gets its spot back instead of "that name is already playing".
drop function public.sq_join(text, text, text, text, int, text);
create function public.sq_join(p_code text, p_first text, p_last text, p_icon text, p_n int, p_host text default null, p_key text default null) returns jsonb language plpgsql security definer set search_path = '' as $$
declare g squares.games; f text := regexp_replace(trim(coalesce(p_first, '')), '\s+', ' ', 'g'); l text := regexp_replace(trim(coalesce(p_last, '')), '\s+', ' ', 'g'); t text; id bigint; host boolean; col int;
begin
  g := squares.grab(p_code); host := squares.is_host(p_host);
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
revoke all on function public.sq_join(text, text, text, text, int, text, text) from public;
grant execute on function public.sq_join(text, text, text, text, int, text, text) to anon, authenticated;
