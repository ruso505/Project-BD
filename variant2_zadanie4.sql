-- ============================================================================
-- Вариант 2. «Библиотека». ЗАДАНИЕ 4. Продакшн: оптимизация и миграция
-- СУБД: PostgreSQL 15+ (проверено на 16)
-- Требует: zadanie2 + zadanie3 (схема library, роль lib_librarian).
--
-- Заказчик: «Читатели жалуются, что поиск по названию книги медленный.
--   И ещё хотим знать, какие книги никогда не выдавались.»
--
-- План файла (читается сверху вниз как история):
--   ЧАСТЬ A. Имитация «года работы»: наполняем каталог и выдачи тестовыми данными.
--   ЧАСТЬ B. Замеры «БЫЛО»: EXPLAIN ANALYZE двух проблемных запросов.
--   ЧАСТЬ C. МИГРАЦИЯ (ALTER TABLE / CREATE INDEX / CREATE MATERIALIZED VIEW).
--   ЧАСТЬ D. Замеры «СТАЛО» и проверка, что результаты не изменились.
--   ЧАСТЬ E. Эксплуатация: обновление витрины, что НЕ делали и почему.
-- Diff схемы «было -> стало»: docs/zadanie4_schema_diff.patch (его строит scripts/make_diff.sh
-- через pg_dump). Разбор цифр: docs/zadanie4_report.md.
-- ============================================================================

SET search_path TO library, public;

-- ============================================================================
-- ЧАСТЬ A. Нагрузочные данные (синтетика): ~120 000 изданий, ~240 000 экземпляров,
-- 20 000 читателей, 400 000 выдач за 3 года.
-- Для скорости загрузки пользовательские триггеры на время загрузки отключаются
-- (иначе каждая из 400 000 выдач прошла бы блокировки и запись в журнал).
-- Поэтому: журнал copy_events и штрафы для синтетики не строятся — запросы этого
-- задания их не используют. Триггеры после загрузки включаются обратно.
-- ============================================================================
ALTER TABLE book_copies  DISABLE TRIGGER USER;
ALTER TABLE loans        DISABLE TRIGGER USER;
ALTER TABLE loan_returns DISABLE TRIGGER USER;

DO $$
DECLARE
    -- Пулы слов для названий вида «Хроника забытого маяка»: 20*20*20 = 8000 комбинаций
    w1 text[] := ARRAY['Тайна','Хроника','Легенда','Дневник','Путь','Голос','Тень','Эхо','Письмо','Песнь',
                       'Сказание','Загадка','Возвращение','Побег','Охота','Судьба','Рассказы','Записки','Баллада','Предание'];
    w2 text[] := ARRAY['забытого','далёкого','последнего','северного','тихого','старого','пустого','лунного','туманного','каменного',
                       'золотого','потерянного','ночного','зимнего','морского','горного','речного','древнего','чужого','тайного'];
    w3 text[] := ARRAY['острова','города','маяка','леса','дома','моста','замка','сада','берега','вокзала',
                       'перевала','монастыря','театра','рудника','хутора','лагеря','корабля','посёлка','кургана','храма'];
    surnames text[] := ARRAY['Иванов','Петров','Сидоров','Кузнецов','Смирнов','Попов','Васильев','Соколов','Михайлов','Новиков',
                             'Фёдоров','Морозов','Волков','Алексеев','Лебедев','Семёнов','Егоров','Павлов','Козлов','Степанов'];
    names    text[] := ARRAY['Александр','Дмитрий','Максим','Сергей','Андрей','Алексей','Артём','Илья','Кирилл','Михаил'];
    pub_ids   integer[];
    genre_ids integer[];
    lib_ids   integer[];
    copy_ids  integer[];
    n_books   constant integer := 120000;
    n_readers constant integer := 20000;
    n_loans   constant integer := 400000;
    first_loan bigint;
