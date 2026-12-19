--
-- PostgreSQL database dump
--


-- Dumped from database version 16.15 (Ubuntu 16.15-0ubuntu0.24.04.1)
-- Dumped by pg_dump version 16.15 (Ubuntu 16.15-0ubuntu0.24.04.1)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: library; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA library;


--
-- Name: pg_trgm; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA public;


--
-- Name: EXTENSION pg_trgm; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON EXTENSION pg_trgm IS 'text similarity measurement and index searching based on trigrams';


--
-- Name: fn_copies_after_insert(); Type: FUNCTION; Schema: library; Owner: -
--

CREATE FUNCTION library.fn_copies_after_insert() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'library', 'public'
    AS $$
BEGIN
    INSERT INTO copy_events (copy_id, event_type, event_on, note)
    VALUES (NEW.copy_id, 'received', NEW.acquired_on, 'Поступил в фонд');
    RETURN NULL;
END $$;


--
-- Name: fn_copies_status_changed(); Type: FUNCTION; Schema: library; Owner: -
--

CREATE FUNCTION library.fn_copies_status_changed() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'library', 'public'
    AS $$
DECLARE
    v_type text;
BEGIN
    v_type := CASE
        WHEN NEW.status = 'under_repair'                              THEN 'sent_to_repair'
        WHEN NEW.status = 'written_off'                               THEN 'written_off'
        WHEN NEW.status = 'available' AND OLD.status = 'under_repair' THEN 'repaired'
    END;
    IF v_type IS NOT NULL THEN
        INSERT INTO copy_events (copy_id, event_type, event_on)
        VALUES (NEW.copy_id, v_type, CURRENT_DATE);
    END IF;
    RETURN NULL;
END $$;


--
-- Name: fn_loans_after_insert(); Type: FUNCTION; Schema: library; Owner: -
--

CREATE FUNCTION library.fn_loans_after_insert() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'library', 'public'
    AS $$
BEGIN
    INSERT INTO copy_events (copy_id, event_type, event_on, loan_id, librarian_id)
    VALUES (NEW.copy_id, 'issued', NEW.loaned_on, NEW.loan_id, NEW.librarian_id);
    RETURN NULL;
END $$;


--
-- Name: fn_loans_before_insert(); Type: FUNCTION; Schema: library; Owner: -
--

CREATE FUNCTION library.fn_loans_before_insert() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'library', 'public'
    AS $$
DECLARE
    v_status text;
    v_active boolean;
BEGIN
    -- FOR UPDATE: два кассира одновременно не выдадут один и тот же экземпляр —
    -- второй будет ждать первого и увидит уже статус on_loan.
    SELECT status INTO v_status FROM book_copies WHERE copy_id = NEW.copy_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Экземпляр % не найден', NEW.copy_id;
    END IF;
    IF v_status <> 'available' THEN
        RAISE EXCEPTION 'Экземпляр % нельзя выдать: статус «%»', NEW.copy_id, v_status;
    END IF;

    SELECT is_active INTO v_active FROM readers WHERE reader_id = NEW.reader_id;
    IF v_active IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Читатель % не найден или его билет заблокирован', NEW.reader_id;
    END IF;

    -- Срок возврата по умолчанию — 14 дней (допущение A-12)
    IF NEW.due_on IS NULL THEN
        NEW.due_on := NEW.loaned_on + 14;
    END IF;

    UPDATE book_copies SET status = 'on_loan' WHERE copy_id = NEW.copy_id;
    RETURN NEW;
END $$;


--
-- Name: fn_returns_after_insert(); Type: FUNCTION; Schema: library; Owner: -
--

CREATE FUNCTION library.fn_returns_after_insert() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'library', 'public'
    AS $$
DECLARE
    v_copy_id    integer;
    v_due_on     date;
    v_overdue    integer;
    v_tariff     fine_tariffs%ROWTYPE;
    v_chargeable integer;
    v_amount     numeric(10,2);
