-- =====================================================================
--  복면가왕 투표 프로그램 - Supabase 설정 SQL
--  Supabase > SQL Editor 에 전부 붙여넣고 [Run] 한 번 누르면 끝.
--  ★ 맨 아래 '어드민코드바꾸세요' 를 꼭 나만 아는 코드로 바꾸고 실행하세요.
-- =====================================================================

-- 다시 실행해도 되도록 기존 것 정리
drop table if exists votes cascade;
drop table if exists rounds cascade;
drop table if exists students cascade;
drop table if exists settings cascade;

create table settings (
  id int primary key default 1 check (id = 1),
  admin_code text not null
);

create table students (
  sid  text primary key,          -- 학번
  name text not null,             -- 이름
  code text                       -- (선택) 개인 확인코드
);

create table rounds (
  id          bigserial primary key,
  title       text not null,
  candidates  jsonb not null,               -- ["황금박쥐","핑크토끼",...]
  status      text not null default 'ready' check (status in ('ready','open','closed')),
  advanced    jsonb not null default '[]',  -- 진출자 번호 목록 [0,2]
  created_at  timestamptz not null default now()
);

create table votes (
  id         bigserial primary key,
  round_id   bigint not null references rounds(id) on delete cascade,
  sid        text not null,
  device_id  text not null,
  candidate  int  not null,
  created_at timestamptz not null default now(),
  unique (round_id, sid),        -- 한 라운드에 학번당 1표
  unique (round_id, device_id)   -- 한 라운드에 기기당 1표
);
create index votes_round_idx on votes(round_id);

-- 테이블은 웹에서 직접 못 읽고/못 씀. 아래 함수로만 접근 가능.
alter table settings enable row level security;
alter table students enable row level security;
alter table rounds   enable row level security;
alter table votes    enable row level security;

-- ---------------------------------------------------------------------
-- 내부용 함수
-- ---------------------------------------------------------------------
create or replace function _norm(t text) returns text
language sql immutable as $$
  select regexp_replace(coalesce(t,''), '\s', '', 'g')
$$;

create or replace function _is_admin(p_code text) returns boolean
language sql security definer set search_path = public stable as $$
  select exists(select 1 from settings where admin_code = p_code)
$$;

create or replace function _check_student(p_sid text, p_name text, p_code text)
returns text   -- null 이면 OK, 아니면 오류 메시지
language plpgsql security definer set search_path = public stable as $$
declare s students;
begin
  select * into s from students where sid = _norm(p_sid);
  if not found then return '명단에 없는 학번입니다.'; end if;
  if _norm(s.name) <> _norm(p_name) then return '학번과 이름이 일치하지 않습니다.'; end if;
  if coalesce(s.code,'') <> '' and _norm(s.code) <> _norm(p_code) then
    return '확인코드가 틀렸습니다.';
  end if;
  return null;
end $$;

-- ---------------------------------------------------------------------
-- 학생용 함수
-- ---------------------------------------------------------------------
create or replace function check_student(p_sid text, p_name text, p_code text default '')
returns json
language plpgsql security definer set search_path = public as $$
declare err text;
begin
  err := _check_student(p_sid, p_name, p_code);
  if err is not null then return json_build_object('ok', false, 'msg', err); end if;
  return json_build_object('ok', true,
    'need_code', exists(select 1 from students where coalesce(code,'') <> ''));
end $$;

-- 지금 진행 중인 투표 (학생 화면이 2~3초마다 확인)
create or replace function get_state(p_sid text default '', p_device text default '')
returns json
language plpgsql security definer set search_path = public stable as $$
declare r rounds; v votes;
begin
  select * into r from rounds where status = 'open' order by id desc limit 1;
  if not found then
    return json_build_object('round', null,
      'need_code', exists(select 1 from students where coalesce(code,'') <> ''));
  end if;
  select * into v from votes
   where round_id = r.id and (sid = _norm(p_sid) or device_id = p_device) limit 1;
  return json_build_object(
    'round', json_build_object('id', r.id, 'title', r.title, 'candidates', r.candidates),
    'voted', found,
    'my_choice', case when found and v.sid = _norm(p_sid) then v.candidate end,
    'need_code', exists(select 1 from students where coalesce(code,'') <> ''));
