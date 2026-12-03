-- Staging only: issue a one-use invitation for a restricted account. No email is sent
-- by this SQL. The employee owns the password and must verify the email through Auth.
begin;
create table if not exists pitacco_private.staff_invitations(
 proposal_id uuid primary key references pitacco_private.staff_access_proposals(id) on delete cascade,
 proposal_revision bigint not null,
 token_hash bytea not null unique,
 issued_by uuid not null,
 issued_at timestamptz not null default now(),
 expires_at timestamptz not null,
 claimed_at timestamptz,
 claimed_by uuid references auth.users(id) on delete set null
);
alter table pitacco_private.staff_invitations enable row level security;
revoke all on pitacco_private.staff_invitations from public,anon,authenticated;

create or replace function public.pitacco_issue_staff_invite(p_store uuid,p_proposal uuid,p_revision bigint)
returns jsonb language plpgsql security definer set search_path='' as $issue$
declare actor uuid:=auth.uid(); p pitacco_private.staff_access_proposals%rowtype; token text; expiry timestamptz:=now()+interval '48 hours';
begin
 if actor is null or not public.is_store_manager(p_store)
 or not exists(select 1 from public.store_members m where m.store_id=p_store and m.user_id=actor and m.role='gestor')
 then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into p from pitacco_private.staff_access_proposals
 where id=p_proposal and store_id=p_store and revision=p_revision and status='pending' for update;
 if not found then raise exception 'Perfil alterado ou indisponível' using errcode='40001';end if;
 if not (p.permissions && array['orders.view','orders.create','delivery.view','catalog.view','inventory.view','customers.view','reports.view','cash.view','finance.view','couriers.manage','store.settings','loyalty.manage','integrations.manage','staff.manage']::text[]) or not (p.permissions<@array['orders.view','orders.prepare','orders.history','orders.cancel','delivery.view','catalog.view','inventory.view','customers.view','reports.view','inventory.manage','cash.view','finance.view','orders.accept','orders.reprint','delivery.assign','delivery.manage','catalog.manage','finance.manage','cash.manage','couriers.manage','orders.create','store.settings','customers.manage','loyalty.manage','integrations.manage','staff.manage']::text[])
 then raise exception 'Permissões ainda não homologadas para convite' using errcode='22023';end if;
 if exists(select 1 from pitacco_private.staff_access_bindings b where b.proposal_id=p.id and b.proposal_revision=p.revision)
 then raise exception 'Este perfil já possui vínculo ativo';end if;
 token:=encode(extensions.gen_random_bytes(24),'hex');
 insert into pitacco_private.staff_invitations(proposal_id,proposal_revision,token_hash,issued_by,expires_at)
 values(p.id,p.revision,pg_catalog.sha256(pg_catalog.convert_to(token,'UTF8')),actor,expiry)
 on conflict(proposal_id) do update set proposal_revision=excluded.proposal_revision,token_hash=excluded.token_hash,
 issued_by=excluded.issued_by,issued_at=now(),expires_at=excluded.expires_at,claimed_at=null,claimed_by=null;
 insert into pitacco_private.staff_access_proposal_audit(store_id,proposal_id,actor_id,action,revision,permissions)
 values(p_store,p.id,actor,'updated',p.revision,p.permissions);
 return jsonb_build_object('code',token,'expires_at',expiry);
end $issue$;