BEGIN
    SELECT copy_id, due_on INTO v_copy_id, v_due_on FROM loans WHERE loan_id = NEW.loan_id;

    -- 1) экземпляр снова доступен (или уходит в ремонт, если вернули повреждённым)
    UPDATE book_copies
       SET status = CASE WHEN NEW.condition = 'damaged' THEN 'under_repair' ELSE 'available' END
     WHERE copy_id = v_copy_id;

    -- 2) журнал экземпляра
    INSERT INTO copy_events (copy_id, event_type, event_on, loan_id, librarian_id, note)
    VALUES (v_copy_id, 'returned', NEW.returned_on, NEW.loan_id, NEW.librarian_id, NEW.note);

    -- 3) штраф
    v_overdue := NEW.returned_on - v_due_on;
    IF v_overdue > 0 THEN
        SELECT * INTO v_tariff
          FROM fine_tariffs
         WHERE valid_from <= NEW.returned_on
           AND (valid_to IS NULL OR valid_to >= NEW.returned_on);
        IF NOT FOUND THEN
            -- Лучше отклонить возврат, чем молча потерять штраф. Тариф обязан быть настроен (A-15).
            RAISE EXCEPTION 'Нет действующего штрафного тарифа на %: возврат не проведён', NEW.returned_on;
        END IF;

        v_chargeable := v_overdue - v_tariff.grace_days;
        IF v_chargeable > 0 THEN
            v_amount := v_chargeable * v_tariff.per_day_amount;
            IF v_tariff.max_amount IS NOT NULL THEN
                v_amount := LEAST(v_amount, v_tariff.max_amount);
            END IF;
            INSERT INTO fines (loan_id, tariff_id, overdue_days, amount)
            VALUES (NEW.loan_id, v_tariff.tariff_id, v_overdue, v_amount);
        END IF;
    END IF;
    RETURN NULL;
END $$;


--
-- Name: fn_returns_before_insert(); Type: FUNCTION; Schema: library; Owner: -
--

CREATE FUNCTION library.fn_returns_before_insert() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'library', 'public'
    AS $$
DECLARE
    v_loaned_on date;
BEGIN
    SELECT loaned_on INTO v_loaned_on FROM loans WHERE loan_id = NEW.loan_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Выдача % не найдена', NEW.loan_id;
    END IF;
    IF EXISTS (SELECT 1 FROM loan_returns WHERE loan_id = NEW.loan_id) THEN
        RAISE EXCEPTION 'Выдача % уже закрыта возвратом', NEW.loan_id;
    END IF;
    IF NEW.returned_on < v_loaned_on THEN
        RAISE EXCEPTION 'Дата возврата % раньше даты выдачи %', NEW.returned_on, v_loaned_on;
    END IF;
    RETURN NEW;
END $$;


--
-- Name: report_top_authors(date, date, integer); Type: FUNCTION; Schema: library; Owner: -
--

CREATE FUNCTION library.report_top_authors(p_from date DEFAULT ((CURRENT_DATE - '1 year'::interval))::date, p_to date DEFAULT CURRENT_DATE, p_limit integer DEFAULT 10) RETURNS TABLE(rank_no bigint, author_id integer, author_name text, loans_count bigint, unique_readers bigint)
    LANGUAGE sql STABLE
    AS $$
    WITH stats AS (
        SELECT a.author_id,
               a.full_name                 AS author_name,
               count(*)                    AS loans_count,
               count(DISTINCT l.reader_id) AS unique_readers
        FROM loans l
        JOIN book_copies c  ON c.copy_id  = l.copy_id
        JOIN book_authors ba ON ba.book_id = c.book_id
        JOIN authors a      ON a.author_id = ba.author_id
        WHERE l.loaned_on BETWEEN p_from AND p_to
        GROUP BY a.author_id, a.full_name
    )
    SELECT row_number() OVER (ORDER BY s.loans_count DESC, s.author_name, s.author_id) AS rank_no,
           s.author_id, s.author_name, s.loans_count, s.unique_readers
    FROM stats s
    ORDER BY rank_no
    LIMIT p_limit;
$$;


--
-- Name: FUNCTION report_top_authors(p_from date, p_to date, p_limit integer); Type: COMMENT; Schema: library; Owner: -
--

COMMENT ON FUNCTION library.report_top_authors(p_from date, p_to date, p_limit integer) IS 'Топ-N авторов по числу выдач за период; по умолчанию 10 авторов за последний год';


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: authors; Type: TABLE; Schema: library; Owner: -
--

CREATE TABLE library.authors (
    author_id integer NOT NULL,
    full_name text NOT NULL,
    birth_year smallint,
    CONSTRAINT ck_authors_name CHECK ((btrim(full_name) <> ''::text)),
    CONSTRAINT ck_authors_year CHECK (((birth_year IS NULL) OR ((birth_year >= 1) AND (birth_year <= 2100))))
);


--
-- Name: authors_author_id_seq; Type: SEQUENCE; Schema: library; Owner: -
--

ALTER TABLE library.authors ALTER COLUMN author_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME library.authors_author_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: book_authors; Type: TABLE; Schema: library; Owner: -
--

