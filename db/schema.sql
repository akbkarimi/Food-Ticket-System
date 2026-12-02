--
-- PostgreSQL database dump
--

\restrict J7q6rXh7lGI8bbwM3y4GEWBIVtl5xMhC6pdC4vZmWmV9fdYFRWbqd7oGCEOpdUI

-- Dumped from database version 18.7 (Debian 18.7-1.pgdg13+2)
-- Dumped by pg_dump version 18.7 (Debian 18.7-1.pgdg13+2)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: archive_event(bigint); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.archive_event(p_event_id bigint) RETURNS boolean
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_event_status TEXT;
BEGIN
    SELECT status
    INTO v_event_status
    FROM public.events
    WHERE id = p_event_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Event not found';
    END IF;

    IF v_event_status = 'archived' THEN
        RETURN FALSE;
    END IF;

    UPDATE public.events
    SET status = 'archived',
        updated_at = CURRENT_TIMESTAMP
    WHERE id = p_event_id;

    UPDATE public.meal_sessions
    SET status = 'closed',
        updated_at = CURRENT_TIMESTAMP
    WHERE event_id = p_event_id;

    RETURN TRUE;
END;
$$;


--
-- Name: cancel_ticket(bigint, text, character varying); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.cancel_ticket(p_ticket_id bigint, p_reason text, p_performed_by character varying DEFAULT 'admin'::character varying) RETURNS TABLE(result_ticket_id bigint, result_status character varying, cancellation_reason text, cancelled_at timestamp with time zone)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_ticket public.tickets%ROWTYPE;
    v_old_status VARCHAR(20);
BEGIN
    IF p_reason IS NULL OR BTRIM(p_reason) = '' THEN
        RAISE EXCEPTION 'Cancellation reason is required';
    END IF;

    SELECT *
    INTO v_ticket
    FROM public.tickets AS t
    WHERE t.id = p_ticket_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Ticket not found: %', p_ticket_id;
    END IF;

    IF v_ticket.status <> 'valid' THEN
        RAISE EXCEPTION 'Only valid tickets can be cancelled';
    END IF;

    v_old_status := v_ticket.status;

    UPDATE public.tickets AS t
    SET
        status = 'cancelled',
        cancelled_at = CURRENT_TIMESTAMP,
        cancellation_reason = BTRIM(p_reason)
    WHERE t.id = p_ticket_id
    RETURNING t.*
    INTO v_ticket;

    INSERT INTO public.ticket_audit_logs (
        ticket_id,
        action,
        old_values,
        new_values,
        performed_by
    )
    VALUES (
        p_ticket_id,
        'cancelled',
        JSONB_BUILD_OBJECT(
            'status', v_old_status
        ),
        JSONB_BUILD_OBJECT(
            'status', v_ticket.status,
            'cancellation_reason', v_ticket.cancellation_reason
        ),
        p_performed_by
    );

    RETURN QUERY
    SELECT
        v_ticket.id,
        v_ticket.status,
        v_ticket.cancellation_reason,
        v_ticket.cancelled_at;
END;
$$;