create or replace function public.pitacco_claim_staff_invite(p_code text)
returns jsonb language plpgsql security definer set search_path='' as $claim$
declare actor uuid:=auth.uid(); email_value text; h bytea; target uuid; p pitacco_private.staff_access_proposals%rowtype; i pitacco_private.staff_invitations%rowtype;
begin
 if actor is null or p_code is null or p_code!~'^[a-f0-9]{48}$' then raise exception 'Convite inválido ou indisponível' using errcode='42501';end if;
 select lower(btrim(u.email)) into email_value from auth.users u join auth.sessions s on s.user_id=u.id
 where u.id=actor and u.email_confirmed_at is not null and s.id::text=auth.jwt()->>'session_id' and (s.not_after is null or s.not_after>now())
 and (u.banned_until is null or u.banned_until<=now());
 if email_value is null or not pitacco_private.staff_is_isolated(actor)
 then raise exception 'Convite inválido ou indisponível' using errcode='42501';end if;
 h:=pg_catalog.sha256(pg_catalog.convert_to(p_code,'UTF8'));
 select proposal_id into target from pitacco_private.staff_invitations where token_hash=h;
 if target is null then raise exception 'Convite inválido ou indisponível' using errcode='42501';end if;
 -- Match the lock order used by issuing, editing, and revoking a profile.
 select * into p from pitacco_private.staff_access_proposals where id=target for update;
 if not found then raise exception 'Convite inválido ou indisponível' using errcode='42501';end if;
 select * into i from pitacco_private.staff_invitations where proposal_id=target and token_hash=h for update;
 if not found or i.claimed_at is not null or i.expires_at<=now() or i.proposal_revision<>p.revision
 or p.status<>'pending' or p.email<>email_value or not (p.permissions && array['orders.view','orders.create','delivery.view','catalog.view','inventory.view','customers.view','reports.view','cash.view','finance.view','couriers.manage','store.settings','loyalty.manage','integrations.manage','staff.manage']::text[])
 or not(p.permissions<@array['orders.view','orders.prepare','orders.history','orders.cancel','delivery.view','catalog.view','inventory.view','customers.view','reports.view','inventory.manage','cash.view','finance.view','orders.accept','orders.reprint','delivery.assign','delivery.manage','catalog.manage','finance.manage','cash.manage','couriers.manage','orders.create','store.settings','customers.manage','loyalty.manage','integrations.manage','staff.manage']::text[])
 or not exists(select 1 from public.store_members m where m.store_id=p.store_id and m.user_id=i.issued_by and m.role='gestor')
 then raise exception 'Convite inválido ou indisponível' using errcode='42501';end if;
 insert into pitacco_private.staff_restricted_identities(user_id) values(actor) on conflict do nothing;
 insert into pitacco_private.staff_access_bindings(proposal_id,user_id,proposal_revision,bound_by)
 values(p.id,actor,p.revision,i.issued_by)
 on conflict(proposal_id) do update set user_id=excluded.user_id,proposal_revision=excluded.proposal_revision,bound_by=excluded.bound_by,bound_at=now();
 update pitacco_private.staff_invitations set claimed_at=now(),claimed_by=actor where proposal_id=p.id;
 insert into pitacco_private.staff_binding_audit(proposal_id,store_id,user_id,actor_id,action)
 values(p.id,p.store_id,actor,i.issued_by,'bound');
 return jsonb_build_object('store_id',p.store_id,'status','claimed');
end $claim$;

create or replace function public.pitacco_cancel_staff_invite(p_store uuid,p_proposal uuid,p_revision bigint)
returns void language plpgsql security definer set search_path='' as $cancel$
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from pitacco_private.staff_access_proposals where id=p_proposal and store_id=p_store and revision=p_revision for update;
 if not found then raise exception 'Perfil indisponível ou alterado' using errcode='40001';end if;
 delete from pitacco_private.staff_invitations where proposal_id=p_proposal and claimed_at is null;
end $cancel$;

revoke all on function public.pitacco_issue_staff_invite(uuid,uuid,bigint),public.pitacco_claim_staff_invite(text),public.pitacco_cancel_staff_invite(uuid,uuid,bigint) from public,anon,authenticated;
grant execute on function public.pitacco_issue_staff_invite(uuid,uuid,bigint),public.pitacco_claim_staff_invite(text),public.pitacco_cancel_staff_invite(uuid,uuid,bigint) to authenticated;
-- Manager-facing status; never return invitation hashes or codes from a listing.
create or replace function public.pitacco_staff_invite_status(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $status$
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 return coalesce((select jsonb_agg(jsonb_build_object('proposal_id',p.id,'revision',p.revision,
 'state',case when p.status='cancelled' then 'cancelled'
 when b.proposal_revision=p.revision and b.user_id is not null then 'bound'
 when i.proposal_revision=p.revision and i.claimed_at is null and i.expires_at>now() then 'invited'
 else 'pending' end,
 'expires_at',case when i.proposal_revision=p.revision and i.claimed_at is null and i.expires_at>now() then i.expires_at end))
 from pitacco_private.staff_access_proposals p
 left join pitacco_private.staff_access_bindings b on b.proposal_id=p.id
 left join pitacco_private.staff_invitations i on i.proposal_id=p.id
 where p.store_id=p_store),'[]'::jsonb);
end $status$;
create or replace function public.pitacco_revoke_staff_access(p_store uuid,p_proposal uuid,p_revision bigint)
returns void language plpgsql security definer set search_path='' as $revoke$
begin
 -- Both operations lock the same profile within the same transaction.
 perform public.pitacco_revoke_staff_kitchen(p_store,p_proposal,p_revision);
 perform public.pitacco_cancel_staff_invite(p_store,p_proposal,p_revision);
end $revoke$;
revoke all on function public.pitacco_staff_invite_status(uuid),public.pitacco_revoke_staff_access(uuid,uuid,bigint) from public,anon,authenticated;
grant execute on function public.pitacco_staff_invite_status(uuid),public.pitacco_revoke_staff_access(uuid,uuid,bigint) to authenticated;
notify pgrst,'reload schema';
commit;
