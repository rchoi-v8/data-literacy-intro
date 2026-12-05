-- F1 설문 3차: 기기 종류(휴대폰·태블릿 / 컴퓨터) 기록. 탐색 변수, 가설 검정에는 쓰지 않음
alter table public.f1_responses add column device text check (device in ('mobile','desktop'));

create or replace function public.f1_set_device(p_code text, p_device text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_device not in ('mobile','desktop') then raise exception 'invalid_device'; end if;
  update f1_responses set device = p_device
   where code = p_code and stage = 'trials' and device is null;
end $$;

revoke execute on function public.f1_set_device(text, text) from public, anon, authenticated;
grant execute on function public.f1_set_device(text, text) to anon;
