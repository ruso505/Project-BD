# Вариант 2 — «Библиотека»

Индивидуальное задание по курсу «Основы проектирования баз данных».

**Студент:** Кулаков Алексей Сергеевич. **Группа:** 11/2-РПО-25/6. **Репозиторий:** `Project-DB`

## СУБД и обоснование выбора

**PostgreSQL 15+**

Почему PostgreSQL, а не MySQL — потому что задача использует возможности, которых в MySQL нет или они слабее:

| Что нужно по ТЗ | Чем решено в PostgreSQL |
|---|---|
| Тарифы штрафов не должны пересекаться по датам | `EXCLUDE USING gist (daterange(…) WITH &&)` |
| Один читатель — одна активная бронь на книгу | частичный уникальный индекс `… WHERE status = 'active'` |
| Библиотекарь не видит e-mail/адрес | view + `GRANT` на view и **колоночные** права (`GRANT UPDATE (status, paid_at)`); view по умолчанию исполняется с правами владельца |
| Штрафы/статусы меняет только триггер, а не человек | триггерные функции `SECURITY DEFINER` + `SET search_path` |
| Быстрый поиск по подстроке `LIKE '%…%'` | GIN + расширение `pg_trgm`; полнотекстовый поиск с русской морфологией |
| Быстрая витрина «никогда не выдавались» | `MATERIALIZED VIEW` + `REFRESH … CONCURRENTLY` (в MySQL материализованных представлений нет) |
| Автогенерируемый `tsvector` | `GENERATED ALWAYS AS (…) STORED` |

## Состав репозитория (чек-лист сдачи)

| Пункт чек-листа | Файл |
|---|---|
| Нормализованная схема + комментарии | [`variant2_zadanie1.sql`](variant2_zadanie1.sql) |
| Схема из ≥ 10 таблиц (здесь **14**) с PK/FK/индексами | [`variant2_zadanie2.sql`](variant2_zadanie2.sql) |
| Триггеры / функции / view для штрафов, отчёта, приватности | [`variant2_zadanie3.sql`](variant2_zadanie3.sql) |
| Тестовые данные и проверка каждой механики | [`variant2_zadanie3_demo.sql`](variant2_zadanie3_demo.sql) |
| Миграция («было → стало») + замеры | [`variant2_zadanie4.sql`](variant2_zadanie4.sql) |
| Документация по нормализации 1НФ → BCNF | [`docs/normalization.md`](docs/normalization.md) |
| Список допущений и своя трактовка ТЗ | [`docs/assumptions.md`](docs/assumptions.md) |
| ERD | [`docs/erd.puml`](docs/erd.puml) (PlantUML) и [`docs/erd.png`](docs/erd.png) / , [`docs/erd.svg`](docs/erd.svg) (картинка) |
| Diff «было → стало» для п. 4 | [`docs/zadanie4_schema_diff.patch`](docs/zadanie4_schema_diff.patch), разбор — [`docs/zadanie4_report.md`](docs/zadanie4_report.md) |

![ERD](docs/erd.png)

## Как запустить

Нужен PostgreSQL 15+ и право суперпользователя (создаётся роль `lib_librarian` и расширение `pg_trgm`). База должна быть в кодировке **UTF-8** с локалью, понимающей кириллицу.

### 1. Подготовка базы данных

Откройте **PowerShell**, **CMD** или **Git Bash** (папка `bin` PostgreSQL должна быть в `PATH`, либо используйте полный путь к `psql.exe`).

Создайте базу в UTF-8 (стандартная установка PostgreSQL для Windows обычно уже использует UTF-8 по умолчанию):

```powershell
createdb -U postgres -E UTF8 library_db
```

Проверьте кодировку:

```powershell
psql -U postgres -d library_db -Atc "SHOW server_encoding;"
```

Должно вывести `UTF8`.

### 2. Запуск всех скриптов

**Вариант А — через Git Bash (скрипт `run_all.sh`):**

```bash
export PGHOST=localhost PGUSER=postgres PGPASSWORD=ваш_пароль
./scripts/run_all.sh library_db
```

**Вариант Б — вручную через PowerShell:**