BEGIN
    -- справочники (ON CONFLICT: файл можно запускать поверх демо-данных задания 3)
    INSERT INTO publishers (name, city)
    SELECT 'Издательство №' || g, 'Город ' || (g % 10) FROM generate_series(1, 40) g
    ON CONFLICT (name) DO NOTHING;
    INSERT INTO genres (name)
    SELECT 'Жанр №' || g FROM generate_series(1, 12) g
    ON CONFLICT (name) DO NOTHING;
    INSERT INTO librarians (full_name, hired_on)
    SELECT 'Библиотекарь ' || g, CURRENT_DATE - 2000 FROM generate_series(1, 5) g;

    SELECT array_agg(publisher_id) INTO pub_ids   FROM publishers;
    SELECT array_agg(genre_id)     INTO genre_ids FROM genres;
    SELECT array_agg(librarian_id) INTO lib_ids   FROM librarians;

    -- книги: isbn синтетический ('BULK-…' — не пересекается с демо-данными)
    INSERT INTO books (title, publication_year, publisher_id, genre_id, isbn)
    SELECT w1[1 + floor(random()*20)::int] || ' ' || w2[1 + floor(random()*20)::int] || ' ' || w3[1 + floor(random()*20)::int],
           (1950 + floor(random()*75))::int,
           pub_ids[1 + floor(random()*array_length(pub_ids,1))::int],
           genre_ids[1 + floor(random()*array_length(genre_ids,1))::int],
           'BULK-' || lpad(g::text, 8, '0')
    FROM generate_series(1, n_books) g;

    -- экземпляры: 1..3 на издание
    INSERT INTO book_copies (book_id, inventory_no, acquired_on)
    SELECT b.book_id, 'BULK-' || b.book_id || '-' || k, CURRENT_DATE - 1500
    FROM books b
    CROSS JOIN LATERAL generate_series(1, 1 + (b.book_id % 3)) k
    WHERE b.isbn LIKE 'BULK-%';

    -- читатели
    INSERT INTO readers (library_card_no, last_name, first_name, phone, email, address, registered_on)
    SELECT 'B-' || lpad(g::text, 6, '0'),
           surnames[1 + floor(random()*20)::int],
           names[1 + floor(random()*10)::int],
           '+7' || (9000000000 + g),
           'bulk' || g || '@example.com',
           'ул. Тестовая, ' || g,
           CURRENT_DATE - 1200
    FROM generate_series(1, n_readers) g;

    -- выдачи: берутся только 70% экземпляров => часть книг остаётся «никогда не выдавалась»
    SELECT array_agg(copy_id ORDER BY copy_id) INTO copy_ids
    FROM (SELECT copy_id FROM book_copies WHERE inventory_no LIKE 'BULK-%' ORDER BY copy_id
          LIMIT (SELECT (count(*) * 0.7)::int FROM book_copies WHERE inventory_no LIKE 'BULK-%')) s;

    SELECT coalesce(max(loan_id), 0) INTO first_loan FROM loans;

    INSERT INTO loans (copy_id, reader_id, librarian_id, loaned_on, due_on)
    SELECT copy_ids[1 + floor(random()*array_length(copy_ids,1))::int],
           (SELECT min(reader_id) FROM readers WHERE library_card_no LIKE 'B-%') + floor(random()*n_readers)::int,
           lib_ids[1 + floor(random()*array_length(lib_ids,1))::int],
           d, d + 14
    FROM (SELECT CURRENT_DATE - floor(random()*1095)::int AS d FROM generate_series(1, n_loans)) x;

    -- все синтетические выдачи возвращены (чтобы статусы экземпляров остались согласованными)
    INSERT INTO loan_returns (loan_id, librarian_id, returned_on, condition)
    SELECT l.loan_id, l.librarian_id, LEAST(CURRENT_DATE, l.loaned_on + floor(random()*20)::int), 'good'
    FROM loans l
    WHERE l.loan_id > first_loan;
END $$;

ALTER TABLE book_copies  ENABLE TRIGGER USER;
ALTER TABLE loans        ENABLE TRIGGER USER;
ALTER TABLE loan_returns ENABLE TRIGGER USER;

ANALYZE;   -- свежая статистика: без неё планировщик строит планы «вслепую»

SELECT (SELECT count(*) FROM books)        AS books,
       (SELECT count(*) FROM book_copies)  AS copies,
       (SELECT count(*) FROM readers)      AS readers,
       (SELECT count(*) FROM loans)        AS loans;

-- ============================================================================
-- ЧАСТЬ B. «БЫЛО»: два проблемных запроса
-- ============================================================================

-- Прогрев кэша: сразу после загрузки часть страниц ещё читается с диска и ставятся
-- hint-биты, что исказило бы сравнение. Сравниваем «тёплое с тёплым».
SELECT count(*) AS warmup_books FROM books WHERE title ILIKE '%лунного маяка%';
SELECT count(*) AS warmup_never FROM books b
WHERE NOT EXISTS (SELECT 1 FROM book_copies c JOIN loans l ON l.copy_id = c.copy_id WHERE c.book_id = b.book_id);

-- B1. Поиск по части названия. Читатель вводит «лунного маяка».
--     Обычный индекс idx_books_title (B-tree) тут бесполезен: шаблон начинается с «%»,
--     B-tree умеет искать только по началу строки. Ожидаем Seq Scan по всей таблице.
EXPLAIN (ANALYZE, BUFFERS)
SELECT book_id, title FROM books WHERE title ILIKE '%лунного маяка%';

