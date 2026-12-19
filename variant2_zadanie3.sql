-- ============================================================================
-- Вариант 2. «Библиотека». ЗАДАНИЕ 3. Бизнес-логика: триггеры, отчёт, приватность
-- СУБД: PostgreSQL 15+ (проверено на 16)
-- Требует: variant2_zadanie2.sql (схема library). Запускать от суперпользователя
--          (создаёт роль). Тестовые данные и демонстрация — variant2_zadanie3_demo.sql.
--
-- Заказчик: «Триггер: при возврате, если просрочено — автоматически создавать
--   запись штрафа по тарифу. Отчёт: топ-10 самых читаемых авторов за последний год.
--   Скрыть от обычного библиотекаря email и адрес читателя — пусть видит только
--   ФИО и номер билета.»
--
-- Реализованы все три механики:
--   А. Триггер штрафа (+ вспомогательные триггеры: контроль выдачи, статус экземпляра, история)
--   Б. Отчёт «топ-N авторов» (функция + view за последний год)
--   В. Приватность: view без email/адреса + роль lib_librarian с минимальными правами
-- ============================================================================

SET search_path TO library, public;

-- ============================================================================
-- А. ТРИГГЕРЫ
-- Карта триггеров:
--   book_copies AFTER INSERT                 -> событие 'received' в copy_events
--   book_copies AFTER UPDATE OF status       -> события ремонта / списания
--   loans       BEFORE INSERT                -> проверки выдачи, блокировка экземпляра, due_on, статус on_loan
--   loans       AFTER  INSERT                -> событие 'issued'
--   loan_returns BEFORE INSERT               -> проверки возврата
--   loan_returns AFTER  INSERT               -> статус экземпляра, событие 'returned', **ШТРАФ**
--
-- Все функции — SECURITY DEFINER: библиотекарь (роль lib_librarian) вставляет только в
-- loans/loan_returns, а штрафы, статусы и журнал меняет триггер от имени владельца схемы.
-- Поэтому прямых прав на fines (INSERT) и book_copies (UPDATE) у библиотекаря нет и
-- обойти бизнес-правила руками он не может. SET search_path защищает от подмены объектов.
-- ============================================================================

-- ---- Журнал: поступление экземпляра ---------------------------------------
CREATE OR REPLACE FUNCTION fn_copies_after_insert() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = library, public AS $$
BEGIN
    INSERT INTO copy_events (copy_id, event_type, event_on, note)
    VALUES (NEW.copy_id, 'received', NEW.acquired_on, 'Поступил в фонд');
    RETURN NULL;
END $$;

CREATE TRIGGER trg_copies_ai
AFTER INSERT ON book_copies
FOR EACH ROW EXECUTE FUNCTION fn_copies_after_insert();

-- ---- Журнал: ремонт / списание (статусы on_loan/available из потока выдач не пишем:
--      для них есть события issued/returned) ---------------------------------
CREATE OR REPLACE FUNCTION fn_copies_status_changed() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = library, public AS $$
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

CREATE TRIGGER trg_copies_status_au
AFTER UPDATE OF status ON book_copies
FOR EACH ROW WHEN (OLD.status IS DISTINCT FROM NEW.status)
EXECUTE FUNCTION fn_copies_status_changed();

-- ---- Выдача: проверки до вставки ---------------------------------------------
CREATE OR REPLACE FUNCTION fn_loans_before_insert() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = library, public AS $$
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

CREATE TRIGGER trg_loans_bi
BEFORE INSERT ON loans
FOR EACH ROW EXECUTE FUNCTION fn_loans_before_insert();

-- ---- Выдача: запись в журнал экземпляра (после вставки — нужен готовый loan_id для FK) ----
CREATE OR REPLACE FUNCTION fn_loans_after_insert() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = library, public AS $$
BEGIN
    INSERT INTO copy_events (copy_id, event_type, event_on, loan_id, librarian_id)
    VALUES (NEW.copy_id, 'issued', NEW.loaned_on, NEW.loan_id, NEW.librarian_id);
    RETURN NULL;
END $$;

CREATE TRIGGER trg_loans_ai
AFTER INSERT ON loans
FOR EACH ROW EXECUTE FUNCTION fn_loans_after_insert();

-- ---- Возврат: проверки до вставки ---------------------------------------------
CREATE OR REPLACE FUNCTION fn_returns_before_insert() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = library, public AS $$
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

CREATE TRIGGER trg_returns_bi
BEFORE INSERT ON loan_returns
FOR EACH ROW EXECUTE FUNCTION fn_returns_before_insert();

-- ---- Возврат: статус экземпляра, журнал и ШТРАФ ЗА ПРОСРОЧКУ -------------------
-- Правило штрафа (допущения A-13..A-15):
--   просрочка        = returned_on - due_on   (в календарных днях)
--   тариф            = действующий на ДАТУ ВОЗВРАТА (fine_tariffs.valid_from..valid_to)
--   штрафуемые дни   = просрочка - grace_days
--   сумма            = штрафуемые дни * per_day_amount, но не больше max_amount (если задан)
--   если штрафуемых дней нет (просрочки нет или она в рамках льготы) — штраф не создаётся
CREATE OR REPLACE FUNCTION fn_returns_after_insert() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = library, public AS $$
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