end $$;

create or replace function cast_vote(p_round bigint, p_sid text, p_name text, p_code text,
                                     p_device text, p_candidate int)
returns json
language plpgsql security definer set search_path = public as $$
declare err text; r rounds; c text;
begin
  err := _check_student(p_sid, p_name, p_code);
  if err is not null then return json_build_object('ok', false, 'msg', err); end if;
  if coalesce(length(p_device),0) < 8 then
    return json_build_object('ok', false, 'msg', '기기 정보를 확인할 수 없습니다. 새로고침 해주세요.');
  end if;
  select * into r from rounds where id = p_round;
  if not found or r.status <> 'open' then
    return json_build_object('ok', false, 'msg', '지금은 이 투표를 할 수 없습니다. (투표 마감)');
  end if;
  if p_candidate < 0 or p_candidate >= jsonb_array_length(r.candidates) then
    return json_build_object('ok', false, 'msg', '잘못된 후보입니다.');
  end if;
  begin
    insert into votes(round_id, sid, device_id, candidate)
    values (p_round, _norm(p_sid), p_device, p_candidate);
  exception when unique_violation then
    get stacked diagnostics c = constraint_name;
    if c like '%device%' then
      return json_build_object('ok', false, 'msg', '이 핸드폰으로 이미 이번 투표에 참여했습니다.');
    end if;
    return json_build_object('ok', false, 'msg', '이 학번은 이미 이번 투표에 참여했습니다.');
  end;
  return json_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------------
-- 관리자용 함수 (모두 어드민 코드 필요)
-- ---------------------------------------------------------------------
create or replace function admin_login(p_code text) returns boolean
language sql security definer set search_path = public as $$
  select _is_admin(p_code)
$$;

-- 명단 올리기: p_rows = [{"sid":"10101","name":"홍길동","code":"1234"}, ...]
create or replace function admin_upload_roster(p_code text, p_rows jsonb, p_replace boolean default true)
returns json
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not _is_admin(p_code) then raise exception '어드민 코드가 틀렸습니다.'; end if;
  if p_replace then delete from students where true; end if;
  insert into students(sid, name, code)
  select _norm(x->>'sid'), trim(x->>'name'), nullif(_norm(x->>'code'),'')
    from jsonb_array_elements(p_rows) x
   where _norm(x->>'sid') <> '' and _norm(x->>'name') <> ''
  on conflict (sid) do update set name = excluded.name, code = excluded.code;
  select count(*) into n from students;
  return json_build_object('ok', true, 'total', n);
end $$;

create or replace function admin_create_round(p_code text, p_title text, p_candidates jsonb)
returns bigint
language plpgsql security definer set search_path = public as $$
declare new_id bigint;
begin
  if not _is_admin(p_code) then raise exception '어드민 코드가 틀렸습니다.'; end if;
  if jsonb_array_length(p_candidates) < 1 then raise exception '후보를 1명 이상 넣어주세요.'; end if;
  insert into rounds(title, candidates) values (trim(p_title), p_candidates) returning id into new_id;
  return new_id;
end $$;

create or replace function admin_update_round(p_code text, p_round bigint, p_title text, p_candidates jsonb)
returns void
language plpgsql security definer set search_path = public as $$
begin
  if not _is_admin(p_code) then raise exception '어드민 코드가 틀렸습니다.'; end if;
  if exists(select 1 from votes where round_id = p_round)
     and (select jsonb_array_length(candidates) from rounds where id = p_round) <> jsonb_array_length(p_candidates) then
    raise exception '이미 투표가 있는 라운드는 후보 수를 바꿀 수 없습니다. (이름만 수정 가능)';
  end if;
  update rounds set title = trim(p_title), candidates = p_candidates, advanced = '[]'
   where id = p_round and jsonb_array_length(p_candidates) <> jsonb_array_length(candidates);
  update rounds set title = trim(p_title), candidates = p_candidates where id = p_round;
