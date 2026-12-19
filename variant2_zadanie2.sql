-- ============================================================================
-- Вариант 2. «Библиотека». ЗАДАНИЕ 2. Схема БД (14 таблиц, PK/FK/CHECK/индексы)
-- СУБД: PostgreSQL 15+ (проверено на 16)
--
-- Заказчик: «Читатели, книги, экземпляры (у книги может быть несколько копий),
--   авторы (у книги может быть несколько авторов), издательства, жанры, выдачи,
--   возвраты, штрафы, сотрудники-библиотекари, брони. Хочу историю по каждому
--   экземпляру.»
--
-- Запуск: на любой БД; скрипт пересоздаёт схему library с нуля (DROP ... CASCADE).
-- Порядок файлов: zadanie2 -> zadanie3 -> zadanie3_demo -> zadanie4.
-- ER-диаграмма: docs/erd.puml (+ docs/erd.png).
--
-- Что такое «книга» и «экземпляр» (допущение A-05):
--   books       — издание (название, год, издательство, ISBN): один раз в каталоге;
--   book_copies — физический экземпляр этого издания (инвентарный номер, полка, статус).
--   Выдаётся всегда экземпляр, а не книга.
-- ============================================================================

DROP SCHEMA IF EXISTS library CASCADE;
CREATE SCHEMA library;
SET search_path TO library, public;

-- ---------------------------------------------------------------------------
-- 1. Справочники каталога
-- ---------------------------------------------------------------------------
CREATE TABLE publishers (
    publisher_id integer GENERATED ALWAYS AS IDENTITY,
    name         text NOT NULL,
    city         text,
    CONSTRAINT pk_publishers      PRIMARY KEY (publisher_id),
    CONSTRAINT uq_publishers_name UNIQUE (name),
    CONSTRAINT ck_publishers_name CHECK (btrim(name) <> '')
);

CREATE TABLE genres (
    genre_id integer GENERATED ALWAYS AS IDENTITY,
    name     text NOT NULL,
    CONSTRAINT pk_genres      PRIMARY KEY (genre_id),
    CONSTRAINT uq_genres_name UNIQUE (name),
    CONSTRAINT ck_genres_name CHECK (btrim(name) <> '')
);

CREATE TABLE authors (
    author_id  integer GENERATED ALWAYS AS IDENTITY,
    full_name  text NOT NULL,
    birth_year smallint,
    CONSTRAINT pk_authors      PRIMARY KEY (author_id),
    CONSTRAINT ck_authors_name CHECK (btrim(full_name) <> ''),
    CONSTRAINT ck_authors_year CHECK (birth_year IS NULL OR birth_year BETWEEN 1 AND 2100)
    -- full_name намеренно НЕ уникален: полные тёзки возможны (допущение A-06)
);

-- ---------------------------------------------------------------------------
-- 2. Книги, авторство, экземпляры
-- ---------------------------------------------------------------------------
CREATE TABLE books (
    book_id          integer GENERATED ALWAYS AS IDENTITY,
    title            text     NOT NULL,
    publication_year smallint,
    publisher_id     integer  NOT NULL,
    genre_id         integer  NOT NULL,
    isbn             text,
    CONSTRAINT pk_books           PRIMARY KEY (book_id),
    CONSTRAINT uq_books_isbn      UNIQUE (isbn),
    CONSTRAINT ck_books_title     CHECK (btrim(title) <> ''),
    CONSTRAINT ck_books_year      CHECK (publication_year IS NULL OR publication_year BETWEEN 1400 AND 2100),
    CONSTRAINT fk_books_publisher FOREIGN KEY (publisher_id) REFERENCES publishers (publisher_id),
    CONSTRAINT fk_books_genre     FOREIGN KEY (genre_id)     REFERENCES genres (genre_id)
);

-- Связь «многие-ко-многим»: у книги несколько авторов, у автора несколько книг
CREATE TABLE book_authors (
    book_id      integer  NOT NULL,
    author_id    integer  NOT NULL,
    author_order smallint NOT NULL DEFAULT 1,   -- порядок авторов на обложке
    CONSTRAINT pk_book_authors        PRIMARY KEY (book_id, author_id),
    CONSTRAINT ck_book_authors_order  CHECK (author_order > 0),
    CONSTRAINT fk_book_authors_book   FOREIGN KEY (book_id)   REFERENCES books (book_id)     ON DELETE CASCADE,
    CONSTRAINT fk_book_authors_author FOREIGN KEY (author_id) REFERENCES authors (author_id)
);

