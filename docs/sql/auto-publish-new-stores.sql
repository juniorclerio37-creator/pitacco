-- Global default for new stores only. Do not republish existing stores.
-- Run on the active self-hosted VPS database.
BEGIN;
ALTER TABLE public.public_menu_settings ALTER COLUMN enabled SET DEFAULT true;

-- The existing AFTER INSERT trigger reserves a unique, non-reserved slug.
-- Ensure all new-store paths using this function explicitly publish the menu,
-- without changing any existing settings or overriding a merchant's choice.
DO $patch$
DECLARE d text;
 old_insert text := 'insert into public.public_menu_settings (store_id,slug) values (p_store,candidate)';
 new_insert text := 'insert into public.public_menu_settings (store_id,slug,enabled) values (p_store,candidate,true)';
BEGIN
 SELECT pg_get_functiondef('pitacco_private.reserve_storefront_slug(uuid,text)'::regprocedure) INTO d;
 IF position(new_insert in d)=0 THEN
  IF (length(d)-length(replace(d,old_insert,'')))/length(old_insert)<>2 THEN
   RAISE EXCEPTION 'Unexpected storefront provisioning; no changes applied';
  END IF;
  EXECUTE replace(d,old_insert,new_insert);
 END IF;
END $patch$;

-- Cloning into an existing store keeps its current publication setting.
-- Duplicating into a new store must not disable the automatically provisioned link.
DO $patch$
DECLARE d text;
 old_line text := 'update public.public_menu_settings set enabled=false where store_id=dest;';
 new_line text := '/* Newly created stores keep the automatically published storefront. */';
BEGIN
 SELECT pg_get_functiondef('public.pitacco_owner_copy_catalog(uuid,uuid,text,uuid)'::regprocedure) INTO d;
 IF position(new_line in d)=0 THEN
  IF (length(d)-length(replace(d,old_line,'')))/length(old_line)<>1 THEN
   RAISE EXCEPTION 'Unexpected catalog duplication implementation; no changes applied';
  END IF;
  EXECUTE replace(d,old_line,new_line);
 END IF;
END $patch$;

DO $verify$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM pg_trigger t WHERE t.tgrelid='public.stores'::regclass AND t.tgname='pitacco_provision_storefront' AND t.tgenabled IN ('O','A')) THEN
  RAISE EXCEPTION 'Storefront provisioning trigger is missing or disabled';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='public_menu_settings' AND column_name='enabled' AND column_default='true') THEN
  RAISE EXCEPTION 'Published default not confirmed';
 END IF;
END $verify$;
NOTIFY pgrst,'reload schema';
COMMIT;
