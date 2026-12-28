#!/bin/bash
# Spustí všetky testy databázy, každý v čistej kópii (šablóna rz_tpl = napodobenina + všetky migrácie).
# Použitie: PGHOST=/tmp/pgt PGPORT=5499 PGUSER=postgres bash supabase/testy/spusti.sh
cd "$(dirname "$0")/../.."
P="psql -X -q -v ON_ERROR_STOP=1"
$P -d postgres -c "drop database if exists rz_tpl" -c "create database rz_tpl" >/dev/null
$P -d rz_tpl -f supabase/testy/00_supabase_napodobenina.sql >/dev/null
for f in supabase/[0-9]*.sql; do
  case "$f" in *35_emaily_plan*|*37_preklady_plan*) continue;; esac   # plánovače (pg_cron, pg_net) len na ostrej DB
  $P -d rz_tpl -f "$f" >/dev/null 2>/tmp/rz_err || { echo "MIGRÁCIA ZLYHALA: $f"; tail -3 /tmp/rz_err; exit 1; }
done
fail=0
for t in supabase/testy/[1-9]*.sql; do
  $P -d postgres -c "drop database if exists rz_t" -c "create database rz_t template rz_tpl" >/dev/null
  if out=$($P -d rz_t -f "$t" 2>&1); then echo "OK   $t ($(echo "$out" | grep -c 'OK '))"
  else echo "CHYBA $t"; echo "$out" | grep -E 'ERROR|ZLYHAL' | head -3; fail=1; fi
done
exit $fail