end $$;

-- 상태 변경: ready / open / closed  (open 하면 다른 라운드는 자동 마감)
create or replace function admin_set_status(p_code text, p_round bigint, p_status text)
returns void
language plpgsql security definer set search_path = public as $$
begin
  if not _is_admin(p_code) then raise exception '어드민 코드가 틀렸습니다.'; end if;
  if p_status = 'open' then
    update rounds set status = 'closed' where status = 'open' and id <> p_round;
  end if;
  update rounds set status = p_status where id = p_round;
end $$;

-- 진출자 지정/수정: p_advanced = [0, 2] (후보 번호)
create or replace function admin_set_advanced(p_code text, p_round bigint, p_advanced jsonb)
returns void
language plpgsql security definer set search_path = public as $$
begin
  if not _is_admin(p_code) then raise exception '어드민 코드가 틀렸습니다.'; end if;
  update rounds set advanced = coalesce(p_advanced, '[]') where id = p_round;
end $$;

create or replace function admin_reset_votes(p_code text, p_round bigint)
returns void
language plpgsql security definer set search_path = public as $$
begin
  if not _is_admin(p_code) then raise exception '어드민 코드가 틀렸습니다.'; end if;
  delete from votes where round_id = p_round;
end $$;

create or replace function admin_delete_round(p_code text, p_round bigint)
returns void
language plpgsql security definer set search_path = public as $$
begin
  if not _is_admin(p_code) then raise exception '어드민 코드가 틀렸습니다.'; end if;
  delete from rounds where id = p_round;
end $$;

-- 전체 현황 + 실시간 득표수
create or replace function admin_overview(p_code text)
returns json
language plpgsql security definer set search_path = public stable as $$
begin
  if not _is_admin(p_code) then raise exception '어드민 코드가 틀렸습니다.'; end if;
  return json_build_object(
    'students', (select count(*) from students),
    'rounds', coalesce((
      select json_agg(json_build_object(
        'id', r.id, 'title', r.title, 'candidates', r.candidates, 'status', r.status,
        'advanced', r.advanced,
        'total', (select count(*) from votes v where v.round_id = r.id),
        'counts', (select coalesce(json_agg(cnt order by i), '[]'::json) from (
                    select i, (select count(*) from votes v where v.round_id = r.id and v.candidate = i) cnt
                      from generate_series(0, jsonb_array_length(r.candidates) - 1) i) t)
      ) order by r.id)
      from rounds r), '[]'::json));
end $$;

-- 내부 함수는 웹에서 못 부르게
revoke execute on function _is_admin(text) from public, anon, authenticated;
revoke execute on function _check_student(text, text, text) from public, anon, authenticated;

-- 웹(anon)에서 부를 수 있는 함수만 허용
grant usage on schema public to anon, authenticated;
grant execute on function check_student(text,text,text), get_state(text,text),
  cast_vote(bigint,text,text,text,text,int), admin_login(text),
  admin_upload_roster(text,jsonb,boolean), admin_create_round(text,text,jsonb),
  admin_update_round(text,bigint,text,jsonb), admin_set_status(text,bigint,text),
  admin_set_advanced(text,bigint,jsonb), admin_reset_votes(text,bigint),
  admin_delete_round(text,bigint), admin_overview(text) to anon, authenticated;

-- ★★★ 여기 어드민 코드를 바꾸세요 ★★★
insert into settings(admin_code) values ('어드민코드바꾸세요');

-- =====================================================================
-- 보안 패치 (2026-12-10)
--  1) 관리자: 어드민 코드는 admin_login 에서만 받고, 대신 랜덤 세션 토큰(12시간)을 줌.
--     다른 관리자 함수는 모두 이 토큰을 서버에서 확인함.
--  2) admin_login 은 같은 IP에서 10분에 10번 틀리면 10분 동안 잠금 (코드 무차별 대입 방지)
--  3) get_state: 학번만 넣어서 남의 투표 여부/선택을 볼 수 없게, 학번+이름(+확인코드)이 맞아야 보여줌
-- =====================================================================
create extension if not exists pgcrypto with schema extensions;

