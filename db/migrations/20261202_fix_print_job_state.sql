BEGIN;

ALTER TABLE public.ticket_print_logs
    ADD COLUMN processing_started_at timestamptz;

-- Preserve valid historical print records.
UPDATE public.ticket_print_logs
SET processing_started_at = COALESCE(completed_at, requested_at)
WHERE print_status IN ('printed', 'failed')
  AND processing_started_at IS NULL;

ALTER TABLE public.ticket_print_logs
    DROP CONSTRAINT chk_print_log_completion_consistency,
    DROP CONSTRAINT ticket_print_logs_print_status_check;

ALTER TABLE public.ticket_print_logs
    ADD CONSTRAINT ticket_print_logs_print_status_check
    CHECK (print_status IN ('queued', 'processing', 'printed', 'failed'));

ALTER TABLE public.ticket_print_logs
    ADD CONSTRAINT chk_print_log_completion_consistency CHECK (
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
    );

CREATE OR REPLACE FUNCTION public.complete_print_job(
    p_print_log_id bigint,
    p_print_status text,
    p_error_message text DEFAULT NULL
)
RETURNS boolean
LANGUAGE plpgsql
AS $$
DECLARE
    v_current_status text;
BEGIN
    IF p_print_status NOT IN ('printed', 'failed') THEN
        RAISE EXCEPTION 'Invalid print status';
    END IF;

    IF p_print_status = 'failed'
       AND (p_error_message IS NULL OR btrim(p_error_message) = '') THEN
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
            THEN btrim(p_error_message)
            ELSE NULL
        END
    WHERE id = p_print_log_id;

    RETURN TRUE;
END;
$$;

COMMIT;
