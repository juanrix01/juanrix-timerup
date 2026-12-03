-- JuanRix Timer: multi-user migration
-- Run this in Supabase SQL Editor. Keeps the existing stream_timer table intact.

create table if not exists public.user_stream_timers (
  user_id uuid primary key references auth.users(id) on delete cascade,
  seconds bigint not null default 0 check (seconds >= 0),
  running boolean not null default false,
  updated_at timestamptz not null default now(),
  overlay_token text not null unique default replace(gen_random_uuid()::text, '-', '')
);

alter table public.user_stream_timers enable row level security;

grant select, insert, update on public.user_stream_timers to authenticated;

drop policy if exists "Users can read own timer" on public.user_stream_timers;
create policy "Users can read own timer"
on public.user_stream_timers for select
to authenticated
using (auth.uid() = user_id);

drop policy if exists "Users can create own timer" on public.user_stream_timers;
create policy "Users can create own timer"
on public.user_stream_timers for insert
to authenticated
with check (auth.uid() = user_id);

drop policy if exists "Users can update own timer" on public.user_stream_timers;
create policy "Users can update own timer"
on public.user_stream_timers for update
to authenticated
using (auth.uid() = user_id)
with check (auth.uid() = user_id);

-- Automatically create an independent timer whenever someone registers.
create or replace function public.create_user_stream_timer()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.user_stream_timers (user_id)
  values (new.id)
  on conflict (user_id) do nothing;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created_stream_timer on auth.users;
create trigger on_auth_user_created_stream_timer
after insert on auth.users
for each row execute procedure public.create_user_stream_timer();

-- Migrate the existing owner's timer (id=1) without deleting or changing it.
insert into public.user_stream_timers (user_id, seconds, running, updated_at)
select
  'b5a8e7c1-aec8-478c-8987-f1f6ea22b21e'::uuid,
  seconds,
  running,
  updated_at
from public.stream_timer
where id = 1
on conflict (user_id) do nothing;

-- Public overlay reads exactly one timer by its unguessable token.
-- Anonymous visitors cannot SELECT the underlying table.
create or replace function public.get_public_stream_timer(p_overlay_token text)
returns table (
  seconds bigint,
  running boolean,
  updated_at timestamptz
)
language sql
security definer
set search_path = public
stable
as $$
  select t.seconds, t.running, t.updated_at
  from public.user_stream_timers as t
  where t.overlay_token = p_overlay_token
  limit 1;
$$;

revoke all on function public.get_public_stream_timer(text) from public;
grant execute on function public.get_public_stream_timer(text) to anon, authenticated;

-- Enable realtime updates for the authenticated owner's panel.
do $$
begin
  if not exists (
    select 1
    from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'user_stream_timers'
  ) then
    alter publication supabase_realtime
    add table public.user_stream_timers;
  end if;
end $$;
