-- Kitchen is a reserved print sector, not a replacement for the existing receipt.
begin;
alter table public.print_sectors add column if not exists kitchen_enabled_since timestamptz;
create or replace function pitacco_private.kitchen_print_sector_activation()
returns trigger language plpgsql set search_path='' as $$
begin
 if new.sector='pitacco_cozinha' then
  if new.enabled and (tg_op='INSERT' or not old.enabled or old.sector is distinct from new.sector) then new.kitchen_enabled_since:=clock_timestamp();
  elsif tg_op='UPDATE' then new.kitchen_enabled_since:=old.kitchen_enabled_since;
  else new.kitchen_enabled_since:=null; end if;
 end if;
 return new;
end $$;
drop trigger if exists pitacco_kitchen_sector_activation on public.print_sectors;
create trigger pitacco_kitchen_sector_activation before insert or update on public.print_sectors
for each row execute function pitacco_private.kitchen_print_sector_activation();
create or replace function pitacco_private.prevent_disabled_auto_print()
returns trigger language plpgsql security definer set search_path='' as $$
declare pref pitacco_private.auto_print_preferences%rowtype; accepted timestamptz; kitchen_since timestamptz;
begin
 if new.sector='pitacco_cozinha' then
  -- Ordinary manual reprints must not send another kitchen copy.
  if new.request_id is distinct from '00000000-0000-0000-0000-000000000000'::uuid then return null; end if;
  select kitchen_enabled_since into kitchen_since from public.print_sectors where store_id=new.store_id and sector=new.sector and enabled=true;
  if not found or kitchen_since is null then return null; end if;
  select accepted_at into accepted from public.orders where id=new.order_id and store_id=new.store_id;
  if accepted is null or accepted<kitchen_since then return null; end if;
  return new;
 end if;
 if new.request_id is distinct from '00000000-0000-0000-0000-000000000000'::uuid then return new; end if;
 select * into pref from pitacco_private.auto_print_preferences where store_id=new.store_id;
 if not found then return new; end if;
 if not pref.enabled then return null; end if;
 if pref.enabled_since is not null then
  select accepted_at into accepted from public.orders where id=new.order_id and store_id=new.store_id;
  if accepted is null or accepted<pref.enabled_since then return null; end if;
 end if;
 return new;
end $$;
revoke all on function pitacco_private.kitchen_print_sector_activation(),pitacco_private.prevent_disabled_auto_print() from public,anon,authenticated;
notify pgrst,'reload schema';
commit;