CREATE TABLE library.book_authors (
    book_id integer NOT NULL,
    author_id integer NOT NULL,
    author_order smallint DEFAULT 1 NOT NULL,
    CONSTRAINT ck_book_authors_order CHECK ((author_order > 0))
);


--
-- Name: book_copies; Type: TABLE; Schema: library; Owner: -
--

CREATE TABLE library.book_copies (
    copy_id integer NOT NULL,
    book_id integer NOT NULL,
    inventory_no text NOT NULL,
    status text DEFAULT 'available'::text NOT NULL,
    acquired_on date DEFAULT CURRENT_DATE NOT NULL,
    shelf_code text,
    CONSTRAINT ck_copies_status CHECK ((status = ANY (ARRAY['available'::text, 'on_loan'::text, 'under_repair'::text, 'written_off'::text])))
);


--
-- Name: TABLE book_copies; Type: COMMENT; Schema: library; Owner: -
--

COMMENT ON TABLE library.book_copies IS 'Физический экземпляр издания; статус меняют триггеры';


--
-- Name: COLUMN book_copies.status; Type: COMMENT; Schema: library; Owner: -
--

COMMENT ON COLUMN library.book_copies.status IS 'available | on_loan | under_repair | written_off';


--
-- Name: book_copies_copy_id_seq; Type: SEQUENCE; Schema: library; Owner: -
--

ALTER TABLE library.book_copies ALTER COLUMN copy_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME library.book_copies_copy_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: books; Type: TABLE; Schema: library; Owner: -
--

CREATE TABLE library.books (
    book_id integer NOT NULL,
    title text NOT NULL,
    publication_year smallint,
    publisher_id integer NOT NULL,
    genre_id integer NOT NULL,
    isbn text,
    title_tsv tsvector GENERATED ALWAYS AS (to_tsvector('russian'::regconfig, title)) STORED,
    CONSTRAINT ck_books_title CHECK ((btrim(title) <> ''::text)),
    CONSTRAINT ck_books_year CHECK (((publication_year IS NULL) OR ((publication_year >= 1400) AND (publication_year <= 2100))))
);


--
-- Name: TABLE books; Type: COMMENT; Schema: library; Owner: -
--

COMMENT ON TABLE library.books IS 'Издание: название, год, издательство, жанр, ISBN';


--
-- Name: books_book_id_seq; Type: SEQUENCE; Schema: library; Owner: -
--

ALTER TABLE library.books ALTER COLUMN book_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME library.books_book_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: copy_events; Type: TABLE; Schema: library; Owner: -
--

CREATE TABLE library.copy_events (
    event_id bigint NOT NULL,
    copy_id integer NOT NULL,
    event_type text NOT NULL,
    event_on date DEFAULT CURRENT_DATE NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    loan_id bigint,
    librarian_id integer,
    note text,
    CONSTRAINT ck_copy_events_type CHECK ((event_type = ANY (ARRAY['received'::text, 'issued'::text, 'returned'::text, 'sent_to_repair'::text, 'repaired'::text, 'written_off'::text])))
);


--
-- Name: TABLE copy_events; Type: COMMENT; Schema: library; Owner: -
--

COMMENT ON TABLE library.copy_events IS 'Журнал событий экземпляра: поступил/выдан/возвращён/ремонт/списан';


--
-- Name: copy_events_event_id_seq; Type: SEQUENCE; Schema: library; Owner: -
--

ALTER TABLE library.copy_events ALTER COLUMN event_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME library.copy_events_event_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: fine_tariffs; Type: TABLE; Schema: library; Owner: -
--

CREATE TABLE library.fine_tariffs (
    tariff_id integer NOT NULL,
    name text NOT NULL,
    per_day_amount numeric(8,2) NOT NULL,
    grace_days smallint DEFAULT 0 NOT NULL,
    max_amount numeric(10,2),
    valid_from date NOT NULL,
    valid_to date,
    CONSTRAINT ck_tariffs_dates CHECK (((valid_to IS NULL) OR (valid_to >= valid_from))),
    CONSTRAINT ck_tariffs_grace CHECK ((grace_days >= 0)),
    CONSTRAINT ck_tariffs_max CHECK (((max_amount IS NULL) OR (max_amount > (0)::numeric))),
    CONSTRAINT ck_tariffs_rate CHECK ((per_day_amount > (0)::numeric))
);


--
-- Name: fine_tariffs_tariff_id_seq; Type: SEQUENCE; Schema: library; Owner: -
--

