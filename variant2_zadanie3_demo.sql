-- ============================================================================
-- Вариант 2. «Библиотека». ДЕМО к заданию 3: тестовые данные + проверка каждой механики
-- СУБД: PostgreSQL 15+ (проверено на 16)
-- Порядок: zadanie2 -> zadanie3 -> ЭТОТ ФАЙЛ (один раз на свежей схеме; для повторного
-- запуска пересоздайте схему: zadanie2, zadanie3, затем снова этот файл).
--
-- Все даты — относительно CURRENT_DATE, поэтому демо работает в любой день и отчёт
-- «за последний год» всегда содержит данные.
-- Данные о выдачах и возвратах вносятся ЧЕРЕЗ обычные INSERT в loans / loan_returns:
-- штрафы, статусы и журнал создают триггеры — руками их никто не заполняет.
-- Проверки сделаны через ASSERT: если правило сломано, скрипт упадёт с понятным текстом.
-- ============================================================================

SET search_path TO library, public;

-- ---------------------------------------------------------------------------
-- 1. Справочные данные и каталог
-- ---------------------------------------------------------------------------
INSERT INTO publishers (name, city) VALUES
    ('Эксмо', 'Москва'), ('АСТ', 'Москва'), ('Азбука', 'Санкт-Петербург'), ('Наука', 'Москва');

INSERT INTO genres (name) VALUES
    ('Роман'), ('Сатира'), ('Фантастика'), ('Поэзия'), ('Драматургия'), ('Научпоп');

INSERT INTO authors (full_name, birth_year) VALUES
    ('Толстой Лев Николаевич', 1828),    ('Достоевский Фёдор Михайлович', 1821),
    ('Булгаков Михаил Афанасьевич', 1891), ('Ильф Илья Арнольдович', 1897),
    ('Петров Евгений Петрович', 1902),   ('Пушкин Александр Сергеевич', 1799),
    ('Стругацкий Аркадий Натанович', 1925), ('Стругацкий Борис Натанович', 1933),
    ('Чехов Антон Павлович', 1860),      ('Хокинг Стивен', 1942);

INSERT INTO books (title, publication_year, publisher_id, genre_id, isbn)
SELECT v.title, v.yr, p.publisher_id, g.genre_id, v.isbn
FROM (VALUES
    ('Война и мир',                      2018, 'Эксмо',  'Роман',       '978-5-04-000001-1'),
    ('Преступление и наказание',         2019, 'АСТ',    'Роман',       '978-5-17-000002-2'),
    ('Мастер и Маргарита',               2020, 'Эксмо',  'Роман',       '978-5-04-000003-3'),
    ('Двенадцать стульев',               2017, 'АСТ',    'Сатира',      '978-5-17-000004-4'),
    ('Золотой телёнок',                  2017, 'АСТ',    'Сатира',      '978-5-17-000005-5'),
    ('Евгений Онегин',                   2015, 'Азбука', 'Поэзия',      '978-5-389-00006-6'),
    ('Понедельник начинается в субботу', 2016, 'АСТ',    'Фантастика',  '978-5-17-000007-7'),
    ('Пикник на обочине',                2016, 'АСТ',    'Фантастика',  '978-5-17-000008-8'),
    ('Вишнёвый сад',                     2014, 'Азбука', 'Драматургия', '978-5-389-00009-9'),
    ('Краткая история времени',          2018, 'Наука',  'Научпоп',     '978-5-02-000010-0')
) AS v(title, yr, publisher, genre, isbn)
JOIN publishers p ON p.name = v.publisher
JOIN genres g     ON g.name = v.genre;

INSERT INTO book_authors (book_id, author_id, author_order)
SELECT b.book_id, a.author_id, v.ord
FROM (VALUES
    ('Война и мир',                      'Толстой Лев Николаевич',        1),
    ('Преступление и наказание',         'Достоевский Фёдор Михайлович',  1),
    ('Мастер и Маргарита',               'Булгаков Михаил Афанасьевич',   1),
    ('Двенадцать стульев',               'Ильф Илья Арнольдович',         1),
    ('Двенадцать стульев',               'Петров Евгений Петрович',       2),
    ('Золотой телёнок',                  'Ильф Илья Арнольдович',         1),
    ('Золотой телёнок',                  'Петров Евгений Петрович',       2),
    ('Евгений Онегин',                   'Пушкин Александр Сергеевич',    1),
    ('Понедельник начинается в субботу', 'Стругацкий Аркадий Натанович',  1),
    ('Понедельник начинается в субботу', 'Стругацкий Борис Натанович',    2),
    ('Пикник на обочине',                'Стругацкий Аркадий Натанович',  1),
    ('Пикник на обочине',                'Стругацкий Борис Натанович',    2),
    ('Вишнёвый сад',                     'Чехов Антон Павлович',          1),
    ('Краткая история времени',          'Хокинг Стивен',                 1)
) AS v(title, author, ord)
JOIN books b   ON b.title = v.title
JOIN authors a ON a.full_name = v.author;