```powershell
$env:PGHOST="localhost"
$env:PGUSER="postgres"
$env:PGPASSWORD="ваш_пароль"

psql -d library_db -f variant2_zadanie1.sql
psql -d library_db -f variant2_zadanie2.sql
psql -d library_db -f variant2_zadanie3.sql
psql -d library_db -f variant2_zadanie3_demo.sql
psql -d library_db -f variant2_zadanie4.sql
```

**Вариант В — через pgAdmin / DataGrip / DBeaver:**

Откройте подключение к базе `library_db`, создайте SQL-консоль и выполните файлы строго по порядку:
1. `variant2_zadanie1.sql` — нормализация (отдельная схема `norm_demo`)
2. `variant2_zadanie2.sql` — схема `library`, 14 таблиц
3. `variant2_zadanie3.sql` — триггеры, отчёт, роль `lib_librarian`, view
4. `variant2_zadanie3_demo.sql` — тестовые данные и проверки `ASSERT`
5. `variant2_zadanie4.sql` — нагрузка, миграция, замеры (~20 с)

> **Примечания:**
> - Проверки `ASSERT` в PostgreSQL включены по умолчанию (`plpgsql.check_asserts = on`); в `scripts/run_all.sh` этот параметр передаётся явно.
> - Файлы 2–4 пересоздают схему `library` (`DROP SCHEMA … CASCADE`), поэтому для повторного прогона достаточно запустить их заново с `variant2_zadanie2.sql`.
> - Демо (`variant2_zadanie3_demo.sql`) запускается один раз на свежей схеме.
> - Полный прогон занимает ~25 секунд.

Diff схемы для п. 4 и ERD-картинка пересоздаются так:

```bash
scripts/make_diff.sh                              # -> docs/zadanie4_schema_diff.patch
python3 scripts/gen_erd_graphviz.py library_db docs/erd   # нужен Graphviz (dot)
```

### Если поиск не ускорился (кириллица и локаль)

`pg_trgm` строит триграммы только для символов, которые локаль БД считает буквами. Проверка: `SELECT show_trgm('маяк');` — должен вернуть непустой массив. Если пусто (БД создана с локалью `C`), пересоздайте БД с UTF-8-локалью, например `CREATE DATABASE library_db ENCODING 'UTF8' LC_COLLATE 'ru_RU.UTF-8' LC_CTYPE 'ru_RU.UTF-8' TEMPLATE template0;` (имя локали зависит от ОС; на Linux подойдёт и `C.UTF-8`). Скрипт задания 4 сам проверяет это и останавливается с понятным сообщением.

## Коротко о решении

- **Книга ≠ экземпляр.** `books` — издание, `book_copies` — физические копии; выдаётся экземпляр. Статус экземпляра (`available / on_loan / under_repair / written_off`) меняют только триггеры.
- **Штраф при просрочке** — триггер на `loan_returns`: (дни просрочки − льгота) × ставка за день, не больше потолка; тариф выбирается на дату возврата. Проверено: льготный день не штрафуется, потолок срабатывает.
- **Защита от двойной выдачи** — `SELECT … FOR UPDATE` в триггере; проверено на двух параллельных сессиях: вторая ждёт первую и получает отказ.
- **Топ-10 авторов за год** — функция `report_top_authors(от, до, N)` и view `v_top_authors_last_year`.
- **Приватность** — у роли `lib_librarian` нет прав на таблицу `readers`; ФИО и номер билета отдаёт view `v_readers_for_librarian`. Роль также не может вручную вставить штраф или поменять статус экземпляра.
- **История экземпляра** — журнал `copy_events` + view `v_copy_history`.
- **Продакшн** (п. 4): поиск по названию 87 мс → 3,1 мс (триграммы) / 0,7 мс (полнотекст); «никогда не выдавались» 261 мс → 40 мс (витрина). Цифры и ограничения — в [`docs/zadanie4_report.md`](docs/zadanie4_report.md).

## Ограничения и что не сделано

- Тестировалось на PostgreSQL 16.15; MySQL-версии нет (по заданию достаточно одной СУБД).
- Нагрузочные данные синтетические; замеры сделаны в облачной песочнице, абсолютные миллисекунды у вас будут другие.
- Связка «пользователь БД ↔ запись в `librarians`» не реализована (см. A-17 в [`docs/assumptions.md`](docs/assumptions.md)).
- Презентация для защиты в репозиторий не входит.
