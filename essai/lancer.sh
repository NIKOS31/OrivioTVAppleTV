#!/usr/bin/env bash
# A throwaway PostgreSQL where, as on a hosted project, "postgres" is not a superuser.
set -euo pipefail
cd "$(dirname "$0")/.."
bin=$(ls -d /usr/lib/postgresql/*/bin | sort -V | tail -1); dir=$(mktemp -d)
"$bin/postgres" --version
"$bin/initdb" -D "$dir/data" -U supabase_admin -A trust -E UTF8 --locale=C.UTF-8 >/dev/null
"$bin/pg_ctl" -D "$dir/data" -o "-p 55432 -k $dir -c listen_addresses=''" -l "$dir/log" -w start >/dev/null
trap '"$bin/pg_ctl" -D "$dir/data" -m immediate stop >/dev/null' EXIT
sql() { local user=$1; shift; "$bin/psql" -X -q -v ON_ERROR_STOP=1 -h "$dir" -p 55432 -U "$user" -d postgres "$@"; }
sql supabase_admin -f essai/faux-supabase.sql
echo "== wrong order is refused"
if sql postgres -f serveur/installation-2.sql 2>/dev/null; then echo "part 2 ran first"; exit 1; fi
for part in 1 2 3 4; do echo "== part $part"; sql postgres -f "serveur/installation-$part.sql"; done
echo "== a second installation is refused"
if sql postgres -f serveur/installation-1.sql 2>/dev/null; then echo "installed twice"; exit 1; fi
if sql postgres -f serveur/installation-4.sql 2>/dev/null; then echo "part 4 ran twice"; exit 1; fi
sql supabase_admin -f essai/verifier.sql
echo "ALL GOOD"