-- Экземпляры (приход 900+ дней назад — раньше любых выдач). Триггер сам пишет событие 'received'.
INSERT INTO book_copies (book_id, inventory_no, acquired_on, shelf_code)
SELECT b.book_id, v.inv, CURRENT_DATE - v.days_ago, v.shelf
FROM (VALUES
    ('INV-0001', 'Война и мир',                      900, 'A-01'),
    ('INV-0002', 'Война и мир',                      900, 'A-01'),
    ('INV-0003', 'Мастер и Маргарита',               880, 'A-02'),
    ('INV-0004', 'Преступление и наказание',         870, 'A-03'),
    ('INV-0005', 'Двенадцать стульев',               860, 'B-01'),
    ('INV-0006', 'Золотой телёнок',                  860, 'B-01'),
    ('INV-0007', 'Евгений Онегин',                   850, 'C-01'),
    ('INV-0008', 'Понедельник начинается в субботу', 840, 'D-01'),
    ('INV-0009', 'Пикник на обочине',                840, 'D-01'),
    ('INV-0010', 'Вишнёвый сад',                     830, 'E-01'),
    ('INV-0011', 'Краткая история времени',          820, 'F-01'),
    ('INV-0012', 'Мастер и Маргарита',               800, 'A-02')
) AS v(inv, title, days_ago, shelf)
JOIN books b ON b.title = v.title;

INSERT INTO readers (library_card_no, last_name, first_name, middle_name, birth_date, phone, email, address, is_active) VALUES
    ('L-0001', 'Иванов',   'Иван',    'Иванович',     '1990-05-14', '+79121110001', 'ivanov@example.com',   'г. Екатеринбург, ул. Ленина, 1-12',   true),
    ('L-0002', 'Петрова',  'Анна',    'Сергеевна',    '1985-11-02', '+79221110002', 'petrova@example.com',  'г. Екатеринбург, ул. Мира, 5-34',     true),
    ('L-0003', 'Сидоров',  'Пётр',    'Петрович',     '1978-03-21', '+79031110003', 'sidorov@example.com',  'г. Екатеринбург, ул. Химиков, 8-7',   true),
    ('L-0004', 'Кузнецова','Мария',   'Олеговна',     '2001-07-30', '+79041110004', 'kuznetsova@example.com','г. Екатеринбург, пр. Космонавтов, 3-90', true),
    ('L-0005', 'Смирнов',  'Алексей', 'Викторович',   '1995-01-09', '+79051110005', 'smirnov@example.com',  'г. Екатеринбург, ул. Заводская, 11-3', true),
    ('L-0006', 'Орлова',   'Дарья',   'Андреевна',    '1999-09-17', '+79061110006', 'orlova@example.com',   'г. Екатеринбург, ул. Садовая, 2-15',  false);

INSERT INTO librarians (full_name, hired_on) VALUES
    ('Морозова Елена Павловна', CURRENT_DATE - 1500),
    ('Волков Дмитрий Игоревич', CURRENT_DATE - 700);

-- Тариф: 5 ₽ за день просрочки, 1 день льготы, потолок 300 ₽ за одну выдачу
INSERT INTO fine_tariffs (name, per_day_amount, grace_days, max_amount, valid_from, valid_to)
VALUES ('Базовый тариф', 5.00, 1, 300.00, DATE '2020-01-01', NULL);