CREATE TRIGGER trg_returns_ai
AFTER INSERT ON loan_returns
FOR EACH ROW EXECUTE FUNCTION fn_returns_after_insert();

-- ============================================================================
-- Б. ОТЧЁТ: топ-N самых читаемых авторов
-- «Читаемость» = число выдач книг автора за период. Книга двух авторов засчитывается
-- каждому (A-16). Равенство выдач разрешается по алфавиту (детерминированный порядок).
-- Запрос параметризован: по умолчанию — последние 12 месяцев и 10 строк.
-- ============================================================================
CREATE OR REPLACE FUNCTION report_top_authors(
    p_from  date    DEFAULT ((CURRENT_DATE - INTERVAL '1 year')::date),
    p_to    date    DEFAULT CURRENT_DATE,
    p_limit integer DEFAULT 10
)
RETURNS TABLE (rank_no bigint, author_id integer, author_name text, loans_count bigint, unique_readers bigint)
LANGUAGE sql STABLE AS $$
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

CREATE OR REPLACE VIEW v_top_authors_last_year AS
SELECT * FROM report_top_authors();

COMMENT ON FUNCTION report_top_authors(date, date, integer)
    IS 'Топ-N авторов по числу выдач за период; по умолчанию 10 авторов за последний год';

-- ============================================================================
-- В. ПРИВАТНОСТЬ: библиотекарь видит только ФИО и номер билета
-- Механизм: (1) у роли lib_librarian НЕТ никаких прав на таблицу readers;
--           (2) доступ только через view, в котором нет email, адреса, телефона, даты рождения.
-- View работает с правами владельца (security_invoker по умолчанию выключен),
-- поэтому роль читает view, не имея прав на таблицу.
-- ============================================================================
CREATE OR REPLACE VIEW v_readers_for_librarian AS
SELECT r.reader_id,                -- технический id нужен, чтобы оформить выдачу
       r.library_card_no,
       concat_ws(' ', r.last_name, r.first_name, r.middle_name) AS full_name
FROM readers r;

-- История экземпляра для библиотекаря: читатель показан только ФИО + номером билета
CREATE OR REPLACE VIEW v_copy_history AS
SELECT e.event_id,
       c.copy_id,
       c.inventory_no,
       b.title,
       e.event_on,
       e.event_type,
       rf.library_card_no,
       concat_ws(' ', rf.last_name, rf.first_name, rf.middle_name) AS reader_name,
       lb.full_name AS librarian_name,
       e.note
FROM copy_events e
JOIN book_copies c        ON c.copy_id = e.copy_id
JOIN books b              ON b.book_id = c.book_id
LEFT JOIN loans l         ON l.loan_id = e.loan_id
LEFT JOIN readers rf      ON rf.reader_id = l.reader_id
LEFT JOIN librarians lb   ON lb.librarian_id = e.librarian_id;

-- Роль. NOLOGIN: это «группа прав»; реальных сотрудников в неё добавляют:
--   CREATE ROLE anna LOGIN PASSWORD '...' IN ROLE lib_librarian;
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'lib_librarian') THEN
        CREATE ROLE lib_librarian NOLOGIN;
    END IF;
END $$;

ALTER ROLE lib_librarian SET search_path = library, public;

-- Чистый лист (на случай повторного запуска), затем минимально необходимые права
REVOKE ALL ON ALL TABLES    IN SCHEMA library FROM lib_librarian;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA library FROM lib_librarian;
GRANT USAGE ON SCHEMA library TO lib_librarian;

-- Читать: каталог, экземпляры, выдачи, штрафы, журнал, тарифы, бронирования, коллег
GRANT SELECT ON publishers, genres, authors, books, book_authors, book_copies,
                librarians, loans, loan_returns, fine_tariffs, fines,
                reservations, copy_events
TO lib_librarian;

-- Читатели — только через view (таблица readers НЕ выдана!)
GRANT SELECT ON v_readers_for_librarian, v_copy_history, v_top_authors_last_year TO lib_librarian;

-- Писать: только то, что делает библиотекарь руками
GRANT INSERT ON loans, loan_returns, reservations TO lib_librarian;
GRANT UPDATE (status)           ON reservations TO lib_librarian;   -- снять / выполнить бронь
GRANT UPDATE (status, paid_at)  ON fines        TO lib_librarian;   -- принять оплату штрафа (колоночное право)

GRANT EXECUTE ON FUNCTION report_top_authors(date, date, integer) TO lib_librarian;

-- Нет у библиотекаря (и это правильно): INSERT/UPDATE/DELETE на fines и book_copies,
-- любые права на readers, DELETE чего-либо, изменение тарифов.

-- Контрольный вывод: какие права есть у роли на таблицу readers и на view (ожидаем: false / true)
SELECT has_table_privilege('lib_librarian', 'library.readers', 'SELECT')                 AS can_select_readers_table,
       has_table_privilege('lib_librarian', 'library.v_readers_for_librarian', 'SELECT') AS can_select_readers_view,
       has_column_privilege('lib_librarian', 'library.readers', 'email', 'SELECT')       AS can_read_email;
