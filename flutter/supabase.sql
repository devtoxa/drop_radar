-- DropRadar 정규화 스키마
-- Supabase 대시보드 → SQL Editor에 붙여넣고 Run 하세요. (다시 실행해도 안전)
--
--   auth.users ─1:N─ prize_favorites ─N:1─ prize_events ─N:1─ event_categories
--
--   auth.users        회원 (Supabase Auth가 관리, 별도 회원 테이블 없음)
--   event_categories  카테고리 (이름만, 중복 없음)
--   prize_events      경품 이벤트 정보는 여기 한 곳에만 (RSS guid가 PK)
--   prize_favorites   회원↔이벤트 연결만 (user_id, event_id, 추가일)
--   event_comments    이벤트 게시글 댓글 (지난 이벤트 댓글도 삭제 안 함)
--
-- 같은 이벤트를 여러 회원이 즐겨찾기해도 이벤트 정보는 1행만 저장됩니다.

-- ─────────────────────────────────────────────
-- 0) 예전 구조(스냅샷형 prize_favorites / favorites)가 있으면
--    legacy로 이름만 바꿔 두고, 아래에서 데이터를 옮깁니다. (삭제 안 함)
-- ─────────────────────────────────────────────
do $$
begin
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'prize_favorites'
      and column_name = 'title'
  ) then
    alter table public.prize_favorites rename to prize_favorites_legacy;
  end if;
end;
$$;

-- ─────────────────────────────────────────────
-- 1) 카테고리
-- ─────────────────────────────────────────────
create table if not exists public.event_categories (
  id bigint generated always as identity primary key,
  name text not null unique,
  created_at timestamptz not null default now()
);

alter table public.event_categories enable row level security;

drop policy if exists "event_categories_select" on public.event_categories;
create policy "event_categories_select" on public.event_categories
  for select to anon, authenticated using (true);

drop policy if exists "event_categories_insert" on public.event_categories;
create policy "event_categories_insert" on public.event_categories
  for insert to authenticated with check (true);

drop policy if exists "event_categories_update" on public.event_categories;
create policy "event_categories_update" on public.event_categories
  for update to authenticated using (true) with check (true);

-- ─────────────────────────────────────────────
-- 2) 경품 이벤트 (정보의 단일 보관처)
-- ─────────────────────────────────────────────
create table if not exists public.prize_events (
  id text primary key,                  -- RSS guid (고정 ID)
  title text not null,
  event_name text,
  link text not null default '',
  category_id bigint references public.event_categories (id),
  prize_name text,
  start_date date,
  end_date date,
  announce_date date,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists prize_events_end_date_idx
  on public.prize_events (end_date);
create index if not exists prize_events_category_idx
  on public.prize_events (category_id);

alter table public.prize_events enable row level security;

drop policy if exists "prize_events_select" on public.prize_events;
create policy "prize_events_select" on public.prize_events
  for select to anon, authenticated using (true);

-- 로그인한 회원이 즐겨찾기할 때 이벤트 행을 만들거나 최신 정보로 갱신
drop policy if exists "prize_events_insert" on public.prize_events;
create policy "prize_events_insert" on public.prize_events
  for insert to authenticated with check (true);

drop policy if exists "prize_events_update" on public.prize_events;
create policy "prize_events_update" on public.prize_events
  for update to authenticated using (true) with check (true);

-- ─────────────────────────────────────────────
-- 3) 경품 즐겨찾기 (연결 테이블)
-- ─────────────────────────────────────────────
create table if not exists public.prize_favorites (
  user_id uuid not null references auth.users (id) on delete cascade,
  event_id text not null references public.prize_events (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, event_id)
);

create index if not exists prize_favorites_event_idx
  on public.prize_favorites (event_id);

alter table public.prize_favorites enable row level security;

drop policy if exists "prize_favorites_select_own" on public.prize_favorites;
create policy "prize_favorites_select_own" on public.prize_favorites
  for select to authenticated using (auth.uid() = user_id);

drop policy if exists "prize_favorites_insert_own" on public.prize_favorites;
create policy "prize_favorites_insert_own" on public.prize_favorites
  for insert to authenticated with check (auth.uid() = user_id);

drop policy if exists "prize_favorites_delete_own" on public.prize_favorites;
create policy "prize_favorites_delete_own" on public.prize_favorites
  for delete to authenticated using (auth.uid() = user_id);

