#!/usr/bin/env bash
# Deploy controlado das migrações de contas e entregas próprias.
# Uso (Termius / VPS): bash scripts/deploy-own-delivery-customer-login-vps.sh --check
# Publicar somente após validações e backup: ... --apply
set -Eeuo pipefail
umask 077

mode="${1:---check}"
if [[ "$mode" != "--check" && "$mode" != "--apply" ]]; then
  echo "Uso: $0 [--check|--apply]" >&2
  exit 2
fi
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
migration_one="$repo_root/supabase/migrations/20261205213000_own_courier_delivery_without_code.sql"
migration_two="$repo_root/supabase/migrations/20261205214000_customer_verified_phone_and_merchant_delivery_codes.sql"
for file in "$migration_one" "$migration_two"; do
  test -s "$file" || { echo "Migração ausente: $file" >&2; exit 1; }
done

container="${PITACCO_DB_CONTAINER:-supabase-db}"
database="${PITACCO_DB_NAME:-postgres}"
dbuser="${PITACCO_DB_USER:-postgres}"

docker inspect "$container" --format '{{.State.Running}}' | grep -qx true || {
  echo "Contêiner PostgreSQL indisponível: $container" >&2; exit 1;
}
psql_cmd=(docker exec -i "$container" psql -X -q -v ON_ERROR_STOP=1 -U "$dbuser" -d "$database" -P pager=off)
sql_check="$(mktemp)"
trap 'rm -f "$sql_check"' EXIT
cat > "$sql_check" <<'SQL'
DO $$
DECLARE
  defs text;
BEGIN
  IF current_database() <> 'postgres' THEN
    RAISE EXCEPTION 'Banco inesperado: %',current_database();
  END IF;
  IF current_setting('server_version_num')::integer < 150000 THEN
    RAISE EXCEPTION 'PostgreSQL abaixo da versão 15';
  END IF;
  IF to_regclass('public.orders') IS NULL
    OR to_regclass('public.deliveries') IS NULL
    OR to_regclass('public.pitacco_own_delivery_codes') IS NULL
    OR to_regclass('public.public_checkouts') IS NULL
    OR to_regclass('pitacco_private.customer_device_sessions') IS NULL
    OR to_regclass('pitacco_private.customer_device_orders') IS NULL THEN
    RAISE EXCEPTION 'Estrutura Pitacco esperada não encontrada na VPS';
  END IF;
  IF to_regprocedure('pitacco_private.require_courier_arrival_and_proof()') IS NULL THEN
    RAISE EXCEPTION 'Validação original de chegada/código inexistente';
  END IF;
  SELECT pg_get_functiondef('pitacco_private.require_courier_arrival_and_proof()'::regprocedure) INTO defs;
  IF position('if new.arrived_at is null or new.delivery_code_verified_at is null then' in defs)=0
    AND position('new.completion_without_code_at' in defs)=0 THEN
    RAISE EXCEPTION 'Guarda de confirmação diferente: interromper e revisar manualmente';
  END IF;
  IF to_regprocedure('public.is_store_manager(uuid)') IS NULL THEN
    RAISE EXCEPTION 'Autorização de gestores indisponível';
  END IF;
  IF to_regprocedure('public.pitacco_courier_session_ready()') IS NULL THEN
    RAISE EXCEPTION 'Autorização de entregadores indisponível';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_extension WHERE extname='pgcrypto') THEN
    RAISE EXCEPTION 'Extensão pgcrypto ausente';
  END IF;
  IF to_regprocedure('extensions.crypt(text,text)') IS NULL THEN
    RAISE EXCEPTION 'bcrypt via extensions.crypt indisponível';
  END IF;
END $$;
SQL

echo "Verificando a VPS (somente leitura): $container / $database"
"${psql_cmd[@]}" < "$sql_check"
echo "Pré-requisitos SQL atendidos."
if [[ "$mode" == "--check" ]]; then
  echo "Nenhuma alteração realizada. Use --apply SOMENTE após conferir a VPS e o backup."
  exit 0
fi

if [[ "${PITACCO_CONFIRM_PRODUCTION_MIGRATIONS:-}" != "YES" ]]; then
  echo "Aplicação bloqueada: exporte PITACCO_CONFIRM_PRODUCTION_MIGRATIONS=YES após revisar os riscos." >&2
  exit 3
fi
backup_dir="${PITACCO_BACKUP_DIR:-/root/pitacco-migration}"
mkdir -p "$backup_dir"
backup="$backup_dir/pitacco-pre-own-delivery-$(date -u +%Y%m%dT%H%M%SZ).dump"
echo "Criando backup PostgreSQL completo e consistente em $backup"
docker exec "$container" pg_dump -U "$dbuser" -d "$database" -Fc --no-owner --no-acl > "$backup"
test -s "$backup" || { echo "Backup vazio: implantação cancelada." >&2; exit 4; }
if ! docker exec -i "$container" pg_restore -l < "$backup" >/dev/null; then
  echo "Falha ao ler catálogo do backup: implantação cancelada." >&2
  exit 4
fi
echo "Backup validado. Aplicando ambas as migrações na MESMA transação..."
cat "$migration_one" "$migration_two" | "${psql_cmd[@]}" -1 -f -
echo "Migrações aplicadas. Validando funções e colunas..."
"${psql_cmd[@]}" <<'SQL'
DO $$
BEGIN
  IF to_regprocedure('public.pitacco_driver_complete_without_code(uuid)') IS NULL
     OR to_regprocedure('public.pitacco_customer_phone_access(text,text,text,text,uuid,text,uuid)') IS NULL
     OR to_regprocedure('public.pitacco_merchant_active_delivery_codes(uuid)') IS NULL
     OR to_regprocedure('public.pitacco_customer_device_active_pins(text,text)') IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM information_schema.columns WHERE table_schema='public'
         AND table_name='deliveries' AND column_name='completion_without_code_at'
     ) THEN RAISE EXCEPTION 'Validação pós-migração falhou'; END IF;
END $$;
SQL
echo "Banco atualizado. NÃO publique o site sem executar o smoke test de pedidos na VPS."
echo "Arquivo de backup para eventual restauração manual: $backup"
