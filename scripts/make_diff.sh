#!/usr/bin/env bash
# Строит diff схемы «было -> стало» для задания 4 через pg_dump --schema-only.
#   «было»  = схема после заданий 2 и 3
#   «стало» = то же + миграция из задания 4
# Результат: docs/zadanie4_schema_diff.patch (+ полные дампы в docs/schema_before.sql и schema_after.sql)
set -euo pipefail
cd "$(dirname "$0")/.."
B=library_diff_before; A=library_diff_after
for d in "$B" "$A"; do dropdb --if-exists "$d"; createdb "$d"; done

for d in "$B" "$A"; do
    psql -X -q -v ON_ERROR_STOP=1 -d "$d" -f variant2_zadanie2.sql >/dev/null
    psql -X -q -v ON_ERROR_STOP=1 -d "$d" -f variant2_zadanie3.sql >/dev/null
done
psql -X -q -v ON_ERROR_STOP=1 -d "$A" -c "SET plpgsql.check_asserts = on;" -f variant2_zadanie4.sql >/dev/null

# Свежие pg_dump (16.10+/17) пишут в начало и конец дампа случайные строки \restrict / \unrestrict.
# Вырезаем их, иначе diff каждый раз показывает шум.
DUMP="pg_dump --schema-only --no-owner --no-privileges"
$DUMP "$B" | grep -Ev '^\\(un)?restrict ' > docs/schema_before.sql
$DUMP "$A" | grep -Ev '^\\(un)?restrict ' > docs/schema_after.sql
diff -u docs/schema_before.sql docs/schema_after.sql > docs/zadanie4_schema_diff.patch || true   # diff возвращает 1, если есть различия
dropdb "$B"; dropdb "$A"
echo "Готово: $(grep -c '^[+-][^+-]' docs/zadanie4_schema_diff.patch) изменённых строк, см. docs/zadanie4_schema_diff.patch"
