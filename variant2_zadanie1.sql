-- ============================================================================
-- Вариант 2. «Библиотека». ЗАДАНИЕ 1. Нормализация (0НФ -> 1НФ -> 2НФ -> 3НФ -> BCNF)
-- СУБД: PostgreSQL 15+ (проверено на 16)
--
-- Заказчик: «Таблица: Книга; Автор; Год; Издательство; Жанр; Читатель;
--            Телефон; Дата выдачи; Да... Хочу разнести.»
--
-- Скрипт самодостаточен: работает в отдельной схеме norm_demo и не трогает
-- рабочую схему library из задания 2. На каждом шаге:
--   1) DDL нового состояния,
--   2) перенос данных из предыдущего шага,
--   3) проверка, что исходную таблицу можно восстановить без потерь и без лишних строк.
-- Подробное текстовое обоснование каждого шага: docs/normalization.md
-- ============================================================================

DROP SCHEMA IF EXISTS norm_demo CASCADE;
CREATE SCHEMA norm_demo;
SET search_path TO norm_demo;

-- ----------------------------------------------------------------------------
-- ШАГ 0. Исходная «плоская» таблица из Excel (как есть, 0НФ)
-- ----------------------------------------------------------------------------
-- В задании заголовок обрезан («Дата выдачи; Да...»). Допущение A-01:
-- последний столбец — «Дата возврата».
CREATE TABLE flat_excel (
    book_title        text,     -- «Книга»
    authors           text,     -- «Автор»: в одной ячейке может быть несколько авторов через запятую
    publication_year  integer,  -- «Год» (допущение A-02: год издания)
    publisher         text,     -- «Издательство»
    genre             text,     -- «Жанр»
    reader_name       text,     -- «Читатель»
    phone             text,     -- «Телефон»
    issue_date        date,     -- «Дата выдачи»
    return_date       date      -- «Дата возврата» (NULL = книга ещё на руках)
);

INSERT INTO flat_excel VALUES
 ('Война и мир',        'Толстой Л.Н.',            1869, 'Эксмо',  'Роман',          'Иванов И.И.',  '+79121110001', '2025-01-10', '2025-01-24'),
 ('Война и мир',        'Толстой Л.Н.',            1869, 'Эксмо',  'Роман',          'Петрова А.С.', '+79221110002', '2025-03-05', NULL),
 ('Золотой телёнок',    'Ильф И.А., Петров Е.П.',  1931, 'АСТ',    'Сатира',         'Петрова А.С.', '+79221110002', '2025-02-01', '2025-02-10'),
 ('Мастер и Маргарита', 'Булгаков М.А.',           1967, 'Эксмо',  'Роман',          'Сидоров П.П.', '+79031110003', '2025-02-14', '2025-03-01'),
 ('Двенадцать стульев', 'Ильф И.А., Петров Е.П.',  1928, 'АСТ',    'Сатира',         'Иванов И.И.',  '+79121110001', '2025-02-20', '2025-03-02'),
 ('Мастер и Маргарита', 'Булгаков М.А.',           1967, 'Эксмо',  'Роман',          'Иванов И.И.',  '+79121110001', '2025-04-01', '2025-04-15'),
 ('Евгений Онегин',     'Пушкин А.С.',             1833, 'Азбука', 'Роман в стихах', 'Сидоров П.П.', '+79031110003', '2025-04-10', NULL);

-- Аномалии, которые видны уже здесь (их и лечит нормализация):
--  * обновление: сменился телефон Петровой -> править нужно 2 строки, забыли одну -> два телефона у одного человека;
--  * вставка: нельзя завести книгу, которую ещё никто не брал (нет читателя и даты выдачи);
--  * удаление: удалив единственную выдачу «Евгения Онегина», теряем и саму книгу;
--  * ячейка «Ильф И.А., Петров Е.П.» не атомарна -> нельзя посчитать выдачи по автору обычным GROUP BY.