--
-- Name: complete_print_job(bigint, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.complete_print_job(p_print_log_id bigint, p_print_status text, p_error_message text DEFAULT NULL::text) RETURNS boolean
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_current_status TEXT;
BEGIN
    IF p_print_status NOT IN ('printed', 'failed') THEN
        RAISE EXCEPTION 'Invalid print status';
    END IF;

    IF p_print_status = 'failed'
       AND (p_error_message IS NULL OR BTRIM(p_error_message) = '') THEN
        RAISE EXCEPTION 'Error message is required for failed print';
    END IF;

    SELECT print_status
    INTO v_current_status
    FROM public.ticket_print_logs
    WHERE id = p_print_log_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Print log not found';
    END IF;

    IF v_current_status <> 'processing' THEN
        RAISE EXCEPTION 'Only processing print jobs can be completed';
    END IF;

    UPDATE public.ticket_print_logs
    SET print_status = p_print_status,
        completed_at = CURRENT_TIMESTAMP,
        error_message = CASE
            WHEN p_print_status = 'failed'
            THEN BTRIM(p_error_message)
            ELSE NULL
        END
    WHERE id = p_print_log_id;

    RETURN TRUE;
END;
$$;


--
-- Name: create_event(text, date, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.create_event(p_event_name text, p_event_date date, p_event_location text DEFAULT NULL::text, p_notes text DEFAULT NULL::text) RETURNS bigint
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_event_id BIGINT;
BEGIN
    IF p_event_name IS NULL OR BTRIM(p_event_name) = '' THEN
        RAISE EXCEPTION 'Event name is required';
    END IF;

    IF p_event_date IS NULL THEN
        RAISE EXCEPTION 'Event date is required';
    END IF;

    INSERT INTO public.events (
        event_name,
        event_date,
        event_location,
        status,
        notes
    )
    VALUES (
        BTRIM(p_event_name),
        p_event_date,
        NULLIF(BTRIM(p_event_location), ''),
        'active',
        NULLIF(BTRIM(p_notes), '')
    )
    RETURNING id INTO v_event_id;

    INSERT INTO public.meal_sessions (
        event_id,
        meal_type,
        ticket_counter,
        status
    )
    VALUES
        (v_event_id, 'lunch', 0, 'active'),
        (v_event_id, 'dinner', 0, 'active');

    WITH new_templates AS (
        INSERT INTO public.ticket_templates (
            meal_session_id,
            version,
            file_path
        )
        SELECT
            id,
            1,
            CASE meal_type
                WHEN 'lunch' THEN 'ticket_templates/lunch.svg'
                WHEN 'dinner' THEN 'ticket_templates/dinner.svg'
            END
        FROM public.meal_sessions
        WHERE event_id = v_event_id
        RETURNING id, meal_session_id
    )
    UPDATE public.meal_sessions AS ms
    SET active_template_id = nt.id
    FROM new_templates AS nt
    WHERE ms.id = nt.meal_session_id;

    RETURN v_event_id;
END;
$$;


--
-- Name: issue_ticket(bigint, smallint, character varying, character varying); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue_ticket(p_meal_session_id bigint, p_persons smallint, p_jalali_date character varying, p_performed_by character varying DEFAULT 'admin'::character varying) RETURNS TABLE(ticket_id bigint, meal_type character varying, ticket_number bigint, ticket_code character varying, persons smallint, ticket_status character varying)
    LANGUAGE plpgsql
    AS $_$
DECLARE
    v_session_id BIGINT;
    v_new_ticket_number BIGINT;
    v_session_meal_type VARCHAR(10);
    v_template_id BIGINT;
    v_new_ticket_code VARCHAR(20);
    v_ticket_record public.tickets%ROWTYPE;
BEGIN
    IF p_persons IS NULL OR p_persons NOT BETWEEN 1 AND 9 THEN
        RAISE EXCEPTION 'Persons must be between 1 and 9';
    END IF;

    IF p_jalali_date IS NULL OR p_jalali_date !~ '^[0-9]{8}$' THEN
        RAISE EXCEPTION 'Invalid Jalali date format';
    END IF;

    UPDATE public.meal_sessions AS ms
    SET
        ticket_counter = ms.ticket_counter + 1,
        updated_at = CURRENT_TIMESTAMP
    FROM public.events AS e
    WHERE ms.id = p_meal_session_id
      AND ms.event_id = e.id
      AND ms.status = 'active'
      AND e.status = 'active'
    RETURNING
        ms.id,
        ms.ticket_counter,
        ms.meal_type,
        ms.active_template_id
    INTO
        v_session_id,
        v_new_ticket_number,
        v_session_meal_type,
        v_template_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION
            'Meal session or parent event not found or inactive';
    END IF;

    IF v_template_id IS NULL THEN
        RAISE EXCEPTION
            'No active ticket template configured for this meal session';
    END IF;

    v_new_ticket_code := public.next_ticket_code(p_jalali_date);

    INSERT INTO public.tickets (
        meal_session_id,
        template_id,
        ticket_number,
        ticket_code,
        persons
    )
    VALUES (
        v_session_id,
        v_template_id,
        v_new_ticket_number,
        v_new_ticket_code,
        p_persons
    )
    RETURNING * INTO v_ticket_record;

    INSERT INTO public.ticket_audit_logs (
        ticket_id,
        action,
        new_values,
        performed_by
    )
    VALUES (
        v_ticket_record.id,
        'created',
        JSONB_BUILD_OBJECT(
            'persons', v_ticket_record.persons,
            'ticket_number', v_ticket_record.ticket_number,
            'ticket_code', v_ticket_record.ticket_code,
            'template_id', v_ticket_record.template_id
        ),
        p_performed_by
    );

    INSERT INTO public.ticket_print_logs (
        ticket_id,
        print_type,
        print_status
    )
    VALUES (
        v_ticket_record.id,
        'initial',
        'queued'
    );

    RETURN QUERY
    SELECT
        v_ticket_record.id,
        v_session_meal_type,
        v_ticket_record.ticket_number,
        v_ticket_record.ticket_code,
        v_ticket_record.persons,
        v_ticket_record.status;
END;
$_$;


--
-- Name: issue_ticket(bigint, smallint, character varying, character varying, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue_ticket(p_meal_session_id bigint, p_persons smallint, p_jalali_date character varying, p_performed_by character varying, p_request_id uuid) RETURNS TABLE(ticket_id bigint, meal_type character varying, ticket_number bigint, ticket_code character varying, persons smallint, ticket_status character varying, print_log_id bigint)
    LANGUAGE plpgsql
    AS $_$
DECLARE
    v_session_id BIGINT;
    v_new_ticket_number BIGINT;
    v_session_meal_type VARCHAR(10);
    v_template_id BIGINT;
    v_new_ticket_code VARCHAR(20);
    v_ticket_record public.tickets%ROWTYPE;
    v_existing_ticket public.tickets%ROWTYPE;
    v_print_log_id BIGINT;
BEGIN
    IF p_request_id IS NULL THEN
        RAISE EXCEPTION 'Request ID cannot be null';
    END IF;

    PERFORM pg_advisory_xact_lock(
        hashtextextended(p_request_id::TEXT, 0)
    );

    IF p_persons IS NULL OR p_persons NOT BETWEEN 1 AND 9 THEN
        RAISE EXCEPTION 'Persons must be between 1 and 9';
    END IF;

    IF p_jalali_date IS NULL OR p_jalali_date !~ '^[0-9]{8}$' THEN
        RAISE EXCEPTION 'Invalid Jalali date format';
    END IF;

    SELECT *
    INTO v_existing_ticket
    FROM public.tickets
    WHERE request_id = p_request_id;

    IF FOUND THEN
        IF v_existing_ticket.meal_session_id <> p_meal_session_id
           OR v_existing_ticket.persons <> p_persons THEN
            RAISE EXCEPTION
                'Request ID was already used with different ticket parameters';
        END IF;

        SELECT ms.meal_type
        INTO v_session_meal_type
        FROM public.meal_sessions AS ms
        WHERE ms.id = v_existing_ticket.meal_session_id;

        RETURN QUERY
        SELECT
            v_existing_ticket.id,
            v_session_meal_type,
            v_existing_ticket.ticket_number,
            v_existing_ticket.ticket_code,
            v_existing_ticket.persons,
            v_existing_ticket.status,
            NULL::BIGINT;

        RETURN;
    END IF;

    UPDATE public.meal_sessions AS ms
    SET
        ticket_counter = ms.ticket_counter + 1,
        updated_at = CURRENT_TIMESTAMP
    FROM public.events AS e
    WHERE ms.id = p_meal_session_id
      AND ms.event_id = e.id
      AND ms.status = 'active'
      AND e.status = 'active'
    RETURNING
        ms.id,
        ms.ticket_counter,
        ms.meal_type,
        ms.active_template_id
    INTO
        v_session_id,
        v_new_ticket_number,
        v_session_meal_type,
        v_template_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION
            'Meal session or parent event not found or inactive';
    END IF;

    IF v_template_id IS NULL THEN
        RAISE EXCEPTION
            'No active ticket template configured for this meal session';
    END IF;

    v_new_ticket_code :=
        public.next_ticket_code(p_jalali_date);

    INSERT INTO public.tickets (
        meal_session_id,
        template_id,
        ticket_number,
        ticket_code,
        persons,
        request_id
    )
    VALUES (
        v_session_id,
        v_template_id,
        v_new_ticket_number,
        v_new_ticket_code,
        p_persons,
        p_request_id
    )
    RETURNING * INTO v_ticket_record;

    INSERT INTO public.ticket_audit_logs (
        ticket_id,
        action,
        new_values,
        performed_by
    )
    VALUES (
        v_ticket_record.id,
        'created',
        JSONB_BUILD_OBJECT(
            'persons', v_ticket_record.persons,
            'ticket_number', v_ticket_record.ticket_number,
            'ticket_code', v_ticket_record.ticket_code,
            'template_id', v_ticket_record.template_id
        ),
        p_performed_by
    );

    INSERT INTO public.ticket_print_logs (
        ticket_id,
        print_type,
        print_status
    )
    VALUES (
        v_ticket_record.id,
        'initial',
        'queued'
    )
    RETURNING id INTO v_print_log_id;

    RETURN QUERY
    SELECT
        v_ticket_record.id,
        v_session_meal_type,
        v_ticket_record.ticket_number,
        v_ticket_record.ticket_code,
        v_ticket_record.persons,
        v_ticket_record.status,
        v_print_log_id;
END;
$_$;


--
-- Name: next_ticket_code(character varying); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.next_ticket_code(p_jalali_date character varying) RETURNS character varying
    LANGUAGE plpgsql
    AS $_$
DECLARE
    v_serial BIGINT;
    v_key VARCHAR(40);
BEGIN
    IF p_jalali_date !~ '^[0-9]{8}$' THEN
        RAISE EXCEPTION 'Invalid Jalali date: %', p_jalali_date;
    END IF;

    v_key := 'ticket_serial_' || p_jalali_date;

    INSERT INTO public.app_settings (
        setting_key,
        setting_value
    )
    VALUES (
        v_key,
        '1'
    )
    ON CONFLICT (setting_key)
    DO UPDATE SET
        setting_value = (
            public.app_settings.setting_value::BIGINT + 1
        )::TEXT,
        updated_at = CURRENT_TIMESTAMP
    RETURNING setting_value::BIGINT
    INTO v_serial;

    IF v_serial > 999999 THEN
        RAISE EXCEPTION 'Daily ticket serial limit reached';
    END IF;

    RETURN 'FT-' || p_jalali_date || '-' ||
           LPAD(v_serial::TEXT, 6, '0');
END;
$_$;


--
-- Name: request_ticket_reprint(bigint, character varying, character varying); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.request_ticket_reprint(p_ticket_id bigint, p_printer_name character varying DEFAULT 'SRP-330II'::character varying, p_performed_by character varying DEFAULT 'admin'::character varying) RETURNS TABLE(result_print_log_id bigint, result_ticket_id bigint, result_print_type character varying, result_print_status character varying, result_ticket_code character varying, result_template_id bigint, result_template_version integer, result_template_path text)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_ticket public.tickets%ROWTYPE;
    v_print_log_id BIGINT;
BEGIN
    SELECT *
    INTO v_ticket
    FROM public.tickets AS t
    WHERE t.id = p_ticket_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Ticket not found: %', p_ticket_id;
    END IF;

    IF v_ticket.status <> 'valid' THEN
        RAISE EXCEPTION 'Only valid tickets can be reprinted';
    END IF;

    INSERT INTO public.ticket_print_logs (
        ticket_id,
        print_type,
        print_status,
        printer_name,
        notes
    )
    VALUES (
        p_ticket_id,
        'reprint',
        'queued',
        p_printer_name,
        'Reprint requested by ' || p_performed_by
    )
    RETURNING id INTO v_print_log_id;

    RETURN QUERY
    SELECT
        v_print_log_id,
        v_ticket.id,
        'reprint'::VARCHAR(20),
        'queued'::VARCHAR(20),
        v_ticket.ticket_code,
        tt.id,
        tt.version,
        tt.file_path
    FROM public.ticket_templates AS tt
    WHERE tt.id = v_ticket.template_id;
END;
$$;


--
-- Name: restore_event(bigint); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.restore_event(p_event_id bigint) RETURNS boolean
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_event_status TEXT;
BEGIN
    SELECT status
    INTO v_event_status
    FROM public.events
    WHERE id = p_event_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Event not found';
    END IF;

    IF v_event_status = 'active' THEN
        RETURN FALSE;
    END IF;

    UPDATE public.events
    SET status = 'active',
        updated_at = CURRENT_TIMESTAMP
    WHERE id = p_event_id;

    UPDATE public.meal_sessions
    SET status = 'active',
        updated_at = CURRENT_TIMESTAMP
    WHERE event_id = p_event_id;

    RETURN TRUE;
END;
$$;


--
-- Name: restore_ticket(bigint, character varying); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.restore_ticket(p_ticket_id bigint, p_performed_by character varying DEFAULT 'admin'::character varying) RETURNS TABLE(result_ticket_id bigint, result_status character varying, result_persons smallint, result_ticket_code character varying)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_ticket public.tickets%ROWTYPE;
    v_old_reason TEXT;
    v_old_cancelled_at TIMESTAMPTZ;
BEGIN
    SELECT *
    INTO v_ticket
    FROM public.tickets AS t
    WHERE t.id = p_ticket_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Ticket not found: %', p_ticket_id;
    END IF;

    IF v_ticket.status <> 'cancelled' THEN
        RAISE EXCEPTION 'Only cancelled tickets can be restored';
    END IF;

    v_old_reason := v_ticket.cancellation_reason;
    v_old_cancelled_at := v_ticket.cancelled_at;

    UPDATE public.tickets AS t
    SET
        status = 'valid',
        cancelled_at = NULL,
        cancellation_reason = NULL
    WHERE t.id = p_ticket_id
    RETURNING t.*
    INTO v_ticket;

    INSERT INTO public.ticket_audit_logs (
        ticket_id,
        action,
        old_values,
        new_values,
        performed_by
    )
    VALUES (
        p_ticket_id,
        'restored',
        JSONB_BUILD_OBJECT(
            'status', 'cancelled',
            'cancellation_reason', v_old_reason,
            'cancelled_at', v_old_cancelled_at
        ),
        JSONB_BUILD_OBJECT(
            'status', 'valid'
        ),
        p_performed_by
    );

    RETURN QUERY
    SELECT
        v_ticket.id,
        v_ticket.status,
        v_ticket.persons,
        v_ticket.ticket_code;
END;
$$;


--
-- Name: update_event(bigint, text, date, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.update_event(p_event_id bigint, p_event_name text, p_event_date date, p_event_location text DEFAULT NULL::text, p_notes text DEFAULT NULL::text) RETURNS boolean
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_event_status TEXT;
BEGIN
    IF p_event_name IS NULL OR BTRIM(p_event_name) = '' THEN
        RAISE EXCEPTION 'Event name is required';
    END IF;

    IF p_event_date IS NULL THEN
        RAISE EXCEPTION 'Event date is required';
    END IF;

    SELECT status
    INTO v_event_status
    FROM public.events
    WHERE id = p_event_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Event not found';
    END IF;

    IF v_event_status <> 'active' THEN
        RAISE EXCEPTION 'Archived event cannot be edited';
    END IF;

    UPDATE public.events
    SET event_name = BTRIM(p_event_name),
        event_date = p_event_date,
        event_location = NULLIF(BTRIM(p_event_location), ''),
        notes = NULLIF(BTRIM(p_notes), ''),
        updated_at = CURRENT_TIMESTAMP
    WHERE id = p_event_id;

    RETURN TRUE;
END;
$$;


--
-- Name: update_ticket_persons(bigint, smallint, character varying); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.update_ticket_persons(p_ticket_id bigint, p_new_persons smallint, p_performed_by character varying DEFAULT 'admin'::character varying) RETURNS TABLE(result_ticket_id bigint, previous_persons smallint, current_persons smallint, result_status character varying)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_ticket public.tickets%ROWTYPE;
    v_old_persons SMALLINT;
BEGIN
    IF p_new_persons NOT BETWEEN 1 AND 9 THEN
        RAISE EXCEPTION 'Persons must be between 1 and 9';
    END IF;

    SELECT *
    INTO v_ticket
    FROM public.tickets AS t
    WHERE t.id = p_ticket_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Ticket not found: %', p_ticket_id;
    END IF;

    IF v_ticket.status <> 'valid' THEN
        RAISE EXCEPTION 'Only valid tickets can be modified';
    END IF;

    v_old_persons := v_ticket.persons;

    IF v_old_persons = p_new_persons THEN
        RETURN QUERY
        SELECT
            v_ticket.id,
            v_old_persons,
            v_ticket.persons,
            v_ticket.status;
        RETURN;
    END IF;

    UPDATE public.tickets AS t
    SET persons = p_new_persons
    WHERE t.id = p_ticket_id
    RETURNING t.*
    INTO v_ticket;

    INSERT INTO public.ticket_audit_logs (
        ticket_id,
        action,
        old_values,
        new_values,
        performed_by
    )
    VALUES (
        p_ticket_id,
        'persons_changed',
        JSONB_BUILD_OBJECT(
            'persons', v_old_persons
        ),
        JSONB_BUILD_OBJECT(
            'persons', p_new_persons
        ),
        p_performed_by
    );

    RETURN QUERY
    SELECT
        v_ticket.id,
        v_old_persons,
        v_ticket.persons,
        v_ticket.status;
END;
$$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: app_settings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.app_settings (
    setting_key character varying(100) NOT NULL,
    setting_value text,
    updated_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL
);


--
-- Name: events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.events (
    id bigint NOT NULL,
    event_name character varying(200) NOT NULL,
    event_date date NOT NULL,
    event_location character varying(300),
    status character varying(20) DEFAULT 'active'::character varying NOT NULL,
    notes text,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    updated_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    CONSTRAINT events_status_check CHECK (((status)::text = ANY ((ARRAY['active'::character varying, 'archived'::character varying])::text[])))
);


--
-- Name: events_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.events ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.events_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: meal_sessions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.meal_sessions (
    id bigint NOT NULL,
    event_id bigint NOT NULL,
    meal_type character varying(10) NOT NULL,
    active_template_id bigint,
    ticket_counter bigint DEFAULT 0 NOT NULL,
    status character varying(20) DEFAULT 'active'::character varying NOT NULL,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    updated_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    CONSTRAINT meal_sessions_meal_type_check CHECK (((meal_type)::text = ANY ((ARRAY['lunch'::character varying, 'dinner'::character varying])::text[]))),
    CONSTRAINT meal_sessions_status_check CHECK (((status)::text = ANY ((ARRAY['active'::character varying, 'closed'::character varying])::text[]))),
    CONSTRAINT meal_sessions_ticket_counter_check CHECK ((ticket_counter >= 0))
);


--
-- Name: meal_sessions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.meal_sessions ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.meal_sessions_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: ticket_templates; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ticket_templates (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    meal_session_id bigint NOT NULL,
    version integer NOT NULL,
    file_path text NOT NULL,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    CONSTRAINT ticket_templates_version_check CHECK (version > 0),
    CONSTRAINT ticket_templates_file_path_check CHECK (btrim(file_path) <> ''),
    CONSTRAINT ticket_templates_meal_session_version_key UNIQUE (meal_session_id, version),
    CONSTRAINT ticket_templates_id_meal_session_key UNIQUE (id, meal_session_id)
);


--
-- Name: ticket_audit_logs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ticket_audit_logs (
    id bigint NOT NULL,
    ticket_id bigint NOT NULL,
    action character varying(30) NOT NULL,
    old_values jsonb,
    new_values jsonb,
    performed_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    performed_by character varying(100),
    notes text,
    CONSTRAINT ticket_audit_logs_action_check CHECK (((action)::text = ANY ((ARRAY['created'::character varying, 'persons_changed'::character varying, 'cancelled'::character varying, 'restored'::character varying])::text[])))
);


--
-- Name: ticket_audit_logs_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.ticket_audit_logs ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.ticket_audit_logs_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: ticket_print_logs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ticket_print_logs (
    id bigint NOT NULL,
    ticket_id bigint NOT NULL,
    print_type character varying(20) NOT NULL,
    print_status character varying(20) DEFAULT 'queued'::character varying NOT NULL,
    requested_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    processing_started_at timestamp with time zone,
    completed_at timestamp with time zone,
    printer_name character varying(100),
    error_message text,
    notes text,
    CONSTRAINT chk_print_log_completion_consistency CHECK (
        (
            print_status = 'queued'
            AND processing_started_at IS NULL
            AND completed_at IS NULL
            AND error_message IS NULL
        )
        OR (
            print_status = 'processing'
            AND processing_started_at IS NOT NULL
            AND completed_at IS NULL
            AND error_message IS NULL
        )
        OR (
            print_status = 'printed'
            AND processing_started_at IS NOT NULL
            AND completed_at IS NOT NULL
            AND error_message IS NULL
        )
        OR (
            print_status = 'failed'
            AND processing_started_at IS NOT NULL
            AND completed_at IS NOT NULL
            AND error_message IS NOT NULL
            AND btrim(error_message) <> ''
        )
    ),
    CONSTRAINT ticket_print_logs_print_status_check CHECK (
        print_status = ANY (
            ARRAY['queued', 'processing', 'printed', 'failed']
        )
    ),
    CONSTRAINT ticket_print_logs_print_type_check CHECK (((print_type)::text = ANY ((ARRAY['initial'::character varying, 'reprint'::character varying])::text[])))
);


--
-- Name: ticket_print_logs_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.ticket_print_logs ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.ticket_print_logs_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: tickets; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.tickets (
    id bigint NOT NULL,
    meal_session_id bigint NOT NULL,
    template_id bigint NOT NULL,
    ticket_number bigint NOT NULL,
    ticket_code character varying(30) NOT NULL,
    persons smallint NOT NULL,
    status character varying(20) DEFAULT 'valid'::character varying NOT NULL,
    issued_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    cancelled_at timestamp with time zone,
    cancellation_reason text,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    request_id uuid,
    CONSTRAINT chk_ticket_cancellation_consistency CHECK (((((status)::text = 'valid'::text) AND (cancelled_at IS NULL) AND (cancellation_reason IS NULL)) OR (((status)::text = 'cancelled'::text) AND (cancelled_at IS NOT NULL) AND (cancellation_reason IS NOT NULL) AND (btrim(cancellation_reason) <> ''::text)))),
    CONSTRAINT tickets_persons_check CHECK (((persons >= 1) AND (persons <= 9))),
    CONSTRAINT tickets_status_check CHECK (((status)::text = ANY ((ARRAY['valid'::character varying, 'cancelled'::character varying])::text[]))),
    CONSTRAINT tickets_ticket_number_check CHECK ((ticket_number > 0))
);


--
-- Name: tickets_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.tickets ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.tickets_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: v_event_meal_summary; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_event_meal_summary AS
 SELECT e.id AS event_id,
    e.event_name,
    e.event_date,
    e.event_location,
    e.status AS event_status,
    ms.id AS meal_session_id,
    ms.meal_type,
    ms.status AS meal_session_status,
    count(t.id) AS total_issued_tickets,
    count(t.id) FILTER (WHERE ((t.status)::text = 'valid'::text)) AS valid_ticket_count,
    COALESCE(sum(t.persons) FILTER (WHERE ((t.status)::text = 'valid'::text)), (0)::bigint) AS valid_person_count,
    count(t.id) FILTER (WHERE ((t.status)::text = 'cancelled'::text)) AS cancelled_ticket_count
   FROM ((public.events e
     LEFT JOIN public.meal_sessions ms ON ((ms.event_id = e.id)))
     LEFT JOIN public.tickets t ON ((t.meal_session_id = ms.id)))
  GROUP BY e.id, e.event_name, e.event_date, e.event_location, e.status, ms.id, ms.meal_type, ms.status;


--
-- Name: v_event_summary; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_event_summary AS
 SELECT e.id AS event_id,
    e.event_name,
    e.event_date,
    e.event_location,
    e.status AS event_status,
    COALESCE(sum(v.total_issued_tickets) FILTER (WHERE ((v.meal_type)::text = 'lunch'::text)), (0)::numeric) AS lunch_tickets,
    COALESCE(sum(v.valid_ticket_count) FILTER (WHERE ((v.meal_type)::text = 'lunch'::text)), (0)::numeric) AS lunch_valid_tickets,
    COALESCE(sum(v.valid_person_count) FILTER (WHERE ((v.meal_type)::text = 'lunch'::text)), (0)::numeric) AS lunch_persons,
    COALESCE(sum(v.cancelled_ticket_count) FILTER (WHERE ((v.meal_type)::text = 'lunch'::text)), (0)::numeric) AS lunch_cancelled_tickets,
    COALESCE(sum(v.total_issued_tickets) FILTER (WHERE ((v.meal_type)::text = 'dinner'::text)), (0)::numeric) AS dinner_tickets,
    COALESCE(sum(v.valid_ticket_count) FILTER (WHERE ((v.meal_type)::text = 'dinner'::text)), (0)::numeric) AS dinner_valid_tickets,
    COALESCE(sum(v.valid_person_count) FILTER (WHERE ((v.meal_type)::text = 'dinner'::text)), (0)::numeric) AS dinner_persons,
    COALESCE(sum(v.cancelled_ticket_count) FILTER (WHERE ((v.meal_type)::text = 'dinner'::text)), (0)::numeric) AS dinner_cancelled_tickets,
    COALESCE(sum(v.total_issued_tickets), (0)::numeric) AS total_tickets,
    COALESCE(sum(v.valid_person_count), (0)::numeric) AS total_valid_persons
   FROM (public.events e
     LEFT JOIN public.v_event_meal_summary v ON ((v.event_id = e.id)))
  GROUP BY e.id, e.event_name, e.event_date, e.event_location, e.status;


--
-- Name: v_ticket_details; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_ticket_details AS
 SELECT t.id AS ticket_id,
    e.id AS event_id,
    e.event_name,
    e.event_date,
    ms.id AS meal_session_id,
    ms.meal_type,
    t.ticket_number,
    t.ticket_code,
    t.template_id,
    tt.version AS template_version,
    tt.file_path AS template_path,
    t.persons,
    t.status AS ticket_status,
    t.issued_at,
    t.cancelled_at,
    t.cancellation_reason
   FROM ((public.tickets t
     JOIN public.meal_sessions ms ON ((ms.id = t.meal_session_id)))
     JOIN public.events e ON ((e.id = ms.event_id)))
     JOIN public.ticket_templates tt ON ((tt.id = t.template_id));


--
-- Name: v_ticket_print_history; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_ticket_print_history AS
 SELECT pl.id AS print_log_id,
    t.id AS ticket_id,
    e.id AS event_id,
    e.event_name,
    t.ticket_code,
    ms.meal_type,
    pl.print_type,
    pl.print_status,
    pl.printer_name,
    pl.requested_at,
    pl.completed_at,
    pl.error_message,
    pl.notes
   FROM (((public.ticket_print_logs pl
     JOIN public.tickets t ON ((t.id = pl.ticket_id)))
     JOIN public.meal_sessions ms ON ((ms.id = t.meal_session_id)))
     JOIN public.events e ON ((e.id = ms.event_id)));


--
-- Name: app_settings app_settings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.app_settings
    ADD CONSTRAINT app_settings_pkey PRIMARY KEY (setting_key);


--
-- Name: events events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.events
    ADD CONSTRAINT events_pkey PRIMARY KEY (id);


--
-- Name: meal_sessions meal_sessions_event_id_meal_type_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meal_sessions
    ADD CONSTRAINT meal_sessions_event_id_meal_type_key UNIQUE (event_id, meal_type);


--
-- Name: meal_sessions meal_sessions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meal_sessions
    ADD CONSTRAINT meal_sessions_pkey PRIMARY KEY (id);


--
-- Name: ticket_audit_logs ticket_audit_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ticket_audit_logs
    ADD CONSTRAINT ticket_audit_logs_pkey PRIMARY KEY (id);


--
-- Name: ticket_print_logs ticket_print_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ticket_print_logs
    ADD CONSTRAINT ticket_print_logs_pkey PRIMARY KEY (id);


--
-- Name: tickets tickets_meal_session_id_ticket_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tickets
    ADD CONSTRAINT tickets_meal_session_id_ticket_number_key UNIQUE (meal_session_id, ticket_number);


--
-- Name: tickets tickets_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tickets
    ADD CONSTRAINT tickets_pkey PRIMARY KEY (id);


--
-- Name: tickets tickets_ticket_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tickets
    ADD CONSTRAINT tickets_ticket_code_key UNIQUE (ticket_code);


--
-- Name: uq_tickets_request_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_tickets_request_id ON public.tickets USING btree (request_id) WHERE (request_id IS NOT NULL);


--
-- Name: meal_sessions meal_sessions_event_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.meal_sessions
    ADD CONSTRAINT meal_sessions_event_id_fkey FOREIGN KEY (event_id) REFERENCES public.events(id) ON DELETE RESTRICT;


--
-- Name: ticket_audit_logs ticket_audit_logs_ticket_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ticket_audit_logs
    ADD CONSTRAINT ticket_audit_logs_ticket_id_fkey FOREIGN KEY (ticket_id) REFERENCES public.tickets(id) ON DELETE RESTRICT;


--
-- Name: ticket_print_logs ticket_print_logs_ticket_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ticket_print_logs
    ADD CONSTRAINT ticket_print_logs_ticket_id_fkey FOREIGN KEY (ticket_id) REFERENCES public.tickets(id) ON DELETE RESTRICT;


--
-- Name: tickets tickets_meal_session_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tickets
    ADD CONSTRAINT tickets_meal_session_id_fkey FOREIGN KEY (meal_session_id) REFERENCES public.meal_sessions(id) ON DELETE RESTRICT;


--
--
-- Template foreign keys
--

ALTER TABLE ONLY public.meal_sessions
    ADD CONSTRAINT meal_sessions_active_template_fkey
    FOREIGN KEY (active_template_id, id)
    REFERENCES public.ticket_templates(id, meal_session_id) ON DELETE RESTRICT;

ALTER TABLE ONLY public.ticket_templates
    ADD CONSTRAINT ticket_templates_meal_session_id_fkey
    FOREIGN KEY (meal_session_id)
    REFERENCES public.meal_sessions(id) ON DELETE RESTRICT;

ALTER TABLE ONLY public.tickets
    ADD CONSTRAINT tickets_template_meal_session_fkey
    FOREIGN KEY (template_id, meal_session_id)
    REFERENCES public.ticket_templates(id, meal_session_id) ON DELETE RESTRICT;


-- PostgreSQL database dump complete
--

\unrestrict J7q6rXh7lGI8bbwM3y4GEWBIVtl5xMhC6pdC4vZmWmV9fdYFRWbqd7oGCEOpdUI
