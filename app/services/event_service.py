from database import get_connection


def _fetch_all(query, params=()):
    with get_connection() as conn:
        with conn.cursor() as cur:
            cur.execute(query, params)
            columns = [column.name for column in cur.description]
            return [
                dict(zip(columns, row))
                for row in cur.fetchall()
            ]


def get_active_events():
    query = """
        SELECT
            event_id, event_name, event_date, event_location,
            event_status, meal_session_id, meal_type,
            meal_session_status, total_issued_tickets,
            valid_ticket_count, valid_person_count,
            cancelled_ticket_count
        FROM public.v_event_meal_summary
        WHERE event_status = 'active'
        ORDER BY event_date DESC, event_id DESC,
            CASE meal_type
                WHEN 'lunch' THEN 1
                WHEN 'dinner' THEN 2
            END
    """
    return _fetch_all(query)


def get_all_events(status=None):
    query = """
        SELECT *
        FROM public.v_event_summary
        WHERE (%s::TEXT IS NULL OR event_status = %s::TEXT)
        ORDER BY event_date DESC, event_id DESC
    """
    return _fetch_all(query, (status, status))


def get_event_details(event_id):
    query = """
        SELECT *
        FROM public.v_event_meal_summary
        WHERE event_id = %s
        ORDER BY CASE meal_type
            WHEN 'lunch' THEN 1
            WHEN 'dinner' THEN 2
        END
    """
    return _fetch_all(query, (int(event_id),))


def create_event(name, event_date, location=None, notes=None):
    with get_connection() as conn:
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT public.create_event(
                    %s::TEXT, %s::DATE, %s::TEXT, %s::TEXT
                )
                """,
                (name, event_date, location, notes)
            )
            return cur.fetchone()[0]


def update_event(event_id, name, event_date, location=None, notes=None):
    with get_connection() as conn:
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT public.update_event(
                    %s::BIGINT, %s::TEXT, %s::DATE,
                    %s::TEXT, %s::TEXT
                )
                """,
                (int(event_id), name, event_date, location, notes)
            )
            return cur.fetchone()[0]


def archive_event(event_id):
    with get_connection() as conn:
        with conn.cursor() as cur:
            cur.execute(
                "SELECT public.archive_event(%s::BIGINT)",
                (int(event_id),)
            )
            return cur.fetchone()[0]


def restore_event(event_id):
    with get_connection() as conn:
        with conn.cursor() as cur:
            cur.execute(
                "SELECT public.restore_event(%s::BIGINT)",
                (int(event_id),)
            )
            return cur.fetchone()[0]


def get_event_for_edit(event_id):
    query = """
        SELECT
            id AS event_id,
            event_name,
            event_date,
            event_location,
            notes,
            status AS event_status
        FROM public.events
        WHERE id = %s
    """
    rows = _fetch_all(query, (int(event_id),))
    return rows[0] if rows else None
