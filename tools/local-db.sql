-- Stand-ins for the Supabase extras, so the real migration runs on a plain local Postgres.
-- ESPN replies come from the test.espn table instead of the internet.
do $$ begin create role anon; exception when duplicate_object then null; end $$;
do $$ begin create role authenticated; exception when duplicate_object then null; end $$;
create schema extensions; grant usage on schema extensions to anon, authenticated;
create extension pgcrypto with schema extensions;
create type extensions.http_response as (status int, content_type text, headers text, content text);
create function extensions.http_set_curlopt(text, text) returns boolean language sql as 'select true';
-- Football Bingo's table, with made-up people.
create table public.people (id uuid primary key default gen_random_uuid(), first text not null, last text not null); alter table public.people enable row level security;
insert into public.people (first, last) values ('Chris', 'Host'), ('Pat', 'Host'), ('Robin', 'Stone'), ('Robin', 'Swift'), ('Jamie', 'Fox'), ('Taylor', 'Reed');
create schema test; create table test.espn (path text primary key, body text not null);
create function extensions.http_get(u text) returns extensions.http_response language sql as $$
  select row(case when b.body is null then 404 else 200 end, '', '', b.body)::extensions.http_response
  from (select 1) x left join test.espn b on b.path = regexp_replace(u, '^.*/nfl/', '') $$;