-- ---------------------------------------------------------------------------
-- 2. История выдач и возвратов (через обычные INSERT: срабатывают триггеры)
--    loaned_ago / returned_ago — «сколько дней назад»; returned_ago NULL = книга на руках
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE demo_plan (inv_no text, card_no text, loaned_ago int, returned_ago int, cond text);
INSERT INTO demo_plan VALUES
    ('INV-0001','L-0001',400,390,'good'),
    ('INV-0001','L-0002',150,140,'good'),
    ('INV-0001','L-0003',100, 80,'good'),   -- опоздание 6 дн -> 5 штрафуемых * 5 = 25.00
    ('INV-0001','L-0004', 20, 10,'good'),
    ('INV-0002','L-0005',250,150,'good'),   -- опоздание 86 дн -> 85*5=425 -> потолок 300.00
    ('INV-0002','L-0001', 50, 45,'good'),
    ('INV-0003','L-0002',200,150,'good'),   -- опоздание 36 дн -> 35*5 = 175.00
    ('INV-0003','L-0003', 30, 28,'good'),
    ('INV-0004','L-0004', 90, 88,'good'),
    ('INV-0004','L-0005', 40,  5,'damaged'),-- опоздание 21 дн -> 20*5 = 100.00, экземпляр уходит в ремонт
    ('INV-0005','L-0001',120,110,'good'),
    ('INV-0005','L-0002', 60, 40,'good'),   -- опоздание 6 дн -> 25.00
    ('INV-0006','L-0003', 70, 60,'good'),
    ('INV-0006','L-0004', 10,NULL,'good'),  -- на руках, срок ещё не вышел
    ('INV-0007','L-0005',300,295,'good'),
    ('INV-0007','L-0001', 35,NULL,'good'),  -- на руках, ПРОСРОЧЕНА (срок вышел 21 день назад)
    ('INV-0008','L-0002', 25, 20,'good'),
    ('INV-0008','L-0003', 19,  4,'good'),   -- опоздание ровно 1 день = льгота -> штрафа НЕТ
    ('INV-0009','L-0004', 15, 12,'good'),
    ('INV-0009','L-0005',  6,  2,'good');

DO $$
DECLARE
    r       record;
    v_loan  bigint;
    v_lib1  integer;
    v_lib2  integer;
    v_n     integer := 0;
BEGIN
    SELECT min(librarian_id), max(librarian_id) INTO v_lib1, v_lib2 FROM librarians;
    FOR r IN
        SELECT p.*, c.copy_id, rd.reader_id
        FROM demo_plan p
        JOIN book_copies c ON c.inventory_no   = p.inv_no
        JOIN readers rd    ON rd.library_card_no = p.card_no
        ORDER BY p.loaned_ago DESC, p.inv_no
    LOOP
        v_n := v_n + 1;
        INSERT INTO loans (copy_id, reader_id, librarian_id, loaned_on)      -- due_on не задаём: +14 дней ставит триггер
        VALUES (r.copy_id, r.reader_id, CASE WHEN v_n % 2 = 0 THEN v_lib1 ELSE v_lib2 END, CURRENT_DATE - r.loaned_ago)
        RETURNING loan_id INTO v_loan;

        IF r.returned_ago IS NOT NULL THEN
            INSERT INTO loan_returns (loan_id, librarian_id, returned_on, condition)
            VALUES (v_loan, CASE WHEN v_n % 2 = 0 THEN v_lib2 ELSE v_lib1 END,
                    CURRENT_DATE - r.returned_ago, r.cond);
        END IF;
    END LOOP;
    RAISE NOTICE 'Загружено выдач: %', v_n;
END $$;
DROP TABLE demo_plan;

-- ===========================================================================
-- ПРОВЕРКА А. Триггер штрафа
-- ===========================================================================
-- Ожидаем 5 штрафов на общую сумму 625.00:
--   INV-0001/Сидоров 25 | INV-0002/Смирнов 300 (потолок) | INV-0003/Петрова 175 | INV-0004/Смирнов 100 | INV-0005/Петрова 25
-- и НЕТ штрафа у INV-0008/Сидоров (1 день просрочки покрыт льготой).
SELECT c.inventory_no, rd.library_card_no, l.loaned_on, l.due_on, r.returned_on,
       f.overdue_days, f.amount, f.status
FROM fines f
JOIN loans l          ON l.loan_id = f.loan_id
JOIN loan_returns r   ON r.loan_id = f.loan_id
JOIN book_copies c    ON c.copy_id = l.copy_id
JOIN readers rd       ON rd.reader_id = l.reader_id
ORDER BY l.loaned_on;