CREATE TABLE book_copies (
    copy_id      integer GENERATED ALWAYS AS IDENTITY,
    book_id      integer NOT NULL,
    inventory_no text    NOT NULL,                       -- инвентарный номер на корешке
    status       text    NOT NULL DEFAULT 'available',   -- меняется ТОЛЬКО триггерами (задание 3) и админом
    acquired_on  date    NOT NULL DEFAULT CURRENT_DATE,
    shelf_code   text,
    CONSTRAINT pk_book_copies    PRIMARY KEY (copy_id),
    CONSTRAINT uq_copies_inv_no  UNIQUE (inventory_no),
    CONSTRAINT ck_copies_status  CHECK (status IN ('available', 'on_loan', 'under_repair', 'written_off')),
    CONSTRAINT fk_copies_book    FOREIGN KEY (book_id) REFERENCES books (book_id)
);

-- ---------------------------------------------------------------------------
-- 3. Люди: читатели и библиотекари
-- ---------------------------------------------------------------------------
CREATE TABLE readers (
    reader_id       integer GENERATED ALWAYS AS IDENTITY,
    library_card_no text    NOT NULL,                    -- номер читательского билета
    last_name       text    NOT NULL,
    first_name      text    NOT NULL,
    middle_name     text,
    birth_date      date,
    phone           text,
    email           text,                                -- ПДн: скрыто от библиотекаря (задание 3)
    address         text,                                -- ПДн: скрыто от библиотекаря (задание 3)
    registered_on   date    NOT NULL DEFAULT CURRENT_DATE,
    is_active       boolean NOT NULL DEFAULT true,       -- false = билет заблокирован/закрыт
    CONSTRAINT pk_readers        PRIMARY KEY (reader_id),
    CONSTRAINT uq_readers_card   UNIQUE (library_card_no),
    CONSTRAINT ck_readers_names  CHECK (btrim(last_name) <> '' AND btrim(first_name) <> ''),
    CONSTRAINT ck_readers_phone  CHECK (phone IS NULL OR phone ~ '^\+?[0-9]{10,15}$'),
    CONSTRAINT ck_readers_email  CHECK (email IS NULL OR email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
    CONSTRAINT ck_readers_birth  CHECK (birth_date IS NULL OR birth_date >= DATE '1900-01-01')
);

CREATE TABLE librarians (
    librarian_id integer GENERATED ALWAYS AS IDENTITY,
    full_name    text    NOT NULL,
    hired_on     date    NOT NULL DEFAULT CURRENT_DATE,
    is_active    boolean NOT NULL DEFAULT true,
    CONSTRAINT pk_librarians      PRIMARY KEY (librarian_id),
    CONSTRAINT ck_librarians_name CHECK (btrim(full_name) <> '')
);

-- ---------------------------------------------------------------------------
-- 4. Выдачи и возвраты
-- ---------------------------------------------------------------------------
-- Выдача: факт «экземпляр X отдали читателю Y в день D до срока T».
CREATE TABLE loans (
    loan_id      bigint  GENERATED ALWAYS AS IDENTITY,
    copy_id      integer NOT NULL,
    reader_id    integer NOT NULL,
    librarian_id integer NOT NULL,                       -- кто выдал
    loaned_on    date    NOT NULL DEFAULT CURRENT_DATE,
    due_on       date    NOT NULL,                       -- если не задан — триггер ставит loaned_on + 14 дней
    CONSTRAINT pk_loans           PRIMARY KEY (loan_id),
    CONSTRAINT ck_loans_dates     CHECK (due_on >= loaned_on),
    CONSTRAINT fk_loans_copy      FOREIGN KEY (copy_id)      REFERENCES book_copies (copy_id),
    CONSTRAINT fk_loans_reader    FOREIGN KEY (reader_id)    REFERENCES readers (reader_id),
    CONSTRAINT fk_loans_librarian FOREIGN KEY (librarian_id) REFERENCES librarians (librarian_id)
);

-- Возврат — отдельная запись (loan_id UNIQUE: одну выдачу можно закрыть только один раз).
-- Выдача без записи в loan_returns = книга ещё у читателя.
CREATE TABLE loan_returns (
    return_id    bigint  GENERATED ALWAYS AS IDENTITY,
    loan_id      bigint  NOT NULL,
    librarian_id integer NOT NULL,                       -- кто принял
    returned_on  date    NOT NULL DEFAULT CURRENT_DATE,
    condition    text    NOT NULL DEFAULT 'good',        -- 'damaged' -> экземпляр уходит в ремонт
    note         text,
    CONSTRAINT pk_loan_returns           PRIMARY KEY (return_id),
    CONSTRAINT uq_loan_returns_loan      UNIQUE (loan_id),
    CONSTRAINT ck_loan_returns_condition CHECK (condition IN ('good', 'damaged')),
    CONSTRAINT fk_loan_returns_loan      FOREIGN KEY (loan_id)      REFERENCES loans (loan_id),
    CONSTRAINT fk_loan_returns_librarian FOREIGN KEY (librarian_id) REFERENCES librarians (librarian_id)
);

-- ---------------------------------------------------------------------------
-- 5. Штрафы
-- ---------------------------------------------------------------------------
-- Тариф действует в интервале дат; пересечение интервалов запрещено EXCLUDE-ограничением.
CREATE TABLE fine_tariffs (
    tariff_id       integer GENERATED ALWAYS AS IDENTITY,
    name            text          NOT NULL,
    per_day_amount  numeric(8,2)  NOT NULL,              -- сколько стоит один день просрочки
    grace_days      smallint      NOT NULL DEFAULT 0,    -- сколько дней просрочки не штрафуем
    max_amount      numeric(10,2),                       -- потолок штрафа за одну выдачу (NULL = без потолка)
    valid_from      date          NOT NULL,
    valid_to        date,                                -- NULL = действует до отмены
    CONSTRAINT pk_fine_tariffs  PRIMARY KEY (tariff_id),
    CONSTRAINT ck_tariffs_rate  CHECK (per_day_amount > 0),
    CONSTRAINT ck_tariffs_grace CHECK (grace_days >= 0),
    CONSTRAINT ck_tariffs_max   CHECK (max_amount IS NULL OR max_amount > 0),
    CONSTRAINT ck_tariffs_dates CHECK (valid_to IS NULL OR valid_to >= valid_from),
    CONSTRAINT ex_tariffs_no_overlap EXCLUDE USING gist (daterange(valid_from, valid_to, '[]') WITH &&)
);

CREATE TABLE fines (
    fine_id      bigint  GENERATED ALWAYS AS IDENTITY,
    loan_id      bigint  NOT NULL,                       -- один штраф на одну просроченную выдачу
    tariff_id    integer NOT NULL,                       -- по какому тарифу посчитан
    overdue_days integer NOT NULL,                       -- фактическая просрочка в днях
    amount       numeric(10,2) NOT NULL,
    status       text    NOT NULL DEFAULT 'unpaid',
    created_at   timestamptz NOT NULL DEFAULT now(),
    paid_at      timestamptz,
    CONSTRAINT pk_fines         PRIMARY KEY (fine_id),
    CONSTRAINT uq_fines_loan    UNIQUE (loan_id),
    CONSTRAINT ck_fines_days    CHECK (overdue_days > 0),
    CONSTRAINT ck_fines_amount  CHECK (amount > 0),
    CONSTRAINT ck_fines_status  CHECK (status IN ('unpaid', 'paid', 'waived')),
    CONSTRAINT ck_fines_paid_at CHECK ((status = 'paid') = (paid_at IS NOT NULL)),
    CONSTRAINT fk_fines_loan    FOREIGN KEY (loan_id)   REFERENCES loans (loan_id),
    CONSTRAINT fk_fines_tariff  FOREIGN KEY (tariff_id) REFERENCES fine_tariffs (tariff_id)
);

-- ---------------------------------------------------------------------------
-- 6. Брони
-- ---------------------------------------------------------------------------
-- Бронируется издание (book), а не конкретный экземпляр: какой экземпляр отдать — решает библиотекарь.
CREATE TABLE reservations (
    reservation_id bigint  GENERATED ALWAYS AS IDENTITY,
    reader_id      integer NOT NULL,
    book_id        integer NOT NULL,
    reserved_at    timestamptz NOT NULL DEFAULT now(),
    expires_at     timestamptz NOT NULL,
    status         text    NOT NULL DEFAULT 'active',
    CONSTRAINT pk_reservations        PRIMARY KEY (reservation_id),
    CONSTRAINT ck_reservations_status CHECK (status IN ('active', 'fulfilled', 'cancelled', 'expired')),
    CONSTRAINT ck_reservations_dates  CHECK (expires_at > reserved_at),
    CONSTRAINT fk_reservations_reader FOREIGN KEY (reader_id) REFERENCES readers (reader_id),
    CONSTRAINT fk_reservations_book   FOREIGN KEY (book_id)   REFERENCES books (book_id)
);

-- ---------------------------------------------------------------------------
-- 7. История экземпляра («Хочу историю по каждому экземпляру»)
-- ---------------------------------------------------------------------------
-- Журнал заполняют триггеры (задание 3); вручную сюда пишут только админы.
CREATE TABLE copy_events (
    event_id     bigint  GENERATED ALWAYS AS IDENTITY,
    copy_id      integer NOT NULL,
    event_type   text    NOT NULL,
    event_on     date    NOT NULL DEFAULT CURRENT_DATE,  -- бизнес-дата события
    created_at   timestamptz NOT NULL DEFAULT now(),     -- когда запись реально появилась в журнале
    loan_id      bigint,                                 -- для issued / returned
    librarian_id integer,
    note         text,
    CONSTRAINT pk_copy_events       PRIMARY KEY (event_id),
    CONSTRAINT ck_copy_events_type  CHECK (event_type IN
        ('received', 'issued', 'returned', 'sent_to_repair', 'repaired', 'written_off')),
    CONSTRAINT fk_copy_events_copy      FOREIGN KEY (copy_id)      REFERENCES book_copies (copy_id),
    CONSTRAINT fk_copy_events_loan      FOREIGN KEY (loan_id)      REFERENCES loans (loan_id),
    CONSTRAINT fk_copy_events_librarian FOREIGN KEY (librarian_id) REFERENCES librarians (librarian_id)
);

-- ---------------------------------------------------------------------------
-- ИНДЕКСЫ
-- PK и UNIQUE индексируются автоматически. Ниже — то, что PostgreSQL сам НЕ создаёт:
-- индексы на внешние ключи (для JOIN и быстрого контроля FK) и под типовые запросы.
-- ---------------------------------------------------------------------------
CREATE INDEX idx_books_title          ON books (title);                    -- точный поиск / сортировка; для поиска «по подстроке» не помогает (см. задание 4)
CREATE INDEX idx_books_publisher      ON books (publisher_id);
CREATE INDEX idx_books_genre          ON books (genre_id);
CREATE INDEX idx_book_authors_author  ON book_authors (author_id);         -- «все книги автора»; book_id покрыт PK
CREATE INDEX idx_copies_book          ON book_copies (book_id);

CREATE INDEX idx_loans_copy_date      ON loans (copy_id, loaned_on DESC);  -- история экземпляра
CREATE INDEX idx_loans_reader_date    ON loans (reader_id, loaned_on DESC);-- история читателя
CREATE INDEX idx_loans_loaned_on      ON loans (loaned_on);                -- отчёты за период

CREATE UNIQUE INDEX uq_readers_email  ON readers (lower(email)) WHERE email IS NOT NULL;
CREATE INDEX idx_readers_name         ON readers (lower(last_name), lower(first_name));

CREATE INDEX idx_fines_unpaid         ON fines (created_at) WHERE status = 'unpaid';   -- частичный: только долги

CREATE INDEX idx_reservations_book_active ON reservations (book_id) WHERE status = 'active';
CREATE UNIQUE INDEX uq_reservations_active ON reservations (reader_id, book_id) WHERE status = 'active';
                                       -- читатель не может держать две активные брони на одну книгу

CREATE INDEX idx_copy_events_copy     ON copy_events (copy_id, event_on, event_id);

-- Индексы на loans.librarian_id, loan_returns.librarian_id, fines.tariff_id и т.п. не создаём
-- сознательно: по ним не фильтруют и не удаляют родителей — лишний индекс замедляет вставки (допущение A-20).

-- ---------------------------------------------------------------------------
-- Комментарии к объектам (видны в DBeaver / pgAdmin)
-- ---------------------------------------------------------------------------
COMMENT ON TABLE books        IS 'Издание: название, год, издательство, жанр, ISBN';
COMMENT ON TABLE book_copies  IS 'Физический экземпляр издания; статус меняют триггеры';
COMMENT ON TABLE loans        IS 'Выдача экземпляра читателю; нет строки в loan_returns = книга на руках';
COMMENT ON TABLE loan_returns IS 'Возврат по выдаче (1:1 с loans); триггер создаёт штраф при просрочке';
COMMENT ON TABLE fines        IS 'Штраф за просрочку; создаётся только триггером';
COMMENT ON TABLE copy_events  IS 'Журнал событий экземпляра: поступил/выдан/возвращён/ремонт/списан';
COMMENT ON COLUMN book_copies.status IS 'available | on_loan | under_repair | written_off';
COMMENT ON COLUMN readers.email      IS 'Персональные данные: недоступны роли lib_librarian';
COMMENT ON COLUMN readers.address    IS 'Персональные данные: недоступны роли lib_librarian';

-- Контрольный вывод: список таблиц схемы
SELECT table_name FROM information_schema.tables
WHERE table_schema = 'library' AND table_type = 'BASE TABLE'
ORDER BY table_name;