-- ----------------------------------------------------------------------------
-- ФУНКЦИОНАЛЬНЫЕ ЗАВИСИМОСТИ (ФЗ) и допущения, на которых они держатся
--   A-03: название книги определяет издание: book_title -> year, publisher, genre
--   A-04: в учебной плоской таблице ФИО читателя уникально: reader_name -> phone
--   ФЗ-1: book_title                          -> publication_year, publisher, genre
--   ФЗ-2: reader_name                         -> phone
--   ФЗ-3: book_title, reader_name, issue_date -> return_date
-- Ниже ФЗ проверяются на данных: запрос возвращает строки, ЕСЛИ зависимость нарушена.
-- ----------------------------------------------------------------------------
DO $$
BEGIN
    ASSERT NOT EXISTS (SELECT 1 FROM flat_excel GROUP BY book_title
                       HAVING count(DISTINCT (publication_year, publisher, genre)) > 1),
           'ФЗ-1 нарушена: у одной книги разные год/издательство/жанр';
    ASSERT NOT EXISTS (SELECT 1 FROM flat_excel GROUP BY reader_name
                       HAVING count(DISTINCT phone) > 1),
           'ФЗ-2 нарушена: у одного читателя разные телефоны';
    ASSERT NOT EXISTS (SELECT 1 FROM flat_excel GROUP BY book_title, reader_name, issue_date
                       HAVING count(DISTINCT return_date) > 1),
           'ФЗ-3 нарушена: одна выдача с разными датами возврата';
    RAISE NOTICE 'OK: ФЗ-1, ФЗ-2, ФЗ-3 выполняются на данных';
END $$;

-- ----------------------------------------------------------------------------
-- ШАГ 1. Первая нормальная форма (1НФ)
-- Требование: все значения атомарны, нет повторяющихся групп.
-- Что делаем: ячейку «Ильф И.А., Петров Е.П.» раскладываем в отдельные строки.
-- Ключ: (book_title, author_name, reader_name, issue_date) — автор входит в ключ,
--       потому что выдача книги двух авторов теперь занимает две строки.
-- ----------------------------------------------------------------------------
CREATE TABLE nf1_loan_flat (
    book_title        text    NOT NULL,
    author_name       text    NOT NULL,
    publication_year  integer NOT NULL,
    publisher         text    NOT NULL,
    genre             text    NOT NULL,
    reader_name       text    NOT NULL,
    phone             text    NOT NULL,
    issue_date        date    NOT NULL,
    return_date       date,
    PRIMARY KEY (book_title, author_name, reader_name, issue_date)
);

INSERT INTO nf1_loan_flat
SELECT f.book_title, btrim(t.author_name), f.publication_year, f.publisher, f.genre,
       f.reader_name, f.phone, f.issue_date, f.return_date
FROM flat_excel f
CROSS JOIN LATERAL regexp_split_to_table(f.authors, ',') AS t(author_name);

DO $$
BEGIN
    ASSERT (SELECT count(*) FROM nf1_loan_flat) = 9,
           '1НФ: ожидалось 7 исходных строк + 2 за счёт двух соавторов = 9';
    RAISE NOTICE 'OK 1НФ: 7 строк Excel стали 9 атомарных строк';
END $$;

-- ----------------------------------------------------------------------------
-- ШАГ 2. Вторая нормальная форма (2НФ)
-- Требование: 1НФ + каждый неключевой атрибут зависит от ВСЕГО составного ключа.
-- Частичные зависимости (от части ключа) в nf1_loan_flat:
--   ФЗ-1: book_title -> year, publisher, genre         (часть ключа: book_title)
--   ФЗ-2: reader_name -> phone                         (часть ключа: reader_name)
--   ФЗ-3: (book_title, reader_name, issue_date) -> return_date  (нет author_name)
-- Декомпозиция: каждая ФЗ уходит в свою таблицу, детерминант становится её ключом.
-- Попутно это снимает независимую связь «книга ↠ автор» (многозначную зависимость):
-- авторы книги не зависят от того, кто и когда её брал.
-- ----------------------------------------------------------------------------
CREATE TABLE nf2_book (
    book_title        text PRIMARY KEY,
    publication_year  integer NOT NULL,
    publisher         text    NOT NULL,
    genre             text    NOT NULL
);
CREATE TABLE nf2_reader (
    reader_name text PRIMARY KEY,
    phone       text NOT NULL
);
CREATE TABLE nf2_book_author (
    book_title  text NOT NULL REFERENCES nf2_book,
    author_name text NOT NULL,
    PRIMARY KEY (book_title, author_name)
);
CREATE TABLE nf2_loan (
    book_title  text NOT NULL REFERENCES nf2_book,
    reader_name text NOT NULL REFERENCES nf2_reader,
    issue_date  date NOT NULL,
    return_date date,
    PRIMARY KEY (book_title, reader_name, issue_date)
);

