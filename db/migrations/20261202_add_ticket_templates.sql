-- Food Ticket System: ticket template migration
-- Existing ticket data is preserved.
BEGIN;

DROP VIEW public.v_ticket_details;

DROP FUNCTION public.issue_ticket(BIGINT, SMALLINT, VARCHAR, VARCHAR);
DROP FUNCTION public.issue_ticket(BIGINT, SMALLINT, VARCHAR, VARCHAR, UUID);
DROP FUNCTION public.request_ticket_reprint(BIGINT, VARCHAR, VARCHAR);

CREATE TABLE public.ticket_templates (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    meal_session_id BIGINT NOT NULL,
    version INTEGER NOT NULL,
    file_path TEXT NOT NULL,
    created_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP NOT NULL,
    CONSTRAINT ticket_templates_version_check CHECK (version > 0),
    CONSTRAINT ticket_templates_file_path_check CHECK (BTRIM(file_path) <> ''),
    CONSTRAINT ticket_templates_meal_session_version_key
        UNIQUE (meal_session_id, version),
    CONSTRAINT ticket_templates_id_meal_session_key
        UNIQUE (id, meal_session_id)
);

ALTER TABLE public.meal_sessions
    ADD COLUMN active_template_id BIGINT;

ALTER TABLE public.tickets
    ADD COLUMN template_id BIGINT;

-- Create version 1 defaults for every existing meal session.
INSERT INTO public.ticket_templates (meal_session_id, version, file_path)
SELECT
    id,
    1,
    CASE meal_type
        WHEN 'lunch' THEN 'ticket_templates/lunch.svg'
        WHEN 'dinner' THEN 'ticket_templates/dinner.svg'
    END
FROM public.meal_sessions;

-- Assign each meal session its own default template.
UPDATE public.meal_sessions AS ms
SET active_template_id = tt.id
FROM public.ticket_templates AS tt
WHERE tt.meal_session_id = ms.id
  AND tt.version = 1;

-- Preserve every existing ticket and bind it to its meal session template.
UPDATE public.tickets AS t
SET template_id = ms.active_template_id
FROM public.meal_sessions AS ms
WHERE ms.id = t.meal_session_id;

-- Abort rather than leave any existing record without a template.
DO $check$
BEGIN
    IF EXISTS (
        SELECT 1 FROM public.meal_sessions
        WHERE active_template_id IS NULL
    ) THEN
        RAISE EXCEPTION 'Migration aborted: a meal session has no default template';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.tickets
        WHERE template_id IS NULL
    ) THEN
        RAISE EXCEPTION 'Migration aborted: an existing ticket has no template';
    END IF;
END;
$check$;

ALTER TABLE public.meal_sessions
    ALTER COLUMN active_template_id SET NOT NULL;

ALTER TABLE public.tickets
    ALTER COLUMN template_id SET NOT NULL;

ALTER TABLE public.meal_sessions
    ADD CONSTRAINT meal_sessions_active_template_fkey
    FOREIGN KEY (active_template_id, id)
    REFERENCES public.ticket_templates(id, meal_session_id)
    ON DELETE RESTRICT;

ALTER TABLE public.ticket_templates
    ADD CONSTRAINT ticket_templates_meal_session_id_fkey
    FOREIGN KEY (meal_session_id)
    REFERENCES public.meal_sessions(id)
    ON DELETE RESTRICT;

ALTER TABLE public.tickets
    ADD CONSTRAINT tickets_template_meal_session_fkey
    FOREIGN KEY (template_id, meal_session_id)
    REFERENCES public.ticket_templates(id, meal_session_id)
    ON DELETE RESTRICT;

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


CREATE FUNCTION public.issue_ticket(
    p_meal_session_id BIGINT,
    p_persons SMALLINT,
    p_jalali_date VARCHAR,
    p_performed_by VARCHAR DEFAULT 'admin'
)
RETURNS TABLE(
    ticket_id BIGINT,
    meal_type VARCHAR,
    ticket_number BIGINT,
    ticket_code VARCHAR,
    persons SMALLINT,
    ticket_status VARCHAR
)
LANGUAGE plpgsql
AS $legacy$
BEGIN
    RETURN QUERY
    SELECT
        r.ticket_id,
        r.meal_type,
        r.ticket_number,
        r.ticket_code,
        r.persons,
        r.ticket_status
    FROM public.issue_ticket(
        p_meal_session_id,
        p_persons,
        p_jalali_date,
        p_performed_by,
        gen_random_uuid()
    ) AS r;
END;
$legacy$;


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

COMMIT;