DO $$
BEGIN
    ASSERT (SELECT count(*) FROM fines) = 5,                              'Ожидалось 5 штрафов';
    ASSERT (SELECT sum(amount) FROM fines) = 625.00,                      'Сумма штрафов должна быть 625.00';
    ASSERT (SELECT max(amount) FROM fines) = 300.00,                      'Потолок штрафа 300.00 не сработал';
    ASSERT NOT EXISTS (SELECT 1 FROM fines f JOIN loans l USING (loan_id)
                       JOIN book_copies c ON c.copy_id = l.copy_id
                       WHERE c.inventory_no = 'INV-0008'),                'Льготный день не должен штрафоваться';
    ASSERT (SELECT count(*) FROM loans) = 20 AND (SELECT count(*) FROM loan_returns) = 18, 'Ожидалось 20 выдач и 18 возвратов';
    RAISE NOTICE 'OK А: штрафы посчитаны верно (5 шт., 625.00; льгота и потолок работают)';
END $$;

-- Статусы экземпляров поддерживают триггеры
SELECT status, count(*) AS copies FROM book_copies GROUP BY status ORDER BY status;
DO $$
BEGIN
    ASSERT (SELECT status FROM book_copies WHERE inventory_no = 'INV-0006') = 'on_loan',       'INV-0006 на руках';
    ASSERT (SELECT status FROM book_copies WHERE inventory_no = 'INV-0007') = 'on_loan',       'INV-0007 на руках';
    ASSERT (SELECT status FROM book_copies WHERE inventory_no = 'INV-0004') = 'under_repair',  'INV-0004 должен быть в ремонте';
    ASSERT (SELECT status FROM book_copies WHERE inventory_no = 'INV-0001') = 'available',     'INV-0001 доступен';
    RAISE NOTICE 'OK А: статусы экземпляров консистентны';
END $$;

-- Книги на руках и просрочка прямо сейчас
SELECT c.inventory_no, b.title, rd.library_card_no, l.loaned_on, l.due_on,
       GREATEST(CURRENT_DATE - l.due_on, 0) AS days_overdue
FROM loans l
JOIN book_copies c ON c.copy_id = l.copy_id
JOIN books b       ON b.book_id = c.book_id
JOIN readers rd    ON rd.reader_id = l.reader_id
WHERE NOT EXISTS (SELECT 1 FROM loan_returns r WHERE r.loan_id = l.loan_id)
ORDER BY l.due_on;

-- Негативные сценарии: триггеры обязаны остановить некорректные операции
DO $$
DECLARE
    v_ok     boolean;
    v_copy   integer;
    v_reader integer;
    v_lib    integer := (SELECT min(librarian_id) FROM librarians);
    v_loan   bigint;
BEGIN
    -- 1) выдать экземпляр, который уже на руках
    v_ok := false;
    BEGIN
        INSERT INTO loans (copy_id, reader_id, librarian_id)
        SELECT (SELECT copy_id FROM book_copies WHERE inventory_no = 'INV-0006'),
               (SELECT reader_id FROM readers WHERE library_card_no = 'L-0001'), v_lib;
    EXCEPTION WHEN raise_exception THEN
        v_ok := true; RAISE NOTICE 'OK (ожидаемая ошибка): %', SQLERRM;
    END;
    ASSERT v_ok, 'Двойная выдача экземпляра не была запрещена';

    -- 2) выдать книгу читателю с заблокированным билетом (L-0006)
    v_ok := false;
    BEGIN
        INSERT INTO loans (copy_id, reader_id, librarian_id)
        SELECT (SELECT copy_id FROM book_copies WHERE inventory_no = 'INV-0010'),
               (SELECT reader_id FROM readers WHERE library_card_no = 'L-0006'), v_lib;
    EXCEPTION WHEN raise_exception THEN
        v_ok := true; RAISE NOTICE 'OK (ожидаемая ошибка): %', SQLERRM;
    END;
    ASSERT v_ok, 'Выдача заблокированному читателю не была запрещена';

    -- 3) выдать экземпляр, который в ремонте
    v_ok := false;
    BEGIN
        INSERT INTO loans (copy_id, reader_id, librarian_id)
        SELECT (SELECT copy_id FROM book_copies WHERE inventory_no = 'INV-0004'),
               (SELECT reader_id FROM readers WHERE library_card_no = 'L-0001'), v_lib;
    EXCEPTION WHEN raise_exception THEN
        v_ok := true; RAISE NOTICE 'OK (ожидаемая ошибка): %', SQLERRM;
    END;
    ASSERT v_ok, 'Выдача экземпляра из ремонта не была запрещена';

    -- 4) вернуть книгу «вчера» относительно выдачи
    v_ok := false;
    SELECT l.loan_id INTO v_loan FROM loans l JOIN book_copies c ON c.copy_id = l.copy_id
     WHERE c.inventory_no = 'INV-0006'
       AND NOT EXISTS (SELECT 1 FROM loan_returns r WHERE r.loan_id = l.loan_id);
    BEGIN
        INSERT INTO loan_returns (loan_id, librarian_id, returned_on)
        VALUES (v_loan, v_lib, CURRENT_DATE - 30);
    EXCEPTION WHEN raise_exception THEN
        v_ok := true; RAISE NOTICE 'OK (ожидаемая ошибка): %', SQLERRM;
    END;
    ASSERT v_ok, 'Возврат раньше выдачи не был запрещён';

    -- 5) повторно закрыть уже закрытую выдачу
    v_ok := false;
    SELECT l.loan_id INTO v_loan FROM loans l JOIN loan_returns r ON r.loan_id = l.loan_id LIMIT 1;
    BEGIN
        INSERT INTO loan_returns (loan_id, librarian_id, returned_on) VALUES (v_loan, v_lib, CURRENT_DATE);
    EXCEPTION WHEN raise_exception THEN
        v_ok := true; RAISE NOTICE 'OK (ожидаемая ошибка): %', SQLERRM;
    END;
    ASSERT v_ok, 'Повторный возврат не был запрещён';

    -- 6) два тарифа с пересекающимися датами
    v_ok := false;
    BEGIN
        INSERT INTO fine_tariffs (name, per_day_amount, valid_from, valid_to)
        VALUES ('Конфликтный', 10, DATE '2024-01-01', DATE '2024-12-31');
    EXCEPTION WHEN exclusion_violation THEN
        v_ok := true; RAISE NOTICE 'OK (ожидаемая ошибка): %', SQLERRM;
    END;
    ASSERT v_ok, 'Пересечение тарифов не было запрещено';