ALTER TABLE library.fine_tariffs ALTER COLUMN tariff_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME library.fine_tariffs_tariff_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: fines; Type: TABLE; Schema: library; Owner: -
--

CREATE TABLE library.fines (
    fine_id bigint NOT NULL,
    loan_id bigint NOT NULL,
    tariff_id integer NOT NULL,
    overdue_days integer NOT NULL,
    amount numeric(10,2) NOT NULL,
    status text DEFAULT 'unpaid'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    paid_at timestamp with time zone,
    CONSTRAINT ck_fines_amount CHECK ((amount > (0)::numeric)),
    CONSTRAINT ck_fines_days CHECK ((overdue_days > 0)),
    CONSTRAINT ck_fines_paid_at CHECK (((status = 'paid'::text) = (paid_at IS NOT NULL))),
    CONSTRAINT ck_fines_status CHECK ((status = ANY (ARRAY['unpaid'::text, 'paid'::text, 'waived'::text])))
);


--
-- Name: TABLE fines; Type: COMMENT; Schema: library; Owner: -
--

COMMENT ON TABLE library.fines IS 'Штраф за просрочку; создаётся только триггером';


--
-- Name: fines_fine_id_seq; Type: SEQUENCE; Schema: library; Owner: -
--

ALTER TABLE library.fines ALTER COLUMN fine_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME library.fines_fine_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: genres; Type: TABLE; Schema: library; Owner: -
--

CREATE TABLE library.genres (
    genre_id integer NOT NULL,
    name text NOT NULL,
    CONSTRAINT ck_genres_name CHECK ((btrim(name) <> ''::text))
);


--
-- Name: genres_genre_id_seq; Type: SEQUENCE; Schema: library; Owner: -
--

ALTER TABLE library.genres ALTER COLUMN genre_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME library.genres_genre_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: librarians; Type: TABLE; Schema: library; Owner: -
--

CREATE TABLE library.librarians (
    librarian_id integer NOT NULL,
    full_name text NOT NULL,
    hired_on date DEFAULT CURRENT_DATE NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    CONSTRAINT ck_librarians_name CHECK ((btrim(full_name) <> ''::text))
);


--
-- Name: librarians_librarian_id_seq; Type: SEQUENCE; Schema: library; Owner: -
--

ALTER TABLE library.librarians ALTER COLUMN librarian_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME library.librarians_librarian_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: loan_returns; Type: TABLE; Schema: library; Owner: -
--

CREATE TABLE library.loan_returns (
    return_id bigint NOT NULL,
    loan_id bigint NOT NULL,
    librarian_id integer NOT NULL,
    returned_on date DEFAULT CURRENT_DATE NOT NULL,
    condition text DEFAULT 'good'::text NOT NULL,
    note text,
    CONSTRAINT ck_loan_returns_condition CHECK ((condition = ANY (ARRAY['good'::text, 'damaged'::text])))
);


--
-- Name: TABLE loan_returns; Type: COMMENT; Schema: library; Owner: -
--

COMMENT ON TABLE library.loan_returns IS 'Возврат по выдаче (1:1 с loans); триггер создаёт штраф при просрочке';


--
-- Name: loan_returns_return_id_seq; Type: SEQUENCE; Schema: library; Owner: -
--

ALTER TABLE library.loan_returns ALTER COLUMN return_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME library.loan_returns_return_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: loans; Type: TABLE; Schema: library; Owner: -
--

CREATE TABLE library.loans (
    loan_id bigint NOT NULL,
    copy_id integer NOT NULL,
    reader_id integer NOT NULL,
    librarian_id integer NOT NULL,
    loaned_on date DEFAULT CURRENT_DATE NOT NULL,
    due_on date NOT NULL,
    CONSTRAINT ck_loans_dates CHECK ((due_on >= loaned_on))
);


--
-- Name: TABLE loans; Type: COMMENT; Schema: library; Owner: -
--

COMMENT ON TABLE library.loans IS 'Выдача экземпляра читателю; нет строки в loan_returns = книга на руках';


--
-- Name: loans_loan_id_seq; Type: SEQUENCE; Schema: library; Owner: -
--

ALTER TABLE library.loans ALTER COLUMN loan_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME library.loans_loan_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: mv_book_loan_stats; Type: MATERIALIZED VIEW; Schema: library; Owner: -
--

