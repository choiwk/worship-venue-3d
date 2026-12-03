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

-- ───────────────────────────────────────────────────────────
-- 2단계(2026-12): 공개·비공개 선택, 교회 소속·이름 + 공개 기도제목 최대 30개 보기
--  * 공개를 고른 기도제목만 교회·이름·내용이 다른 사람에게 보입니다. 비공개는 지금처럼 저장만 됩니다.
--  * 위 1단계를 이미 실행했다면 이 아래만 실행해도 됩니다(통째로 다시 실행해도 안전).
alter table public.venue_prayers add column if not exists is_public boolean not null default false;
alter table public.venue_prayers add column if not exists church text check (church is null or char_length(church) <= 20);
alter table public.venue_prayers add column if not exists author text check (author is null or char_length(author) <= 12);

create or replace function public.add_venue_prayer_v2(p_body text, p_public boolean, p_church text, p_name text)
returns json
language plpgsql volatile security definer set search_path = public
as $$
declare
  b text := btrim(coalesce(p_body, ''));
  ch text := nullif(btrim(coalesce(p_church, '')), '');
  nm text := nullif(btrim(coalesce(p_name, '')), '');
  s smallint;
  d smallint := floor(random() * 4)::smallint;
begin
  if char_length(b) < 2 or char_length(b) > 200 or char_length(coalesce(ch, '')) > 20 or char_length(coalesce(nm, '')) > 12 then
    raise exception 'invalid' using errcode = '22023';
  end if;
  lock table public.venue_prayers in share row exclusive mode;
  select min(g)::smallint into s
    from generate_series(0, 59) g
   where not exists (select 1 from public.venue_prayers v where v.slot = g);
  insert into public.venue_prayers (body, slot, design, is_public, church, author) values (b, s, d, coalesce(p_public, false), ch, nm);
  return json_build_object('slot', s, 'design', d, 'count', (select count(*) from public.venue_prayers));
end $$;

-- 공개 기도제목 최근 30개(이름이 없으면 '익명')
create or replace function public.venue_public_prayers()
returns json
language sql stable security definer set search_path = public
as $$
  select coalesce(json_agg(x), '[]'::json) from (
    select coalesce(v.author, '익명') as name, v.church, v.body, v.created_at
      from public.venue_prayers v where v.is_public order by v.created_at desc limit 30) x
$$;

revoke all on function public.add_venue_prayer_v2(text, boolean, text, text) from public;
revoke all on function public.venue_public_prayers() from public;
grant execute on function public.add_venue_prayer_v2(text, boolean, text, text) to anon, authenticated;
grant execute on function public.venue_public_prayers() to anon, authenticated;

-- ───────────────────────────────────────────────────────────
-- 3단계(2026-12): 욕설·비난 글 거르기. 화면(index.html 의 BAD_WORDS)과 같은 목록, 고치면 둘 다
--  * 숫자·기호를 지운 뒤 낱말 목록 중 하나라도 들어 있으면 저장하지 않고 'blocked' 오류
create or replace function public.venue_bad_text(t text)
returns boolean
language sql immutable set search_path = public
as $$
  select exists (
    select 1 from unnest(array[
      '시발','씨발','씨빨','시빨','쉬발','씨팔','시팔','ㅅㅂ','ㅆㅂ','ㅅ발','씹새','씹창','씹할','씹년','좆','존나','존내','졸라게',
      '병신','븅신','빙신','ㅂㅅ','ㅄ','개새끼','씨새끼','새끼야','ㅅㄲ','ㄱㅅㄲ','미친놈','미친년','미친새끼','ㅁㅊ','지랄','ㅈㄹ','ㅈㄴ','닥쳐','엿먹','염병','등신',
      '니애미','니애비','느금','느개비','틀딱','한남충','한녀충','김치녀','급식충','맘충','찐따','쓰레기같은','쓰레기새끼','멍청아','뒈져','죽어버려',
      'fuck','shit','bitch','asshole','bastard']) w
    where position(w in regexp_replace(lower(coalesce(t, '')), '[0-9[:punct:]]', '', 'g')) > 0)
$$;

