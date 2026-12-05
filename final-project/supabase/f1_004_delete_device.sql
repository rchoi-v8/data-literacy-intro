-- F1 설문 4차: '응답 삭제'를 고르면 기기 종류(device)도 지운다

create or replace function public.f1_submit_consent(p_code text, p_choice text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_choice not in ('use','delete') then raise exception 'invalid_choice'; end if;
  perform _f1_advance(p_code, 'post', 'debrief');
  update f1_responses set data_consent = p_choice where code = p_code;
  if p_choice = 'delete' then
    update f1_responses set trials = '[]'::jsonb, attention = null, attention_ok = null, basis = null, interest = null,
           recognized = null, is_student = null, purpose_guess = null, src = null, model_hits = null, device = null
     where code = p_code;
  end if;
end $$;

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
           recognized = null, is_student = null, purpose_guess = null, src = null, my_hits = null, model_hits = null, device = null
     where code = p_code;
  end if;
end $$;