CREATE MATERIALIZED VIEW library.mv_book_loan_stats AS
 SELECT b.book_id,
    count(DISTINCT c.copy_id) AS copies_count,
    count(l.loan_id) AS loans_count,
    max(l.loaned_on) AS last_loaned_on
   FROM ((library.books b
     LEFT JOIN library.book_copies c ON ((c.book_id = b.book_id)))
     LEFT JOIN library.loans l ON ((l.copy_id = c.copy_id)))
  GROUP BY b.book_id
  WITH NO DATA;


--
-- Name: publishers; Type: TABLE; Schema: library; Owner: -
--

CREATE TABLE library.publishers (
    publisher_id integer NOT NULL,
    name text NOT NULL,
    city text,
    CONSTRAINT ck_publishers_name CHECK ((btrim(name) <> ''::text))
);


--
-- Name: publishers_publisher_id_seq; Type: SEQUENCE; Schema: library; Owner: -
--

ALTER TABLE library.publishers ALTER COLUMN publisher_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME library.publishers_publisher_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: readers; Type: TABLE; Schema: library; Owner: -
--

CREATE TABLE library.readers (
    reader_id integer NOT NULL,
    library_card_no text NOT NULL,
    last_name text NOT NULL,
    first_name text NOT NULL,
    middle_name text,
    birth_date date,
    phone text,
    email text,
    address text,
    registered_on date DEFAULT CURRENT_DATE NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    CONSTRAINT ck_readers_birth CHECK (((birth_date IS NULL) OR (birth_date >= '1900-01-01'::date))),
    CONSTRAINT ck_readers_email CHECK (((email IS NULL) OR (email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'::text))),
    CONSTRAINT ck_readers_names CHECK (((btrim(last_name) <> ''::text) AND (btrim(first_name) <> ''::text))),
    CONSTRAINT ck_readers_phone CHECK (((phone IS NULL) OR (phone ~ '^\+?[0-9]{10,15}$'::text)))
);


--
-- Name: COLUMN readers.email; Type: COMMENT; Schema: library; Owner: -
--

COMMENT ON COLUMN library.readers.email IS 'Персональные данные: недоступны роли lib_librarian';


--
-- Name: COLUMN readers.address; Type: COMMENT; Schema: library; Owner: -
--

COMMENT ON COLUMN library.readers.address IS 'Персональные данные: недоступны роли lib_librarian';


--
-- Name: readers_reader_id_seq; Type: SEQUENCE; Schema: library; Owner: -
--

ALTER TABLE library.readers ALTER COLUMN reader_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME library.readers_reader_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: reservations; Type: TABLE; Schema: library; Owner: -
--

CREATE TABLE library.reservations (
    reservation_id bigint NOT NULL,
    reader_id integer NOT NULL,
    book_id integer NOT NULL,
    reserved_at timestamp with time zone DEFAULT now() NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    CONSTRAINT ck_reservations_dates CHECK ((expires_at > reserved_at)),
    CONSTRAINT ck_reservations_status CHECK ((status = ANY (ARRAY['active'::text, 'fulfilled'::text, 'cancelled'::text, 'expired'::text])))
);


--
-- Name: reservations_reservation_id_seq; Type: SEQUENCE; Schema: library; Owner: -
--

ALTER TABLE library.reservations ALTER COLUMN reservation_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME library.reservations_reservation_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: v_books_never_loaned; Type: VIEW; Schema: library; Owner: -
--

CREATE VIEW library.v_books_never_loaned AS
 SELECT book_id,
    title,
    publication_year
   FROM library.books b
  WHERE (NOT (EXISTS ( SELECT 1
           FROM (library.book_copies c
             JOIN library.loans l ON ((l.copy_id = c.copy_id)))
          WHERE (c.book_id = b.book_id))));


--
-- Name: v_copy_history; Type: VIEW; Schema: library; Owner: -
--

CREATE VIEW library.v_copy_history AS
 SELECT e.event_id,
    c.copy_id,
    c.inventory_no,
    b.title,
    e.event_on,
    e.event_type,
    rf.library_card_no,
    concat_ws(' '::text, rf.last_name, rf.first_name, rf.middle_name) AS reader_name,
    lb.full_name AS librarian_name,
    e.note
   FROM (((((library.copy_events e
     JOIN library.book_copies c ON ((c.copy_id = e.copy_id)))
     JOIN library.books b ON ((b.book_id = c.book_id)))
     LEFT JOIN library.loans l ON ((l.loan_id = e.loan_id)))
     LEFT JOIN library.readers rf ON ((rf.reader_id = l.reader_id)))
     LEFT JOIN library.librarians lb ON ((lb.librarian_id = e.librarian_id)));


--
-- Name: v_readers_for_librarian; Type: VIEW; Schema: library; Owner: -
--

CREATE VIEW library.v_readers_for_librarian AS
 SELECT reader_id,
    library_card_no,
    concat_ws(' '::text, last_name, first_name, middle_name) AS full_name
   FROM library.readers r;


--
-- Name: v_top_authors_last_year; Type: VIEW; Schema: library; Owner: -
--

CREATE VIEW library.v_top_authors_last_year AS
 SELECT rank_no,
    author_id,
    author_name,
    loans_count,
    unique_readers
   FROM library.report_top_authors() report_top_authors(rank_no, author_id, author_name, loans_count, unique_readers);


--
-- Name: fine_tariffs ex_tariffs_no_overlap; Type: CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.fine_tariffs
    ADD CONSTRAINT ex_tariffs_no_overlap EXCLUDE USING gist (daterange(valid_from, valid_to, '[]'::text) WITH &&);


--
-- Name: authors pk_authors; Type: CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.authors
    ADD CONSTRAINT pk_authors PRIMARY KEY (author_id);


--
-- Name: book_authors pk_book_authors; Type: CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.book_authors
    ADD CONSTRAINT pk_book_authors PRIMARY KEY (book_id, author_id);


--
-- Name: book_copies pk_book_copies; Type: CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.book_copies
    ADD CONSTRAINT pk_book_copies PRIMARY KEY (copy_id);


--
-- Name: books pk_books; Type: CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.books
    ADD CONSTRAINT pk_books PRIMARY KEY (book_id);


--
-- Name: copy_events pk_copy_events; Type: CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.copy_events
    ADD CONSTRAINT pk_copy_events PRIMARY KEY (event_id);


--
-- Name: fine_tariffs pk_fine_tariffs; Type: CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.fine_tariffs
    ADD CONSTRAINT pk_fine_tariffs PRIMARY KEY (tariff_id);


--
-- Name: fines pk_fines; Type: CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.fines
    ADD CONSTRAINT pk_fines PRIMARY KEY (fine_id);


--
-- Name: genres pk_genres; Type: CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.genres
    ADD CONSTRAINT pk_genres PRIMARY KEY (genre_id);


--
-- Name: librarians pk_librarians; Type: CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.librarians
    ADD CONSTRAINT pk_librarians PRIMARY KEY (librarian_id);


--
-- Name: loan_returns pk_loan_returns; Type: CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.loan_returns
    ADD CONSTRAINT pk_loan_returns PRIMARY KEY (return_id);


--
-- Name: loans pk_loans; Type: CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.loans
    ADD CONSTRAINT pk_loans PRIMARY KEY (loan_id);


--
-- Name: publishers pk_publishers; Type: CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.publishers
    ADD CONSTRAINT pk_publishers PRIMARY KEY (publisher_id);


--
-- Name: readers pk_readers; Type: CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.readers
    ADD CONSTRAINT pk_readers PRIMARY KEY (reader_id);


--
-- Name: reservations pk_reservations; Type: CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.reservations
    ADD CONSTRAINT pk_reservations PRIMARY KEY (reservation_id);


--
-- Name: books uq_books_isbn; Type: CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.books
    ADD CONSTRAINT uq_books_isbn UNIQUE (isbn);


--
-- Name: book_copies uq_copies_inv_no; Type: CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.book_copies
    ADD CONSTRAINT uq_copies_inv_no UNIQUE (inventory_no);


--
-- Name: fines uq_fines_loan; Type: CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.fines
    ADD CONSTRAINT uq_fines_loan UNIQUE (loan_id);


--
-- Name: genres uq_genres_name; Type: CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.genres
    ADD CONSTRAINT uq_genres_name UNIQUE (name);


--
-- Name: loan_returns uq_loan_returns_loan; Type: CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.loan_returns
    ADD CONSTRAINT uq_loan_returns_loan UNIQUE (loan_id);


--
-- Name: publishers uq_publishers_name; Type: CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.publishers
    ADD CONSTRAINT uq_publishers_name UNIQUE (name);


--
-- Name: readers uq_readers_card; Type: CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.readers
    ADD CONSTRAINT uq_readers_card UNIQUE (library_card_no);


--
-- Name: idx_book_authors_author; Type: INDEX; Schema: library; Owner: -
--

CREATE INDEX idx_book_authors_author ON library.book_authors USING btree (author_id);


--
-- Name: idx_books_genre; Type: INDEX; Schema: library; Owner: -
--

CREATE INDEX idx_books_genre ON library.books USING btree (genre_id);


--
-- Name: idx_books_publisher; Type: INDEX; Schema: library; Owner: -
--

CREATE INDEX idx_books_publisher ON library.books USING btree (publisher_id);


--
-- Name: idx_books_title; Type: INDEX; Schema: library; Owner: -
--

CREATE INDEX idx_books_title ON library.books USING btree (title);


--
-- Name: idx_books_title_fts; Type: INDEX; Schema: library; Owner: -
--

CREATE INDEX idx_books_title_fts ON library.books USING gin (title_tsv);


--
-- Name: idx_books_title_trgm; Type: INDEX; Schema: library; Owner: -
--

CREATE INDEX idx_books_title_trgm ON library.books USING gin (title public.gin_trgm_ops);


--
-- Name: idx_copies_book; Type: INDEX; Schema: library; Owner: -
--

CREATE INDEX idx_copies_book ON library.book_copies USING btree (book_id);


--
-- Name: idx_copy_events_copy; Type: INDEX; Schema: library; Owner: -
--

CREATE INDEX idx_copy_events_copy ON library.copy_events USING btree (copy_id, event_on, event_id);


--
-- Name: idx_fines_unpaid; Type: INDEX; Schema: library; Owner: -
--

CREATE INDEX idx_fines_unpaid ON library.fines USING btree (created_at) WHERE (status = 'unpaid'::text);


--
-- Name: idx_loans_copy_date; Type: INDEX; Schema: library; Owner: -
--

CREATE INDEX idx_loans_copy_date ON library.loans USING btree (copy_id, loaned_on DESC);


--
-- Name: idx_loans_loaned_on; Type: INDEX; Schema: library; Owner: -
--

CREATE INDEX idx_loans_loaned_on ON library.loans USING btree (loaned_on);


--
-- Name: idx_loans_reader_date; Type: INDEX; Schema: library; Owner: -
--

CREATE INDEX idx_loans_reader_date ON library.loans USING btree (reader_id, loaned_on DESC);


--
-- Name: idx_mv_book_never; Type: INDEX; Schema: library; Owner: -
--

CREATE INDEX idx_mv_book_never ON library.mv_book_loan_stats USING btree (book_id) WHERE (loans_count = 0);


--
-- Name: idx_readers_name; Type: INDEX; Schema: library; Owner: -
--

CREATE INDEX idx_readers_name ON library.readers USING btree (lower(last_name), lower(first_name));


--
-- Name: idx_reservations_book_active; Type: INDEX; Schema: library; Owner: -
--

CREATE INDEX idx_reservations_book_active ON library.reservations USING btree (book_id) WHERE (status = 'active'::text);


--
-- Name: uq_mv_book_loan_stats; Type: INDEX; Schema: library; Owner: -
--

CREATE UNIQUE INDEX uq_mv_book_loan_stats ON library.mv_book_loan_stats USING btree (book_id);


--
-- Name: uq_readers_email; Type: INDEX; Schema: library; Owner: -
--

CREATE UNIQUE INDEX uq_readers_email ON library.readers USING btree (lower(email)) WHERE (email IS NOT NULL);


--
-- Name: uq_reservations_active; Type: INDEX; Schema: library; Owner: -
--

CREATE UNIQUE INDEX uq_reservations_active ON library.reservations USING btree (reader_id, book_id) WHERE (status = 'active'::text);


--
-- Name: book_copies trg_copies_ai; Type: TRIGGER; Schema: library; Owner: -
--

CREATE TRIGGER trg_copies_ai AFTER INSERT ON library.book_copies FOR EACH ROW EXECUTE FUNCTION library.fn_copies_after_insert();


--
-- Name: book_copies trg_copies_status_au; Type: TRIGGER; Schema: library; Owner: -
--

CREATE TRIGGER trg_copies_status_au AFTER UPDATE OF status ON library.book_copies FOR EACH ROW WHEN ((old.status IS DISTINCT FROM new.status)) EXECUTE FUNCTION library.fn_copies_status_changed();


--
-- Name: loans trg_loans_ai; Type: TRIGGER; Schema: library; Owner: -
--

CREATE TRIGGER trg_loans_ai AFTER INSERT ON library.loans FOR EACH ROW EXECUTE FUNCTION library.fn_loans_after_insert();


--
-- Name: loans trg_loans_bi; Type: TRIGGER; Schema: library; Owner: -
--

CREATE TRIGGER trg_loans_bi BEFORE INSERT ON library.loans FOR EACH ROW EXECUTE FUNCTION library.fn_loans_before_insert();


--
-- Name: loan_returns trg_returns_ai; Type: TRIGGER; Schema: library; Owner: -
--

CREATE TRIGGER trg_returns_ai AFTER INSERT ON library.loan_returns FOR EACH ROW EXECUTE FUNCTION library.fn_returns_after_insert();


--
-- Name: loan_returns trg_returns_bi; Type: TRIGGER; Schema: library; Owner: -
--

CREATE TRIGGER trg_returns_bi BEFORE INSERT ON library.loan_returns FOR EACH ROW EXECUTE FUNCTION library.fn_returns_before_insert();


--
-- Name: book_authors fk_book_authors_author; Type: FK CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.book_authors
    ADD CONSTRAINT fk_book_authors_author FOREIGN KEY (author_id) REFERENCES library.authors(author_id);


--
-- Name: book_authors fk_book_authors_book; Type: FK CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.book_authors
    ADD CONSTRAINT fk_book_authors_book FOREIGN KEY (book_id) REFERENCES library.books(book_id) ON DELETE CASCADE;


--
-- Name: books fk_books_genre; Type: FK CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.books
    ADD CONSTRAINT fk_books_genre FOREIGN KEY (genre_id) REFERENCES library.genres(genre_id);


--
-- Name: books fk_books_publisher; Type: FK CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.books
    ADD CONSTRAINT fk_books_publisher FOREIGN KEY (publisher_id) REFERENCES library.publishers(publisher_id);


--
-- Name: book_copies fk_copies_book; Type: FK CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.book_copies
    ADD CONSTRAINT fk_copies_book FOREIGN KEY (book_id) REFERENCES library.books(book_id);


--
-- Name: copy_events fk_copy_events_copy; Type: FK CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.copy_events
    ADD CONSTRAINT fk_copy_events_copy FOREIGN KEY (copy_id) REFERENCES library.book_copies(copy_id);


--
-- Name: copy_events fk_copy_events_librarian; Type: FK CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.copy_events
    ADD CONSTRAINT fk_copy_events_librarian FOREIGN KEY (librarian_id) REFERENCES library.librarians(librarian_id);


--
-- Name: copy_events fk_copy_events_loan; Type: FK CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.copy_events
    ADD CONSTRAINT fk_copy_events_loan FOREIGN KEY (loan_id) REFERENCES library.loans(loan_id);


--
-- Name: fines fk_fines_loan; Type: FK CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.fines
    ADD CONSTRAINT fk_fines_loan FOREIGN KEY (loan_id) REFERENCES library.loans(loan_id);


--
-- Name: fines fk_fines_tariff; Type: FK CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.fines
    ADD CONSTRAINT fk_fines_tariff FOREIGN KEY (tariff_id) REFERENCES library.fine_tariffs(tariff_id);


--
-- Name: loan_returns fk_loan_returns_librarian; Type: FK CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.loan_returns
    ADD CONSTRAINT fk_loan_returns_librarian FOREIGN KEY (librarian_id) REFERENCES library.librarians(librarian_id);


--
-- Name: loan_returns fk_loan_returns_loan; Type: FK CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.loan_returns
    ADD CONSTRAINT fk_loan_returns_loan FOREIGN KEY (loan_id) REFERENCES library.loans(loan_id);


--
-- Name: loans fk_loans_copy; Type: FK CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.loans
    ADD CONSTRAINT fk_loans_copy FOREIGN KEY (copy_id) REFERENCES library.book_copies(copy_id);


--
-- Name: loans fk_loans_librarian; Type: FK CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.loans
    ADD CONSTRAINT fk_loans_librarian FOREIGN KEY (librarian_id) REFERENCES library.librarians(librarian_id);


--
-- Name: loans fk_loans_reader; Type: FK CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.loans
    ADD CONSTRAINT fk_loans_reader FOREIGN KEY (reader_id) REFERENCES library.readers(reader_id);


--
-- Name: reservations fk_reservations_book; Type: FK CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.reservations
    ADD CONSTRAINT fk_reservations_book FOREIGN KEY (book_id) REFERENCES library.books(book_id);


--
-- Name: reservations fk_reservations_reader; Type: FK CONSTRAINT; Schema: library; Owner: -
--

ALTER TABLE ONLY library.reservations
    ADD CONSTRAINT fk_reservations_reader FOREIGN KEY (reader_id) REFERENCES library.readers(reader_id);


--
-- PostgreSQL database dump complete
--