create or replace function public.add_venue_prayer_v2(p_body text, p_public boolean, p_church text, p_name text)
returns json
language plpgsql volatile security definer set search_path = public
as $$
declare
  b text := btrim(coalesce(p_body, ''));
  ch text := nullif(btrim(coalesce(p_church, '')), '');
  nm text := nullif(btrim(coalesce(p_name, '')), '');
  s smallint;
  d smallint := floor(random() * 4)::smallint;
begin
  if char_length(b) < 2 or char_length(b) > 200 or char_length(coalesce(ch, '')) > 20 or char_length(coalesce(nm, '')) > 12 then
    raise exception 'invalid' using errcode = '22023';
  end if;
  if public.venue_bad_text(b) or public.venue_bad_text(ch) or public.venue_bad_text(nm) then
    raise exception 'blocked' using errcode = '22023';
  end if;
  lock table public.venue_prayers in share row exclusive mode;
  select min(g)::smallint into s
    from generate_series(0, 59) g
   where not exists (select 1 from public.venue_prayers v where v.slot = g);
  insert into public.venue_prayers (body, slot, design, is_public, church, author) values (b, s, d, coalesce(p_public, false), ch, nm);
  return json_build_object('slot', s, 'design', d, 'count', (select count(*) from public.venue_prayers));
end $$;

-- 예전 함수(비공개 저장)도 같은 검사
create or replace function public.add_venue_prayer(p_body text)
returns json
language plpgsql volatile security definer set search_path = public
as $$
begin
  return public.add_venue_prayer_v2(p_body, false, null, null);
end $$;

revoke all on function public.venue_bad_text(text) from public;
revoke all on function public.add_venue_prayer(text) from public;
grant execute on function public.add_venue_prayer(text) to anon, authenticated;

-- ───────────────────────────────────────────────────────────
-- 4단계(2026-12): 욕설 목록 확장(욕설·초성·패드립·성적 모욕·혐오·협박·영어·영문 자판) + 오탐 예외 + 글자 늘리기
--  * 화면(index.html 의 BAD_WORDS·BAD_OK·BAD_RE)과 같은 목록. 고치면 둘 다
--  * 자모 풀어 쓰기(ㅆㅣ발)·띄어 쓰기(시 발)·씨8 은 화면에서만 잡음
create or replace function public.venue_bad_text(t text)
returns boolean
language sql immutable set search_path = public
as $$
  with n as (select replace(replace(replace(replace(replace(regexp_replace(lower(coalesce(t, '')), '[0-9[:punct:]]', '', 'g'), '시발점', ' '), '시발역', ' '), '질병신', ' '), '투병신', ' '), '병신속', ' ') as s)
  select exists (select 1 from n, unnest(array['시발','씨발','씨빨','시빨','쉬발','씨팔','시팔','씨바','씨벌','씨부랄','씨부럴','씨부레','ㅅ발','좆','좃같','좆같','좆나','좆까','좆밥','존나','존내','조낸','졸라게','지랄','염병','니미럴','니미씹','니미씨발','개같은','개같다','개같이','개소리','엿먹','엿같','엿이나먹','제기랄','빌어먹을','젠장','씹새','씹창','씹할','씹년','씹놈','씹새끼','개새끼','개자식','개놈','개수작','씨새끼','새끼야','병신','병씬','븅신','빙신','븅딱','등신','머저리','바보새끼','또라이','돌아이','미친놈','미친년','미친새끼','정신병자','호로새끼','후레자식','후레새끼','쓰레기새끼','인간쓰레기','쓰레기같은','개무식','개멍청','찌질이','멍청아','섹스','후장','딸딸이','창녀','화냥년','개걸레','걸레년','몸파는','니애미','니애비','느금','느개비','니엄마','애미뒤진','애비뒤진','엄마없냐','아빠없냐','부모없냐','애미없는','애비없는','ㅅㅂ','ㅆㅂ','ㅅㅂㄹ','ㅆㅂㄹ','ㅂㅅ','ㅄ','ㄱㅅㄲ','ㄱㅅㅋ','ㄴㄱㅁ','ㄴㅇㅁ','ㅈㄴ','ㅈㄹ','ㅈㄲ','ㅈ같','ㅁㅊ','ㅁㅊㄴ','ㄷㅊ','ㄲㅈ','ㅅㄲ','ㅆㄴ','틀딱','한남충','한녀충','김치녀','된장녀','개저씨','급식충','잼민이','맘충','장애충','호모새끼','짱깨','쪽바리','찐따','죽여버린','죽여버릴','죽여버려','뒤질래','죽고싶냐','패죽','때려죽','칼빵','가만안둬','신상턴','신상털','주소알아낸','너죽었다','신상 턴','신상 털','주소 알아낸','너 죽었다','뒈져','죽어버려','닥쳐','맞을래','fuck','shit','bitch','bastard','asshole','dickhead','pussy','cunt','slut','whore','jackass','dumbass','retard','faggot','sibal','ssibal','tlqkf','qudtls','rotorl']) w where position(w in n.s) > 0)
      or exists (select 1 from n where n.s ~ '씨+이*[발빨팔벌]|시이+[발빨팔]|조+오+온*나')
