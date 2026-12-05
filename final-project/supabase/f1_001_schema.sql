-- F1 예측 실험 저장 구조 (사전등록 final-project/사전등록.md, 커밋 fec79d5 기준)
-- 표는 RLS로 모두 잠그고, 참가자 화면은 아래 함수(security definer)로만 읽고 쓴다.
-- 화면은 앞으로만 진행: 각 함수는 정해진 앞 단계에서만 실행된다. 정답·쌍 번호는 화면에 보내지 않는다.

create extension if not exists pgcrypto;

create table public.f1_stimuli (
  list text not null check (list in ('list1','list2')),
  pair_id text not null,
  ptype text not null,
  cond text not null check (cond in ('recent','past','filler')),
  c1_last5 jsonb not null, c1_avg numeric not null,
  c2_last5 jsonb not null, c2_avg numeric not null,
  ahead_card smallint not null check (ahead_card in (1,2)),   -- 다음 레이스에서 실제로 앞선 카드
  model_card smallint not null check (model_card in (1,2)),   -- 데이터 모델이 앞설 것으로 본 카드
  primary key (list, pair_id)
);

create table public.f1_responses (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  created_at timestamptz not null default now(),
  is_test boolean not null default false,
  src text,
  stage text not null default 'trials' check (stage in ('trials','post','debrief','done','quit')),
  stage_times jsonb not null default '{}'::jsonb,
  list text check (list in ('list1','list2')),
  list_seq integer,
  trial_order text[] not null,                 -- 참가자별 무작위 판 순서(쌍 번호)
  n_done smallint not null default 0,
  trials jsonb not null default '[]'::jsonb,   -- [{i, pair_id, p1, p2, ms}]
  attention smallint,
  attention_ok boolean,
  basis text check (basis in ('avg','recent5','both')),
  interest text check (interest in ('never','sometimes','often')),
  recognized boolean,
  is_student boolean,
  purpose_guess text,
  my_hits smallint,
  model_hits smallint,
  data_consent text check (data_consent in ('use','delete')),
  quit_stage text,
  quit_choice text check (quit_choice in ('count','delete')),
  draw_entry boolean not null default false
);

create table public.f1_contacts (
  id uuid primary key default gen_random_uuid(),
  response_id uuid references public.f1_responses(id) on delete set null,
  phone text not null unique check (phone ~ '^01[0-9]{8,9}$'),
  tickets smallint not null,
  created_at timestamptz not null default now()
);

create table public.f1_list_blocks (block_no integer primary key, lists text[] not null);
create sequence public.f1_list_seq;

alter table public.f1_stimuli enable row level security;
alter table public.f1_responses enable row level security;
alter table public.f1_contacts enable row level security;
alter table public.f1_list_blocks enable row level security;
revoke all on public.f1_stimuli, public.f1_responses, public.f1_contacts, public.f1_list_blocks from anon, authenticated;
revoke all on sequence public.f1_list_seq from anon, authenticated;

create or replace function public._f1_advance(p_code text, p_from text, p_to text)
returns public.f1_responses language plpgsql security definer set search_path = public as $$
declare r f1_responses;
begin
  update f1_responses set stage = p_to, stage_times = stage_times || jsonb_build_object(p_to, now())
   where code = p_code and stage = p_from returning * into r;
  if r.id is null then raise exception 'invalid_stage'; end if;
  return r;
end $$;

-- 판 하나를 화면용으로(쌍 번호·정답 없이)
create or replace function public._f1_card(p_list text, p_pair text)
returns jsonb language sql security definer set search_path = public as $$
  select jsonb_build_object('a', jsonb_build_object('last5', c1_last5, 'avg', c1_avg),
                            'b', jsonb_build_object('last5', c2_last5, 'avg', c2_avg))
    from f1_stimuli where list = p_list and pair_id = p_pair;
$$;