END $$;

-- ===========================================================================
-- ПРОВЕРКА Б. Отчёт: топ-10 самых читаемых авторов за последний год
-- Ожидаем: Толстой — 1-й (5 выдач за год; выдача 400 дней назад в окно не попадает),
-- четыре автора по 4 выдачи (Ильф, Петров, оба Стругацких), затем по 2 (Булгаков,
-- Достоевский, Пушкин). Чехов и Хокинг в отчёте отсутствуют — их никогда не брали.
-- ===========================================================================
SELECT * FROM report_top_authors();

DO $$
BEGIN
    ASSERT (SELECT count(*) FROM report_top_authors()) = 8, 'В отчёте должно быть 8 авторов';
    ASSERT (SELECT author_name FROM report_top_authors() WHERE rank_no = 1) = 'Толстой Лев Николаевич', 'Первым должен быть Толстой';
    ASSERT (SELECT loans_count FROM report_top_authors() WHERE rank_no = 1) = 5, 'У Толстого 5 выдач за год';
    ASSERT (SELECT count(*) FROM report_top_authors() WHERE loans_count = 4) = 4, 'Четыре автора по 4 выдачи';
    ASSERT (SELECT count(*) FROM report_top_authors(CURRENT_DATE - 365, CURRENT_DATE, 3)) = 3, 'LIMIT 3';
    RAISE NOTICE 'OK Б: отчёт «топ авторов» корректен';
END $$;

-- Тот же отчёт за произвольный период и топ-3:
SELECT * FROM report_top_authors(CURRENT_DATE - 90, CURRENT_DATE, 3);

-- ===========================================================================
-- История экземпляра (требование «хочу историю по каждому экземпляру»)
-- Для INV-0004: поступил -> выдан -> возвращён -> выдан -> возвращён повреждённым -> ремонт
-- ===========================================================================
SELECT event_on, event_type, library_card_no, reader_name, librarian_name
FROM v_copy_history
WHERE inventory_no = 'INV-0004'
ORDER BY event_on, event_id;

DO $$
BEGIN
    ASSERT (SELECT string_agg(event_type, ' > ' ORDER BY event_on, event_id) FROM v_copy_history WHERE inventory_no = 'INV-0004')
           = 'received > issued > returned > issued > returned > sent_to_repair',
           'История INV-0004 не совпала с ожидаемой';
    RAISE NOTICE 'OK: история экземпляра ведётся автоматически';
END $$;

-- ===========================================================================
-- ПРОВЕРКА В. Приватность: библиотекарь видит только ФИО и номер билета
-- ===========================================================================
-- Под ролью библиотекаря (владелец/суперпользователь переключается через SET ROLE):
SET ROLE lib_librarian;
SELECT * FROM v_readers_for_librarian ORDER BY reader_id;   -- есть ФИО и номер билета, нет email/адреса/телефона
RESET ROLE;

