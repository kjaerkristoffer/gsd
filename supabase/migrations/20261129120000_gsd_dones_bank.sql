-- Dones replace the scroll gate. Finishing something from Now banks one done (at most 5 at a time);
-- spending one is a plain, honest "I'm opening Instagram now". No gate, no timers, no screen time.

-- The ledger: one row per done earned; spent_at is set when it is used.
alter table scroll_passes rename to done_tokens;
alter table done_tokens rename column started_at to spent_at;
delete from done_tokens where source <> 'earned';
alter table done_tokens drop column source, drop column minutes, drop column ends_at;
alter table done_tokens alter column app set default 'instagram';
create index if not exists done_tokens_user_idx on done_tokens (user_id, earned_at desc);

-- The gate and its settings are gone.
drop function if exists use_pass(text, text);
drop function if exists end_pass();
drop table if exists gate_events;
alter table profiles drop column if exists pass_minutes, drop column if exists pass_cap,
  drop column if exists commitment, drop column if exists intention;

-- Finishing from Now banks a done while there is room (5).
create or replace function public.items_lane_after()
 returns trigger language plpgsql security definer set search_path to 'public'
as $function$
declare was_now boolean := tg_op = 'UPDATE' and old.lane is not distinct from 'now';
        is_now boolean := new.lane is not distinct from 'now';
        oc text; banked int;
begin
  if is_now and not was_now then
    insert into focus_log (user_id, item_id, title, kind) values (new.user_id, new.id, new.title, new.kind) on conflict do nothing;
    if new.plan_action_id is not null then
      update actions set status = 'doing', started_at = coalesce(started_at, now()) where id = new.plan_action_id and status = 'suggested';
    end if;
  elsif was_now and not is_now then
    oc := case when new.done_at is not null and new.done_at is distinct from old.done_at then 'done'
               when new.status = 'let_go' then 'dropped' else 'parked' end;
    update focus_log set ended_at = now(), outcome = oc, rating = new.rating, title = new.title, kind = new.kind
     where item_id = new.id and action_id is null and ended_at is null;
    if new.plan_action_id is not null then
      if oc = 'done' then update actions set status = 'done', done_at = now() where id = new.plan_action_id and status <> 'done' and lane is null;
      else update actions set status = 'suggested' where id = new.plan_action_id and status = 'doing' and lane is null; end if;
    end if;
    if oc = 'done' then
      select count(*) into banked from done_tokens where user_id = new.user_id and spent_at is null;
      if banked < 5 then insert into done_tokens (user_id, item_id) values (new.user_id, new.id); end if;
    end if;
  elsif is_now and was_now then
    if new.title is distinct from old.title or new.kind is distinct from old.kind then
      update focus_log set title = new.title, kind = new.kind where item_id = new.id and action_id is null and ended_at is null;
    end if;
    if new.plan_action_id is distinct from old.plan_action_id then
      if old.plan_action_id is not null then update actions set status = 'suggested' where id = old.plan_action_id and status = 'doing' and lane is null; end if;
      if new.plan_action_id is not null then update actions set status = 'doing', started_at = coalesce(started_at, now()) where id = new.plan_action_id and status = 'suggested'; end if;
    end if;
  end if;
  return null;
end $function$;

create or replace function public.actions_lane_after()
 returns trigger language plpgsql security definer set search_path to 'public'
as $function$
declare was_now boolean := tg_op = 'UPDATE' and old.lane is not distinct from 'now';
        is_now boolean := new.lane is not distinct from 'now';
        oc text; banked int; k text;
begin
  if is_now and not was_now then
    select coalesce(i.resources -> new.resource_idx ->> 'type', i.kind) into k from items i where i.id = new.item_id;
    insert into focus_log (user_id, item_id, action_id, title, kind)
    values (new.user_id, new.item_id, new.id, new.title, coalesce(k, 'other')) on conflict do nothing;
  elsif was_now and not is_now then
    oc := case when new.status = 'done' and old.status is distinct from 'done' then 'done'
               when new.status = 'dismissed' then 'dropped' else 'parked' end;
    update focus_log set ended_at = now(), outcome = oc, title = new.title where action_id = new.id and ended_at is null;
    if oc = 'done' then
      select count(*) into banked from done_tokens where user_id = new.user_id and spent_at is null;
      if banked < 5 then insert into done_tokens (user_id, item_id, action_id) values (new.user_id, new.item_id, new.id); end if;
    end if;
  elsif is_now and was_now and new.title is distinct from old.title then
    update focus_log set title = new.title where action_id = new.id and ended_at is null;
  end if;
  return null;
end $function$;

-- Use a done: the oldest one in the bank.
create or replace function public.spend_done(p_app text default 'instagram')
 returns done_tokens language plpgsql security definer set search_path to 'public'
as $function$
declare uid uuid := auth.uid(); r done_tokens;
begin
  if uid is null then raise exception 'not_signed_in'; end if;
  select * into r from done_tokens where user_id = uid and spent_at is null order by earned_at limit 1 for update skip locked;
  if not found then raise exception 'no_done'; end if;
  update done_tokens set spent_at = now(), app = left(lower(coalesce(nullif(p_app, ''), 'instagram')), 40) where id = r.id returning * into r;
  return r;
end $function$;

-- Undo a mis-tap: puts a done spent in the last ten minutes back in the bank.
create or replace function public.unspend_done(p_id uuid)
 returns void language sql security definer set search_path to 'public'
as $function$
  update done_tokens set spent_at = null where id = p_id and user_id = auth.uid() and spent_at > now() - interval '10 minutes';
$function$;

revoke all on function public.spend_done(text) from public, anon;
revoke all on function public.unspend_done(uuid) from public, anon;
grant execute on function public.spend_done(text) to authenticated;
grant execute on function public.unspend_done(uuid) to authenticated;