create table if not exists admin_sessions (
  token   text primary key,
  expires timestamptz not null
);
create table if not exists admin_fails (
  ip text not null,
  at timestamptz not null default now()
);
create index if not exists admin_fails_ip_at on admin_fails(ip, at);
alter table admin_sessions enable row level security;
alter table admin_fails   enable row level security;

create or replace function _client_ip() returns text
language plpgsql stable as $$
declare h json;
begin
  begin h := current_setting('request.headers', true)::json; exception when others then h := null; end;
  return coalesce(h->>'cf-connecting-ip',
                  split_part(coalesce(h->>'x-forwarded-for',''), ',', 1),
                  h->>'x-real-ip', '?');
end $$;

-- 관리자 함수들이 쓰는 확인: 이제 "어드민 코드"가 아니라 "로그인 토큰"을 확인
create or replace function _is_admin(p_code text) returns boolean
language sql security definer set search_path = public stable as $$
  select length(coalesce(p_code,'')) >= 32
     and exists(select 1 from admin_sessions where token = p_code and expires > now())
$$;

drop function if exists admin_login(text);
create function admin_login(p_code text) returns text   -- 맞으면 토큰, 틀리면 null
language plpgsql security definer set search_path = public, extensions as $$
declare v_ip text := _client_ip(); t text;
begin
  delete from admin_fails where at < now() - interval '1 day';
  delete from admin_sessions where expires < now();
  if (select count(*) from admin_fails where ip = v_ip and at > now() - interval '10 minutes') >= 10 then
    raise exception '로그인 시도가 너무 많아요. 10분 뒤에 다시 해주세요.';
  end if;
  if not exists(select 1 from settings where admin_code = p_code) then
    insert into admin_fails(ip) values (v_ip);
    return null;
  end if;
  t := encode(gen_random_bytes(24), 'hex');
  insert into admin_sessions(token, expires) values (t, now() + interval '12 hours');
  return t;
end $$;

create or replace function admin_logout(p_code text) returns void
language sql security definer set search_path = public as $$
  delete from admin_sessions where token = p_code
$$;

-- 학생 화면 상태: 학번+이름이 맞을 때만 그 학번의 투표 여부/선택을 알려줌
create or replace function get_state(p_sid text, p_name text, p_code text, p_device text)
returns json
language plpgsql security definer set search_path = public stable as $$
declare r rounds; v votes; me_ok boolean;
begin
  me_ok := coalesce(p_sid,'') <> '' and _check_student(p_sid, p_name, p_code) is null;
  select * into r from rounds where status = 'open' order by id desc limit 1;
  if not found then
    return json_build_object('round', null,
      'need_code', exists(select 1 from students where coalesce(code,'') <> ''));
  end if;
  select * into v from votes
   where round_id = r.id
     and ((me_ok and sid = _norm(p_sid)) or (coalesce(length(p_device),0) >= 8 and device_id = p_device))
   limit 1;
  return json_build_object(
    'round', json_build_object('id', r.id, 'title', r.title, 'candidates', r.candidates),
    'voted', found,
    'my_choice', case when found and me_ok and v.sid = _norm(p_sid) then v.candidate end,
    'need_code', exists(select 1 from students where coalesce(code,'') <> ''));
end $$;

-- 옛 버전(학번만으로 조회되던 것)은 기기 기준으로만 알려주게 바꿈 (예전 화면 호환용)
create or replace function get_state(p_sid text default '', p_device text default '')
returns json
language sql security definer set search_path = public stable as $$
  select get_state('', '', '', p_device)
$$;

revoke execute on function _client_ip() from public, anon, authenticated;
revoke execute on function _is_admin(text) from public, anon, authenticated;
grant execute on function admin_login(text), admin_logout(text),
  get_state(text,text,text,text), get_state(text,text) to anon, authenticated;