DO $$
DECLARE
    v_denied boolean;
    v_copy   integer;
    v_reader integer;
    v_lib    integer := (SELECT max(librarian_id) FROM librarians);
    v_loan   bigint;
    v_fine   bigint;
BEGIN
    SET LOCAL ROLE lib_librarian;     -- действует до конца этого блока

    -- запрещено: читать таблицу readers целиком или её колонку email
    v_denied := false;
    BEGIN PERFORM email FROM readers LIMIT 1;
    EXCEPTION WHEN insufficient_privilege THEN v_denied := true; END;
    ASSERT v_denied, 'Библиотекарь не должен читать readers.email';

    v_denied := false;
    BEGIN PERFORM * FROM readers LIMIT 1;
    EXCEPTION WHEN insufficient_privilege THEN v_denied := true; END;
    ASSERT v_denied, 'Библиотекарь не должен читать таблицу readers';

    -- в view этих колонок просто нет
    v_denied := false;
    BEGIN PERFORM address FROM v_readers_for_librarian LIMIT 1;
    EXCEPTION WHEN undefined_column THEN v_denied := true; END;
    ASSERT v_denied, 'В view не должно быть колонки address';

    -- запрещено: руками выписывать штраф или менять статус экземпляра, обходя триггеры
    v_denied := false;
    BEGIN INSERT INTO fines (loan_id, tariff_id, overdue_days, amount) VALUES (1, 1, 1, 1);
    EXCEPTION WHEN insufficient_privilege THEN v_denied := true; END;
    ASSERT v_denied, 'Библиотекарь не должен вставлять штрафы напрямую';

    v_denied := false;
    BEGIN UPDATE book_copies SET status = 'available';
    EXCEPTION WHEN insufficient_privilege THEN v_denied := true; END;
    ASSERT v_denied, 'Библиотекарь не должен менять статус экземпляра напрямую';

    -- разрешено: рабочий процесс — найти читателя по view, выдать и принять книгу
    SELECT reader_id INTO v_reader FROM v_readers_for_librarian WHERE library_card_no = 'L-0001';
    SELECT copy_id   INTO v_copy   FROM book_copies WHERE inventory_no = 'INV-0012';
    INSERT INTO loans (copy_id, reader_id, librarian_id) VALUES (v_copy, v_reader, v_lib) RETURNING loan_id INTO v_loan;
    INSERT INTO loan_returns (loan_id, librarian_id) VALUES (v_loan, v_lib);
    ASSERT (SELECT status FROM book_copies WHERE copy_id = v_copy) = 'available', 'Статус вернулся в available';

    -- разрешено: принять оплату штрафа (колоночное право UPDATE(status, paid_at))
    SELECT fine_id INTO v_fine FROM fines ORDER BY fine_id LIMIT 1;
    UPDATE fines SET status = 'paid', paid_at = now() WHERE fine_id = v_fine;
    ASSERT (SELECT status FROM fines WHERE fine_id = v_fine) = 'paid', 'Оплата штрафа принята';

    -- но изменить СУММУ штрафа нельзя (нет права на колонку amount)
    v_denied := false;
    BEGIN UPDATE fines SET amount = 1 WHERE fine_id = v_fine;
    EXCEPTION WHEN insufficient_privilege THEN v_denied := true; END;
    ASSERT v_denied, 'Библиотекарь не должен менять сумму штрафа';

    RESET ROLE;
    RAISE NOTICE 'OK В: роль lib_librarian не видит ПДн и работает через триггеры';
END $$;

-- Итоговая сводка по данным
SELECT 'publishers' AS tbl, count(*) FROM publishers UNION ALL
SELECT 'genres',       count(*) FROM genres       UNION ALL
SELECT 'authors',      count(*) FROM authors      UNION ALL
SELECT 'books',        count(*) FROM books        UNION ALL
SELECT 'book_authors', count(*) FROM book_authors UNION ALL
SELECT 'book_copies',  count(*) FROM book_copies  UNION ALL
SELECT 'readers',      count(*) FROM readers      UNION ALL
SELECT 'librarians',   count(*) FROM librarians   UNION ALL
SELECT 'loans',        count(*) FROM loans        UNION ALL
SELECT 'loan_returns', count(*) FROM loan_returns UNION ALL
SELECT 'fine_tariffs', count(*) FROM fine_tariffs UNION ALL
SELECT 'fines',        count(*) FROM fines        UNION ALL
SELECT 'copy_events',  count(*) FROM copy_events;