-- DISTINCT + PRIMARY KEY: если бы ФЗ на данных нарушалась, вставка упала бы на дубле ключа.
INSERT INTO nf2_book        SELECT DISTINCT book_title, publication_year, publisher, genre FROM nf1_loan_flat;
INSERT INTO nf2_reader      SELECT DISTINCT reader_name, phone FROM nf1_loan_flat;
INSERT INTO nf2_book_author SELECT DISTINCT book_title, author_name FROM nf1_loan_flat;
INSERT INTO nf2_loan        SELECT DISTINCT book_title, reader_name, issue_date, return_date FROM nf1_loan_flat;

-- Проверка «соединение без потерь»: JOIN даёт ровно исходное отношение 1НФ.
CREATE VIEW nf2_restored AS
SELECT b.book_title, ba.author_name, b.publication_year, b.publisher, b.genre,
       r.reader_name, r.phone, l.issue_date, l.return_date
FROM nf2_loan l
JOIN nf2_book b         ON b.book_title  = l.book_title
JOIN nf2_book_author ba ON ba.book_title = l.book_title
JOIN nf2_reader r       ON r.reader_name = l.reader_name;

DO $$
BEGIN
    ASSERT NOT EXISTS (SELECT * FROM nf2_restored EXCEPT SELECT * FROM nf1_loan_flat), '2НФ: в восстановленных данных есть лишние строки';
    ASSERT NOT EXISTS (SELECT * FROM nf1_loan_flat EXCEPT SELECT * FROM nf2_restored), '2НФ: при декомпозиции потеряны строки';
    RAISE NOTICE 'OK 2НФ: декомпозиция без потерь (EXCEPT в обе стороны пуст)';
END $$;

-- ----------------------------------------------------------------------------
-- ШАГ 3. Третья нормальная форма (3НФ)
-- Требование: 2НФ + нет транзитивных зависимостей неключевых атрибутов от ключа
-- (для каждой ФЗ X -> A: X — суперключ, либо A входит в какой-то ключ).
--
-- Проверка по каждой таблице шага 2:
--   nf2_book:  неключевые year, publisher, genre. Между собой ФЗ нет
--              (издательство не определяет жанр/год, жанр не определяет издательство).
--   nf2_reader: единственный неключевой атрибут phone.
--   nf2_book_author, nf2_loan: транзитивных цепочек нет.
-- ВЫВОД: на исходных столбцах формально 3НФ уже выполняется.
--
-- Но мы всё равно выносим издательства, жанры и авторов в справочники:
--  * заказчик в п.2 называет их самостоятельными сущностями; у издательства сразу
--    появится город, и тогда возникнет цепочка book -> publisher -> city, то есть
--    настоящая транзитивная зависимость (ловим её заранее, а не после миграции);
--  * переименование издательства — одна правка вместо тысяч строк (аномалия обновления);
--  * авторы нужны как отдельная сущность для связи «многие-ко-многим» и отчёта по авторам.
-- Честно: это решение по смыслу предметной области, а не требование 3НФ.
-- ----------------------------------------------------------------------------
CREATE TABLE nf3_publisher (
    publisher_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name         text NOT NULL UNIQUE
);
CREATE TABLE nf3_genre (
    genre_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name     text NOT NULL UNIQUE
);
CREATE TABLE nf3_author (
    author_id   integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    author_name text NOT NULL UNIQUE
);
CREATE TABLE nf3_book (
    book_title       text PRIMARY KEY,
    publication_year integer NOT NULL,
    publisher_id     integer NOT NULL REFERENCES nf3_publisher,
    genre_id         integer NOT NULL REFERENCES nf3_genre
);
CREATE TABLE nf3_book_author (
    book_title text    NOT NULL REFERENCES nf3_book,
    author_id  integer NOT NULL REFERENCES nf3_author,
    PRIMARY KEY (book_title, author_id)
);
CREATE TABLE nf3_reader (
    reader_name text PRIMARY KEY,
    phone       text NOT NULL
);
CREATE TABLE nf3_loan (
    book_title  text NOT NULL REFERENCES nf3_book,
    reader_name text NOT NULL REFERENCES nf3_reader,
    issue_date  date NOT NULL,
    return_date date,
    PRIMARY KEY (book_title, reader_name, issue_date)
);