-- B2. «Какие книги никогда не выдавались» (ни один экземпляр ни разу не выдавали).
EXPLAIN (ANALYZE, BUFFERS)
SELECT b.book_id, b.title
FROM books b
WHERE NOT EXISTS (
    SELECT 1
    FROM book_copies c
    JOIN loans l ON l.copy_id = c.copy_id
    WHERE c.book_id = b.book_id
);

-- Эталонные результаты «до» — для сверки после миграции
CREATE TEMP TABLE before_search AS
    SELECT book_id FROM books WHERE title ILIKE '%лунного маяка%';
CREATE TEMP TABLE before_never AS
    SELECT b.book_id FROM books b
    WHERE NOT EXISTS (SELECT 1 FROM book_copies c JOIN loans l ON l.copy_id = c.copy_id WHERE c.book_id = b.book_id);

-- ============================================================================
-- ЧАСТЬ C. МИГРАЦИЯ «БЫЛО -> СТАЛО»
-- (в продакшене: каждый шаг — отдельная миграция; индексы на живой таблице
--  создают как CREATE INDEX CONCURRENTLY вне транзакции, чтобы не блокировать запись;
--  здесь — обычный CREATE INDEX, чтобы файл одинаково работал в psql / DBeaver / pgAdmin)
-- ============================================================================

-- C1. Расширение pg_trgm: индексы по триграммам (кусочкам по 3 символа) ускоряют LIKE '%...%'.
--     Ставим в схему public (а не library), чтобы DROP SCHEMA library не трогал расширение.
CREATE EXTENSION IF NOT EXISTS pg_trgm SCHEMA public;

-- Самопроверка локали: для кириллицы триграммы должны строиться. Если пусто —
-- база создана с локалью C без поддержки Unicode, см. README («Если поиск не ускорился»).
DO $$
BEGIN
    ASSERT cardinality(show_trgm('маяк')) > 0,
           'pg_trgm не видит кириллицу: пересоздайте БД с UTF-8 локалью (см. README)';
END $$;

-- C2. Индекс для поиска по подстроке (LIKE / ILIKE '%…%'), устойчив к регистру
CREATE INDEX idx_books_title_trgm ON books USING gin (title gin_trgm_ops);

-- C3. Полнотекстовый поиск с русской морфологией: «лунный маяк» найдёт «лунного маяка».
--     Генерируемая колонка пересчитывается сама при INSERT/UPDATE title.
--     ВНИМАНИЕ: ADD COLUMN ... GENERATED ... STORED переписывает таблицу целиком (на больших
--     таблицах — окно блокировки; в проде делают в тихое время или через пакетную перекладку).
ALTER TABLE books
    ADD COLUMN title_tsv tsvector
    GENERATED ALWAYS AS (to_tsvector('russian', title)) STORED;
CREATE INDEX idx_books_title_fts ON books USING gin (title_tsv);

-- C4. «Никогда не выдавались»: прямой NOT EXISTS по индексам loans(copy_id, ...) и
--     book_copies(book_id) уже работает, но пересчитывается при каждом обращении.
--     Заводим представление (всегда актуальное) и материализованную витрину (быстрая, но
--     обновляется по расписанию). Витрина же отвечает на другие вопросы:
--     сколько экземпляров/выдач у книги, когда её брали последний раз.
CREATE VIEW v_books_never_loaned AS
SELECT b.book_id, b.title, b.publication_year
FROM books b
WHERE NOT EXISTS (
    SELECT 1
    FROM book_copies c
    JOIN loans l ON l.copy_id = c.copy_id
    WHERE c.book_id = b.book_id
);

CREATE MATERIALIZED VIEW mv_book_loan_stats AS
SELECT b.book_id,
       count(DISTINCT c.copy_id) AS copies_count,
       count(l.loan_id)          AS loans_count,
       max(l.loaned_on)          AS last_loaned_on
FROM books b
LEFT JOIN book_copies c ON c.book_id = b.book_id
LEFT JOIN loans l       ON l.copy_id = c.copy_id
GROUP BY b.book_id;

-- UNIQUE-индекс обязателен: без него нельзя REFRESH ... CONCURRENTLY (обновление без блокировки чтения)
CREATE UNIQUE INDEX uq_mv_book_loan_stats ON mv_book_loan_stats (book_id);
CREATE INDEX idx_mv_book_never ON mv_book_loan_stats (book_id) WHERE loans_count = 0;

ANALYZE books;
ANALYZE mv_book_loan_stats;