-- ─────────────────────────────────────────────
-- 4) 예전 스냅샷 데이터 이전 (있을 때만)
--    prize_favorites_legacy 또는 favorites → 카테고리/이벤트/연결로 분해
-- ─────────────────────────────────────────────
do $$
declare
  src text;
begin
  foreach src in array array['prize_favorites_legacy', 'favorites']
  loop
    if to_regclass('public.' || src) is not null then
      execute format($q$
        insert into public.event_categories (name)
        select distinct coalesce(nullif(category, ''), '기타') from public.%I
        on conflict (name) do nothing
      $q$, src);

      execute format($q$
        insert into public.prize_events
          (id, title, event_name, link, category_id, prize_name,
           start_date, end_date, announce_date)
        select distinct on (f.event_id)
          f.event_id, f.title, f.title, f.link, c.id, f.prize_name,
          f.start_date, f.end_date, f.announce_date
        from public.%I f
        left join public.event_categories c
          on c.name = coalesce(nullif(f.category, ''), '기타')
        on conflict (id) do nothing
      $q$, src);

      execute format($q$
        insert into public.prize_favorites (user_id, event_id, created_at)
        select user_id, event_id, created_at from public.%I
        on conflict (user_id, event_id) do nothing
      $q$, src);
    end if;
  end loop;
end;
$$;

-- ─────────────────────────────────────────────
-- 5) 테이블 권한 (RLS 정책과 별개로 GRANT가 있어야 접근 가능)
-- ─────────────────────────────────────────────
grant select on public.event_categories to anon, authenticated;
grant insert, update on public.event_categories to authenticated;
grant select on public.prize_events to anon, authenticated;
grant insert, update on public.prize_events to authenticated;
grant select, insert, delete on public.prize_favorites to authenticated;
grant usage, select on all sequences in schema public to authenticated;

-- ─────────────────────────────────────────────
-- 6) 관리자 봇 설정 (bot_settings)
--    읽기: 누구나(수집 봇이 publishable key로 읽음)
--    쓰기: 관리자 본인 이메일로 로그인한 경우만
-- ─────────────────────────────────────────────
create table if not exists public.bot_settings (
  key text primary key,
  value boolean not null,
  updated_at timestamptz not null default now()
);

alter table public.bot_settings enable row level security;

drop policy if exists "bot_settings_select" on public.bot_settings;
create policy "bot_settings_select" on public.bot_settings
  for select to anon, authenticated using (true);

drop policy if exists "bot_settings_admin_write" on public.bot_settings;
create policy "bot_settings_admin_write" on public.bot_settings
  for all to authenticated
  using ((auth.jwt() ->> 'email') in ('louis.develog@gmail.com', 'toxa-dev@naver.com'))
  with check ((auth.jwt() ->> 'email') in ('louis.develog@gmail.com', 'toxa-dev@naver.com'));

grant select on public.bot_settings to anon, authenticated;
grant insert, update, delete on public.bot_settings to authenticated;

-- ─────────────────────────────────────────────
-- 7) 관리자 통계: 회원수·방문수
--    방문 기록은 시각만 남긴다(이메일·IP 등 개인 식별 정보 없음).
--    회원수/방문수 조회는 관리자 이메일만 가능하다.
-- ─────────────────────────────────────────────
create table if not exists public.app_visits (
  id bigint generated always as identity primary key,
  visited_at timestamptz not null default now()
);

alter table public.app_visits enable row level security;

drop policy if exists "app_visits_insert" on public.app_visits;
create policy "app_visits_insert" on public.app_visits
  for insert to anon, authenticated with check (true);

drop policy if exists "app_visits_admin_select" on public.app_visits;
create policy "app_visits_admin_select" on public.app_visits
  for select to authenticated
  using ((auth.jwt() ->> 'email') in ('louis.develog@gmail.com', 'toxa-dev@naver.com'));

grant insert on public.app_visits to anon, authenticated;
grant select on public.app_visits to authenticated;
grant usage, select on all sequences in schema public to anon, authenticated;

create or replace function public.admin_member_count()
returns bigint
language plpgsql
security definer
set search_path = public, auth
as $$
begin
  if (auth.jwt() ->> 'email') not in ('louis.develog@gmail.com', 'toxa-dev@naver.com') then
    raise exception 'admin only';
  end if;
  return (select count(*) from auth.users);
end;
$$;

