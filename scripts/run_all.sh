#!/usr/bin/env bash
# Прогон всех заданий на чистой БД. Использование:  scripts/run_all.sh [имя_бд]
# Подключение берётся из стандартных переменных PostgreSQL (PGHOST, PGPORT, PGUSER, PGPASSWORD).
# Запускать от суперпользователя (создаётся роль lib_librarian и расширение pg_trgm).
set -euo pipefail
DB="${1:-library_db}"
cd "$(dirname "$0")/.."

if ! psql -X -d postgres -Atc "SELECT 1 FROM pg_database WHERE datname = '$DB'" | grep -q 1; then
    createdb "$DB"
    echo ">>> создана БД $DB"
fi

for f in variant2_zadanie1.sql variant2_zadanie2.sql variant2_zadanie3.sql \
         variant2_zadanie3_demo.sql variant2_zadanie4.sql; do
    echo ">>> $f"
    psql -X -v ON_ERROR_STOP=1 -d "$DB" -c "SET plpgsql.check_asserts = on;" -f "$f" > "/tmp/${f%.sql}.log" 2>&1 \
        || { echo "ОШИБКА в $f, см. /tmp/${f%.sql}.log"; tail -20 "/tmp/${f%.sql}.log"; exit 1; }
    grep -E "NOTICE:  OK" "/tmp/${f%.sql}.log" | sed 's/^.*NOTICE: */    /' || true
done
echo ">>> всё выполнено без ошибок (логи: /tmp/variant2_*.log)"