-- C5. Права: новые объекты нужны библиотекарю, но не должны открывать лишнего
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'lib_librarian') THEN
        GRANT SELECT ON v_books_never_loaned, mv_book_loan_stats TO lib_librarian;
    END IF;
END $$;

-- ============================================================================
-- ЧАСТЬ D. «СТАЛО»
-- ============================================================================

-- Прогрев (как и в части B): повторный запуск, чтобы не сравнивать «холодное» с «тёплым»
SELECT count(*) AS warmup_trgm FROM books WHERE title ILIKE '%лунного маяка%';
SELECT count(*) AS warmup_fts  FROM books WHERE title_tsv @@ plainto_tsquery('russian', 'лунный маяк');
SELECT count(*) AS warmup_mv   FROM mv_book_loan_stats WHERE loans_count = 0;

-- D1. Тот же поиск: теперь Bitmap Index Scan по idx_books_title_trgm
EXPLAIN (ANALYZE, BUFFERS)
SELECT book_id, title FROM books WHERE title ILIKE '%лунного маяка%';

-- D2. Поиск с морфологией (находит «лунный маяк», «лунного маяка», «лунным маяком»…)
EXPLAIN (ANALYZE, BUFFERS)
SELECT book_id, title FROM books WHERE title_tsv @@ plainto_tsquery('russian', 'лунный маяк');

-- D3. «Никогда не выдавались» через витрину
EXPLAIN (ANALYZE, BUFFERS)
SELECT b.book_id, b.title
FROM mv_book_loan_stats s
JOIN books b ON b.book_id = s.book_id
WHERE s.loans_count = 0;

-- D4. Проверка корректности: результаты после миграции совпадают с эталоном «до»
DO $$
BEGIN
    ASSERT NOT EXISTS (SELECT book_id FROM books WHERE title ILIKE '%лунного маяка%' EXCEPT SELECT book_id FROM before_search)
       AND NOT EXISTS (SELECT book_id FROM before_search EXCEPT SELECT book_id FROM books WHERE title ILIKE '%лунного маяка%'),
       'Результат поиска изменился после создания индекса';
    ASSERT NOT EXISTS (SELECT book_id FROM v_books_never_loaned EXCEPT SELECT book_id FROM before_never)
       AND NOT EXISTS (SELECT book_id FROM before_never EXCEPT SELECT book_id FROM v_books_never_loaned),
       'v_books_never_loaned отличается от исходного запроса';
    ASSERT NOT EXISTS (SELECT book_id FROM mv_book_loan_stats WHERE loans_count = 0 EXCEPT SELECT book_id FROM before_never)
       AND NOT EXISTS (SELECT book_id FROM before_never EXCEPT SELECT book_id FROM mv_book_loan_stats WHERE loans_count = 0),
       'Витрина даёт другой список «никогда не выдавались»';
    ASSERT (SELECT count(*) FROM books WHERE title_tsv @@ plainto_tsquery('russian', 'лунный маяк'))
         >= (SELECT count(*) FROM before_search),
       'Морфологический поиск должен находить не меньше, чем точная подстрока';
    RAISE NOTICE 'OK: после миграции результаты совпадают с эталоном «до» (поиск: % строк, никогда не выдавались: % книг)',
        (SELECT count(*) FROM before_search), (SELECT count(*) FROM before_never);
END $$;

-- ============================================================================
-- ЧАСТЬ E. Эксплуатация и решения «на вырост»
-- ============================================================================
-- E1. Обновление витрины: по расписанию (pg_cron / cron / планировщик ОС), например раз в ночь:
--       REFRESH MATERIALIZED VIEW CONCURRENTLY library.mv_book_loan_stats;
--     CONCURRENTLY не блокирует читателей на время пересчёта. Свежесть данных — «на вчера»;
--     если нужна точность «сейчас» — читайте v_books_never_loaned.
REFRESH MATERIALIZED VIEW CONCURRENTLY mv_book_loan_stats;

-- E2. Что осознанно НЕ делали (на 400 000 выдач это лишнее; решение пересмотреть при росте):
--   * партиционирование loans по loaned_on (PARTITION BY RANGE) — имеет смысл с десятков
--     миллионов строк или если нужно быстро отсекать старые годы (DETACH PARTITION);
--   * шардирование/реплики — до миллионов читателей не нужны.
-- E3. Цена индексов: GIN-индексы ускоряют чтение, но замедляют запись в books
--     (а в библиотеке книги добавляют редко — компромисс выгодный). Размер индексов:
SELECT indexrelid::regclass AS index_name,
       pg_size_pretty(pg_relation_size(indexrelid)) AS size
FROM pg_index
WHERE indrelid = 'library.books'::regclass
ORDER BY pg_relation_size(indexrelid) DESC;
