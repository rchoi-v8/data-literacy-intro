-- F1 설문 2차: 중복 응모 표시(사전등록 §5), 연락처와 응답 연결 끊기(화면 문구 '응답과 분리하여 보관')
alter table public.f1_responses add column dup_phone boolean not null default false;
alter table public.f1_contacts drop column response_id;
alter table public.f1_contacts drop column created_at;
alter table public.f1_contacts add column created_on date not null default current_date;

create or replace function public.f1_submit_contact(p_code text, p_agree boolean, p_phone text)
returns text language plpgsql security definer set search_path = public as $$
declare r f1_responses; ph text;
begin
  if not coalesce(p_agree,false) then raise exception 'consent_required'; end if;
  ph := regexp_replace(coalesce(p_phone,''), '[^0-9]', '', 'g');
  if ph !~ '^01[0-9]{8,9}$' then raise exception 'invalid_phone'; end if;
  if exists (select 1 from f1_contacts where phone = ph) then
    update f1_responses set dup_phone = true where code = p_code and stage = 'debrief';
    return 'duplicate';
  end if;
  r := _f1_advance(p_code, 'debrief', 'done');
  insert into f1_contacts(phone, tickets) values (ph, coalesce(r.my_hits,0));
  update f1_responses set draw_entry = true where id = r.id;
  return 'ok';
end $$;