create or replace function public.admin_visit_stats()
returns table (today_count bigint, total_count bigint)
language plpgsql
security definer
set search_path = public
as $$
begin
  if (auth.jwt() ->> 'email') not in ('louis.develog@gmail.com', 'toxa-dev@naver.com') then
    raise exception 'admin only';
  end if;
  return query select
    count(*) filter (
      where (visited_at at time zone 'Asia/Seoul')::date
          = (now() at time zone 'Asia/Seoul')::date),
    count(*)
  from public.app_visits;
end;
$$;

revoke all on function public.admin_member_count() from public;
revoke all on function public.admin_visit_stats() from public;
grant execute on function public.admin_member_count() to authenticated;
grant execute on function public.admin_visit_stats() to authenticated;

-- ─────────────────────────────────────────────
-- 8) 이벤트 조회수·즐겨찾기 수 (Search 목록 표시)
--    조회 기록은 event_id와 시각만 남긴다(개인 식별 정보 없음).
--    집계 RPC는 개수만 반환하며 누가 조회/즐겨찾기했는지는 노출하지 않는다.
-- ─────────────────────────────────────────────
create table if not exists public.event_views (
  id bigint generated always as identity primary key,
  event_id text not null,
  viewed_at timestamptz not null default now()
);

create index if not exists event_views_event_idx
  on public.event_views (event_id);

alter table public.event_views enable row level security;

drop policy if exists "event_views_insert" on public.event_views;
create policy "event_views_insert" on public.event_views
  for insert to anon, authenticated with check (true);

grant insert on public.event_views to anon, authenticated;
grant usage, select on all sequences in schema public to anon, authenticated;

create or replace function public.event_popularity_counts()
returns table (event_id text, view_count bigint, favorite_count bigint)
language sql
security definer
set search_path = public
as $$
  select
    coalesce(v.event_id, f.event_id) as event_id,
    coalesce(v.view_count, 0) as view_count,
    coalesce(f.favorite_count, 0) as favorite_count
  from (
    select event_id, count(*) as view_count
    from public.event_views
    group by event_id
  ) v
  full outer join (
    select event_id, count(*) as favorite_count
    from public.prize_favorites
    group by event_id
  ) f on f.event_id = v.event_id;
$$;

revoke all on function public.event_popularity_counts() from public;
grant execute on function public.event_popularity_counts()
  to anon, authenticated;

-- ─────────────────────────────────────────────
-- 9) 이벤트 게시글 댓글
--    상세페이지 하단에 이벤트마다 댓글을 남긴다.
--    지난 이벤트 댓글이어도 삭제하지 않으며, 이벤트가 피드에서
--    사라져도 prize_events 행과 댓글이 남는다.
--    읽기: 누구나 / 작성: 로그인 회원 본인
--    삭제: 본인 댓글 또는 관리자 계정의 모든 댓글
-- ─────────────────────────────────────────────
create table if not exists public.event_comments (
  id bigint generated always as identity primary key,
  event_id text not null
    references public.prize_events (id) on delete restrict,
  user_id uuid not null
    references auth.users (id) on delete cascade,
  author_name text not null default '회원',
  body text not null check (char_length(btrim(body)) between 1 and 1000),
  created_at timestamptz not null default now()
);

create index if not exists event_comments_event_created_idx
  on public.event_comments (event_id, created_at);
create index if not exists event_comments_user_idx
  on public.event_comments (user_id);

alter table public.event_comments enable row level security;

drop policy if exists "event_comments_select" on public.event_comments;
create policy "event_comments_select" on public.event_comments
  for select to anon, authenticated using (true);

drop policy if exists "event_comments_insert_own" on public.event_comments;
create policy "event_comments_insert_own" on public.event_comments
  for insert to authenticated with check (auth.uid() = user_id);

drop policy if exists "event_comments_delete_own" on public.event_comments;
drop policy if exists "event_comments_delete_own_or_admin"
  on public.event_comments;
create policy "event_comments_delete_own_or_admin" on public.event_comments
  for delete to authenticated
  using (
    auth.uid() = user_id
    or (auth.jwt() ->> 'email')
       in ('louis.develog@gmail.com', 'toxa-dev@naver.com')
  );

grant select on public.event_comments to anon, authenticated;
grant insert, delete on public.event_comments to authenticated;
grant usage, select on all sequences in schema public to authenticated;