create or replace function public._f1_state(r public.f1_responses)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  return jsonb_build_object('stage', r.stage, 'n_done', r.n_done, 'n_total', array_length(r.trial_order,1),
    'card', case when r.stage = 'trials' and r.n_done < array_length(r.trial_order,1)
                 then _f1_card(r.list, r.trial_order[r.n_done + 1]) end,
    'my_hits', r.my_hits, 'model_hits', r.model_hits);
end $$;

-- 1. 시작(동의 뒤): 목록 배정(블록 4, 1:1), 판 순서 무작위
create or replace function public.f1_start(p_src text default null, p_test boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c text; ok boolean := false; s integer; b integer; p integer; l text; ord text[]; r f1_responses;
begin
  s := nextval('public.f1_list_seq'); b := (s - 1) / 4; p := (s - 1) % 4 + 1;
  insert into f1_list_blocks(block_no, lists)
    select b, array_agg(x order by random()) from unnest(array['list1','list1','list2','list2']) x
  on conflict (block_no) do nothing;
  select lists[p] into l from f1_list_blocks where block_no = b;
  select array_agg(pair_id order by random()) into ord from f1_stimuli where list = l;
  while not ok loop
    c := (select string_agg(substr('ABCDEFGHJKLMNPQRSTUVWXYZ23456789', 1 + floor(random()*32)::int, 1), '') from generate_series(1,6));
    begin
      insert into f1_responses(code, src, is_test, list, list_seq, trial_order, stage_times)
      values (c, left(p_src, 40), coalesce(p_test,false), l, s, ord, jsonb_build_object('trials', now()))
      returning * into r;
      ok := true;
    exception when unique_violation then ok := false;
    end;
  end loop;
  return jsonb_build_object('code', c) || _f1_state(r);
end $$;

-- 재접속 복원
create or replace function public.f1_get_state(p_code text)
returns jsonb language sql security definer set search_path = public as $$
  select _f1_state(r) from f1_responses r where code = p_code;
$$;

-- 2. 본 판 응답(차례대로만)
create or replace function public.f1_submit_trial(p_code text, p_index integer, p_a smallint, p_b smallint, p_ms integer)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r f1_responses;
begin
  if p_a is null or p_b is null or p_a not between 1 and 20 or p_b not between 1 and 20 or p_a = p_b then
    raise exception 'invalid_answer'; end if;
  select * into r from f1_responses where code = p_code and stage = 'trials' for update;
  if r.id is null or p_index <> r.n_done + 1 or p_index > array_length(r.trial_order,1) then raise exception 'invalid_stage'; end if;
  update f1_responses
     set trials = trials || jsonb_build_array(jsonb_build_object('i', p_index, 'pair_id', trial_order[p_index],
                  'p1', p_a, 'p2', p_b, 'ms', greatest(coalesce(p_ms,0),0), 'at', now())),
         n_done = p_index
   where id = r.id returning * into r;
  return _f1_state(r);
end $$;

-- 3. 주의 확인·사후 질문·목적 추측 → 적중 계산
create or replace function public.f1_submit_post(p_code text, p_attention smallint, p_basis text, p_interest text,
  p_recognized boolean, p_is_student boolean, p_guess text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r f1_responses; mh integer; dh integer;
begin
  select * into r from f1_responses where code = p_code and stage = 'trials' for update;
  if r.id is null or r.n_done < array_length(r.trial_order,1) then raise exception 'invalid_stage'; end if;
  select count(*) filter (where (case when (t->>'p1')::int < (t->>'p2')::int then 1 else 2 end) = s.ahead_card),
         count(*) filter (where s.model_card = s.ahead_card)
    into mh, dh
    from jsonb_array_elements(r.trials) t join f1_stimuli s on s.list = r.list and s.pair_id = t->>'pair_id';
  update f1_responses set attention = p_attention, attention_ok = (p_attention = 3), basis = p_basis,
         interest = p_interest, recognized = p_recognized, is_student = p_is_student,
         purpose_guess = left(coalesce(p_guess,''), 500), my_hits = mh, model_hits = dh
   where id = r.id;
  r := _f1_advance(p_code, 'trials', 'post');
  return _f1_state(r);
end $$;

-- 4. 사후설명 뒤 자료 사용 동의 / 삭제(삭제 시 응답 내용은 지우고 추첨권 수만 남김)
create or replace function public.f1_submit_consent(p_code text, p_choice text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_choice not in ('use','delete') then raise exception 'invalid_choice'; end if;
  perform _f1_advance(p_code, 'post', 'debrief');
  update f1_responses set data_consent = p_choice where code = p_code;
  if p_choice = 'delete' then
    update f1_responses set trials = '[]'::jsonb, attention = null, attention_ok = null, basis = null, interest = null,
           recognized = null, is_student = null, purpose_guess = null, src = null, model_hits = null
     where code = p_code;
  end if;
end $$;

-- 5. 추첨 응모(별도 동의) 또는 응모 없이 마치기
create or replace function public.f1_submit_contact(p_code text, p_agree boolean, p_phone text)
returns text language plpgsql security definer set search_path = public as $$
declare r f1_responses; ph text;
begin
  if not coalesce(p_agree,false) then raise exception 'consent_required'; end if;
  ph := regexp_replace(coalesce(p_phone,''), '[^0-9]', '', 'g');
  if ph !~ '^01[0-9]{8,9}$' then raise exception 'invalid_phone'; end if;
  if exists (select 1 from f1_contacts where phone = ph) then return 'duplicate'; end if;
  r := _f1_advance(p_code, 'debrief', 'done');
  insert into f1_contacts(response_id, phone, tickets) values (r.id, ph, coalesce(r.my_hits,0));
  update f1_responses set draw_entry = true where id = r.id;
  return 'ok';
end $$;

create or replace function public.f1_finish_without_contact(p_code text)
returns void language plpgsql security definer set search_path = public as $$
begin perform _f1_advance(p_code, 'debrief', 'done'); end $$;

-- 중단: 집계 사용 / 삭제
create or replace function public.f1_quit(p_code text, p_choice text)
returns void language plpgsql security definer set search_path = public as $$
declare s text;
begin
  if p_choice not in ('count','delete') then raise exception 'invalid_choice'; end if;
  select stage into s from f1_responses where code = p_code for update;
  if s is null or s not in ('trials','post') then raise exception 'invalid_stage'; end if;
  perform _f1_advance(p_code, s, 'quit');
  update f1_responses set quit_stage = s, quit_choice = p_choice where code = p_code;
  if p_choice = 'delete' then
    update f1_responses set trials = '[]'::jsonb, attention = null, attention_ok = null, basis = null, interest = null,
           recognized = null, is_student = null, purpose_guess = null, src = null, my_hits = null, model_hits = null
     where code = p_code;
  end if;
end $$;

revoke execute on function public._f1_advance(text, text, text), public._f1_card(text, text),
  public._f1_state(public.f1_responses),
  public.f1_start(text, boolean), public.f1_get_state(text),
  public.f1_submit_trial(text, integer, smallint, smallint, integer),
  public.f1_submit_post(text, smallint, text, text, boolean, boolean, text),
  public.f1_submit_consent(text, text), public.f1_submit_contact(text, boolean, text),
  public.f1_finish_without_contact(text), public.f1_quit(text, text)
  from public, anon, authenticated;
grant execute on function public.f1_start(text, boolean), public.f1_get_state(text),
  public.f1_submit_trial(text, integer, smallint, smallint, integer),
  public.f1_submit_post(text, smallint, text, text, boolean, boolean, text),
  public.f1_submit_consent(text, text), public.f1_submit_contact(text, boolean, text),
  public.f1_finish_without_contact(text), public.f1_quit(text, text)
  to anon;