$$;
revoke all on function public.venue_bad_text(text) from public;

-- ───────────────────────────────────────────────────────────
-- 5단계(2026-12): 사용자 추가 낱말(사이비·싸이비·종교단(체)·예수쟁이·악마·정신병·소름돋네·집단). 4단계 함수를 이 목록으로 다시 만듦
create or replace function public.venue_bad_text(t text)
returns boolean
language sql immutable set search_path = public
as $$
  with n as (select replace(replace(replace(replace(replace(regexp_replace(lower(coalesce(t, '')), '[0-9[:punct:]]', '', 'g'), '시발점', ' '), '시발역', ' '), '질병신', ' '), '투병신', ' '), '병신속', ' ') as s)
  select exists (select 1 from n, unnest(array['시발','씨발','씨빨','시빨','쉬발','씨팔','시팔','씨바','씨벌','씨부랄','씨부럴','씨부레','ㅅ발','좆','좃같','좆같','좆나','좆까','좆밥','존나','존내','조낸','졸라게','지랄','염병','니미럴','니미씹','니미씨발','개같은','개같다','개같이','개소리','엿먹','엿같','엿이나먹','제기랄','빌어먹을','젠장','씹새','씹창','씹할','씹년','씹놈','씹새끼','개새끼','개자식','개놈','개수작','씨새끼','새끼야','병신','병씬','븅신','빙신','븅딱','등신','머저리','바보새끼','또라이','돌아이','미친놈','미친년','미친새끼','정신병자','호로새끼','후레자식','후레새끼','쓰레기새끼','인간쓰레기','쓰레기같은','개무식','개멍청','찌질이','멍청아','섹스','후장','딸딸이','창녀','화냥년','개걸레','걸레년','몸파는','니애미','니애비','느금','느개비','니엄마','애미뒤진','애비뒤진','엄마없냐','아빠없냐','부모없냐','애미없는','애비없는','ㅅㅂ','ㅆㅂ','ㅅㅂㄹ','ㅆㅂㄹ','ㅂㅅ','ㅄ','ㄱㅅㄲ','ㄱㅅㅋ','ㄴㄱㅁ','ㄴㅇㅁ','ㅈㄴ','ㅈㄹ','ㅈㄲ','ㅈ같','ㅁㅊ','ㅁㅊㄴ','ㄷㅊ','ㄲㅈ','ㅅㄲ','ㅆㄴ','틀딱','한남충','한녀충','김치녀','된장녀','개저씨','급식충','잼민이','맘충','장애충','호모새끼','짱깨','쪽바리','찐따','죽여버린','죽여버릴','죽여버려','뒤질래','죽고싶냐','패죽','때려죽','칼빵','가만안둬','신상턴','신상털','주소알아낸','너죽었다','신상 턴','신상 털','주소 알아낸','너 죽었다','뒈져','죽어버려','닥쳐','맞을래','fuck','shit','bitch','bastard','asshole','dickhead','pussy','cunt','slut','whore','jackass','dumbass','retard','faggot','sibal','ssibal','tlqkf','qudtls','rotorl','사이비','싸이비','종교단','예수쟁이','악마','정신병','소름돋네','집단']) w where position(w in n.s) > 0)
      or exists (select 1 from n where n.s ~ '씨+이*[발빨팔벌]|시이+[발빨팔]|조+오+온*나')
$$;
revoke all on function public.venue_bad_text(text) from public;
