-- 3D 공연장 크리스마스트리 기도제목
-- Supabase 대시보드 → SQL Editor 에 통째로 붙여 넣고 Run. 여러 번 실행해도 안전합니다.
--
-- 지키는 것
--  * 기도제목 개수 제한 없음. 트리에 달리는 카드만 앞의 60개(slot 0~59), 그 뒤 기도제목은 slot 없이 저장만 됩니다.
--  * 기도 내용(body)은 저장만 하고, 브라우저(anon)에서는 읽을 수 없습니다. 대시보드(Table Editor)에서만 보입니다.
--  * 브라우저가 받는 것은 전체 개수, 카드 자리(slot), 디자인 번호(design)뿐입니다. 이름·기기 정보는 받지 않습니다.
--  * 카드 자리 배정은 서버에서 잠금을 걸고 처리하므로, 여러 명이 동시에 보내도 자리가 겹치지 않습니다.
-- ponytail: 도배 방지(같은 사람 연속 제출 제한)는 없음. 장난 글이 문제 되면 대시보드에서 지우거나 그때 제한을 추가

create table if not exists public.venue_prayers (
  id         bigint generated always as identity primary key,
  body       text     not null check (char_length(btrim(body)) between 2 and 200),
  slot       smallint unique,                      -- 트리 카드 자리(0~59). 가득 차면 null
  design     smallint not null check (design between 0 and 3),
  created_at timestamptz not null default now()
);
-- 예전 버전(카드 25개, slot 필수)으로 이미 만들었어도 맞춰 고침
alter table public.venue_prayers alter column slot drop not null;
alter table public.venue_prayers drop constraint if exists venue_prayers_slot_check;
alter table public.venue_prayers add constraint venue_prayers_slot_check check (slot between 0 and 59);

-- 표에 직접 읽기·쓰기 금지 (정책을 만들지 않으면 RLS가 모두 막음)
alter table public.venue_prayers enable row level security;
revoke all on public.venue_prayers from anon, authenticated;

drop function if exists public.venue_prayer_cards();
drop function if exists public.add_venue_prayer(text);

-- 전체 개수 + 트리에 달린 카드(자리·디자인만)
create function public.venue_prayer_cards()
returns json
language sql stable security definer set search_path = public
as $$
  select json_build_object(
    'count', (select count(*) from public.venue_prayers),
    'cards', coalesce((select json_agg(json_build_object('slot', v.slot, 'design', v.design) order by v.slot)
                         from public.venue_prayers v where v.slot is not null), '[]'::json))
$$;

-- 기도제목 하나 저장 → 비어 있는 카드 자리가 있으면 그 자리, 없으면 null. 저장은 항상 됨
create function public.add_venue_prayer(p_body text)
returns json
language plpgsql volatile security definer set search_path = public
as $$
declare
  b text := btrim(coalesce(p_body, ''));
  s smallint;
  d smallint := floor(random() * 4)::smallint;
begin
  if char_length(b) < 2 or char_length(b) > 200 then
    raise exception 'invalid' using errcode = '22023';
  end if;
  lock table public.venue_prayers in share row exclusive mode;   -- 동시에 들어온 요청은 차례로
  select min(g)::smallint into s
    from generate_series(0, 59) g
   where not exists (select 1 from public.venue_prayers v where v.slot = g);
  insert into public.venue_prayers (body, slot, design) values (b, s, d);
  return json_build_object('slot', s, 'design', d, 'count', (select count(*) from public.venue_prayers));
end $$;

revoke all on function public.venue_prayer_cards() from public;
revoke all on function public.add_venue_prayer(text) from public;
grant execute on function public.venue_prayer_cards() to anon, authenticated;
grant execute on function public.add_venue_prayer(text) to anon, authenticated;

-- 모든 기도제목 지우고 다시 시작(되돌릴 수 없음):  truncate public.venue_prayers restart identity;