INSERT INTO nf3_publisher (name)        SELECT DISTINCT publisher   FROM nf2_book        ORDER BY 1;
INSERT INTO nf3_genre (name)            SELECT DISTINCT genre       FROM nf2_book        ORDER BY 1;
INSERT INTO nf3_author (author_name)    SELECT DISTINCT author_name FROM nf2_book_author ORDER BY 1;
INSERT INTO nf3_book
SELECT b.book_title, b.publication_year, p.publisher_id, g.genre_id
FROM nf2_book b
JOIN nf3_publisher p ON p.name = b.publisher
JOIN nf3_genre g     ON g.name = b.genre;
INSERT INTO nf3_book_author
SELECT ba.book_title, a.author_id
FROM nf2_book_author ba JOIN nf3_author a ON a.author_name = ba.author_name;
INSERT INTO nf3_reader SELECT * FROM nf2_reader;
INSERT INTO nf3_loan   SELECT * FROM nf2_loan;

CREATE VIEW nf3_restored AS
SELECT b.book_title, a.author_name, b.publication_year, p.name AS publisher, g.name AS genre,
       r.reader_name, r.phone, l.issue_date, l.return_date
FROM nf3_loan l
JOIN nf3_book b         ON b.book_title  = l.book_title
JOIN nf3_publisher p    ON p.publisher_id = b.publisher_id
JOIN nf3_genre g        ON g.genre_id     = b.genre_id
JOIN nf3_book_author ba ON ba.book_title  = l.book_title
JOIN nf3_author a       ON a.author_id    = ba.author_id
JOIN nf3_reader r       ON r.reader_name  = l.reader_name;

DO $$
BEGIN
    ASSERT NOT EXISTS (SELECT * FROM nf3_restored EXCEPT SELECT * FROM nf1_loan_flat), '3НФ: лишние строки';
    ASSERT NOT EXISTS (SELECT * FROM nf1_loan_flat EXCEPT SELECT * FROM nf3_restored), '3НФ: потерянные строки';
    RAISE NOTICE 'OK 3НФ: данные восстанавливаются без потерь';
END $$;

-- ----------------------------------------------------------------------------
-- ШАГ 4. Нормальная форма Бойса-Кодда (BCNF)
-- Требование: для КАЖДОЙ нетривиальной ФЗ X -> Y левая часть X — суперключ.
--
--   nf3_publisher: publisher_id -> name; name -> publisher_id   (оба — ключи)       ✔
--   nf3_genre:     то же                                                           ✔
--   nf3_author:    то же                                                           ✔
--   nf3_book:      book_title -> year, publisher_id, genre_id   (book_title — ключ) ✔
--   nf3_book_author: все атрибуты входят в ключ, нетривиальных ФЗ нет              ✔
--   nf3_reader:    reader_name -> phone   (reader_name — ключ)                     ✔
--   nf3_loan:      (book_title, reader_name, issue_date) -> return_date            ✔
--
-- ВЫВОД: все отношения уже в BCNF, дополнительная декомпозиция не нужна.
-- (BCNF строже 3НФ только если есть ФЗ, где левая часть — не суперключ, а правая —
--  часть ключа; такой в нашей модели нет. Если бы телефон был уникален
--  (phone -> reader_name), в nf3_reader оба атрибута были бы потенциальными ключами —
--  BCNF сохранилась бы.)
--
-- ЧТО ДАЛЬШЕ: natural-ключи book_title и reader_name в реальной системе не годятся —
-- названия и ФИО повторяются (допущения A-03/A-04 нужны только для учебного
-- шага). В рабочей схеме (задание 2) они заменены суррогатными ключами,
-- добавлены экземпляры книг, выдачи/возвраты, штрафы, брони и т.д.
-- ----------------------------------------------------------------------------

-- Итог: сколько строк в каждом отношении
SELECT 'nf3_publisher' AS relation, count(*) FROM nf3_publisher UNION ALL
SELECT 'nf3_genre',        count(*) FROM nf3_genre        UNION ALL
SELECT 'nf3_author',       count(*) FROM nf3_author       UNION ALL
SELECT 'nf3_book',         count(*) FROM nf3_book         UNION ALL
SELECT 'nf3_book_author',  count(*) FROM nf3_book_author  UNION ALL
SELECT 'nf3_reader',       count(*) FROM nf3_reader       UNION ALL
SELECT 'nf3_loan',         count(*) FROM nf3_loan;
