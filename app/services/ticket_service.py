from datetime import datetime
from uuid import UUID
from zoneinfo import ZoneInfo

import jdatetime

from config import Config
from database import get_connection


def issue_ticket(
    meal_session_id,
    persons,
    request_id,
    performed_by="admin"
):
    meal_session_id = int(meal_session_id)
    persons = int(persons)

    try:
        request_id = str(UUID(str(request_id)))
    except (ValueError, TypeError, AttributeError):
        raise ValueError("شناسه درخواست معتبر نیست.")

    if meal_session_id <= 0:
        raise ValueError("وعده غذایی انتخاب‌شده معتبر نیست.")

    if not 1 <= persons <= 9:
        raise ValueError("تعداد نفرات باید بین ۱ تا ۹ باشد.")

    today = datetime.now(ZoneInfo(Config.TIMEZONE)).date()
    jalali_today = jdatetime.date.fromgregorian(date=today)
    jalali_date = jalali_today.strftime("%Y%m%d")

    query = """
        SELECT
            ticket_id,
            meal_type,
            ticket_number,
            ticket_code,
            persons,
            ticket_status,
            print_log_id
        FROM public.issue_ticket(
            %s::BIGINT,
            %s::SMALLINT,
            %s::VARCHAR,
            %s::VARCHAR,
            %s::UUID
        )
    """

    with get_connection() as conn:
        with conn.cursor() as cur:
            cur.execute(
                query,
                (
                    meal_session_id,
                    persons,
                    jalali_date,
                    performed_by,
                    request_id
                )
            )

            row = cur.fetchone()

            if row is None:
                raise RuntimeError(
                    "تابع صدور ژتون نتیجه‌ای برنگرداند."
                )

            columns = [column.name for column in cur.description]
            return dict(zip(columns, row))


def _call_ticket_function(query, params):
    with get_connection() as conn:
        with conn.cursor() as cur:
            cur.execute(query, params)
            row = cur.fetchone()

            if row is None:
                raise RuntimeError("عملیات ژتون نتیجه‌ای برنگرداند.")

            columns = [column.name for column in cur.description]
            return dict(zip(columns, row))



def complete_print_job(print_log_id, print_status, error_message=None):
    if isinstance(print_log_id, bool) or int(print_log_id) <= 0:
        raise ValueError("شناسه درخواست چاپ معتبر نیست.")

    if print_status not in ("printed", "failed"):
        raise ValueError("وضعیت چاپ معتبر نیست.")

    if print_status == "failed":
        if not isinstance(error_message, str) or not error_message.strip():
            raise ValueError("شرح خطای چاپ الزامی است.")
    else:
        error_message = None

    query = """
        SELECT public.complete_print_job(
            %s::BIGINT,
            %s::TEXT,
            %s::TEXT
        )
    """

    with get_connection() as conn:
        with conn.cursor() as cur:
            cur.execute(
                query,
                (int(print_log_id), print_status, error_message)
            )
            row = cur.fetchone()

            if row is None or row[0] is not True:
                raise RuntimeError("ثبت نتیجه چاپ انجام نشد.")

            return True


def update_ticket_persons(ticket_id, persons, performed_by="admin"):
    if isinstance(persons, bool) or not isinstance(persons, int):
        raise ValueError("تعداد نفرات باید عدد صحیح باشد.")

    if not 1 <= persons <= 9:
        raise ValueError("تعداد نفرات باید بین ۱ تا ۹ باشد.")

    if isinstance(ticket_id, bool) or int(ticket_id) <= 0:
        raise ValueError("شناسه ژتون معتبر نیست.")

    query = """
        SELECT *
        FROM public.update_ticket_persons(
            %s::BIGINT,
            %s::SMALLINT,
            %s::VARCHAR
        )
    """

    return _call_ticket_function(
        query, (int(ticket_id), persons, performed_by)
    )


def cancel_ticket(ticket_id, reason, performed_by="admin"):
    if isinstance(ticket_id, bool) or int(ticket_id) <= 0:
        raise ValueError("شناسه ژتون معتبر نیست.")

    if not isinstance(reason, str) or not reason.strip():
        raise ValueError("علت ابطال ژتون الزامی است.")

    query = """
        SELECT *
        FROM public.cancel_ticket(
            %s::BIGINT,
            %s::TEXT,
            %s::VARCHAR
        )
    """

    return _call_ticket_function(
        query, (int(ticket_id), reason.strip(), performed_by)
    )


def restore_ticket(ticket_id, performed_by="admin"):
    if isinstance(ticket_id, bool) or int(ticket_id) <= 0:
        raise ValueError("شناسه ژتون معتبر نیست.")

    query = """
        SELECT *
        FROM public.restore_ticket(
            %s::BIGINT,
            %s::VARCHAR
        )
    """

    return _call_ticket_function(
        query, (int(ticket_id), performed_by)
    )


def request_ticket_reprint(
    ticket_id,
    printer_name="SRP-330II",
    performed_by="admin"
):
    if isinstance(ticket_id, bool) or int(ticket_id) <= 0:
        raise ValueError("شناسه ژتون معتبر نیست.")

    query = """
        SELECT *
        FROM public.request_ticket_reprint(
            %s::BIGINT,
            %s::VARCHAR,
            %s::VARCHAR
        )
    """

    return _call_ticket_function(
        query, (int(ticket_id), printer_name, performed_by)
    )


def get_tickets(search=None, status=None, meal_type=None):
    conditions = []
    params = []

    if search:
        conditions.append("""
            (
                ticket_code ILIKE %s
                OR event_name ILIKE %s
                OR CAST(ticket_number AS TEXT) ILIKE %s
            )
        """)
        term = f"%{search.strip()}%"
        params.extend([term, term, term])

    if status in ("valid", "cancelled"):
        conditions.append("ticket_status = %s")
        params.append(status)

    if meal_type in ("lunch", "dinner"):
        conditions.append("meal_type = %s")
        params.append(meal_type)

    where_clause = (
        "WHERE " + " AND ".join(conditions)
        if conditions else ""
    )

    query = f"""
        SELECT *
        FROM public.v_ticket_details
        {where_clause}
        ORDER BY issued_at DESC, ticket_id DESC
        LIMIT 500
    """

    with get_connection() as conn:
        with conn.cursor() as cur:
            cur.execute(query, tuple(params))
            columns = [column.name for column in cur.description]
            return [
                dict(zip(columns, row))
                for row in cur.fetchall()
            ]


def get_ticket_details(ticket_id):
    ticket_query = """
        SELECT *
        FROM public.v_ticket_details
        WHERE ticket_id = %s
    """

    audit_query = """
        SELECT
            id,
            action,
            old_values,
            new_values,
            performed_at,
            performed_by,
            notes
        FROM public.ticket_audit_logs
        WHERE ticket_id = %s
        ORDER BY performed_at DESC, id DESC
    """

    print_query = """
        SELECT
            print_log_id,
            print_type,
            print_status,
            printer_name,
            requested_at,
            completed_at,
            error_message,
            notes
        FROM public.v_ticket_print_history
        WHERE ticket_id = %s
        ORDER BY requested_at DESC, print_log_id DESC
    """

    with get_connection() as conn:
        with conn.cursor() as cur:
            cur.execute(ticket_query, (int(ticket_id),))
            row = cur.fetchone()

            if row is None:
                return None

            columns = [column.name for column in cur.description]
            ticket = dict(zip(columns, row))

            cur.execute(audit_query, (int(ticket_id),))
            columns = [column.name for column in cur.description]
            ticket["audit_history"] = [
                dict(zip(columns, item))
                for item in cur.fetchall()
            ]

            cur.execute(print_query, (int(ticket_id),))
            columns = [column.name for column in cur.description]
            ticket["print_history"] = [
                dict(zip(columns, item))
                for item in cur.fetchall()
            ]

            return ticket


def get_ticket_report(start_date=None, end_date=None,
                      event_id=None, meal_type=None):
    conditions = []
    params = []

    if start_date:
        conditions.append("event_date >= %s")
        params.append(start_date)

    if end_date:
        conditions.append("event_date <= %s")
        params.append(end_date)

    if event_id:
        conditions.append("event_id = %s")
        params.append(event_id)

    if meal_type in ("lunch", "dinner"):
        conditions.append("meal_type = %s")
        params.append(meal_type)

    where_clause = (
        "WHERE " + " AND ".join(conditions)
        if conditions else ""
    )

    query = f"""
        SELECT
            event_id,
            event_name,
            event_date,
            meal_type,
            COUNT(*)::INTEGER AS total_tickets,
            COUNT(*) FILTER (
                WHERE ticket_status = 'valid'
            )::INTEGER AS valid_tickets,
            COUNT(*) FILTER (
                WHERE ticket_status = 'cancelled'
            )::INTEGER AS cancelled_tickets,
            COALESCE(SUM(persons) FILTER (
                WHERE ticket_status = 'valid'
            ), 0)::INTEGER AS valid_persons,
            COALESCE(SUM(persons) FILTER (
                WHERE ticket_status = 'cancelled'
            ), 0)::INTEGER AS cancelled_persons
        FROM public.v_ticket_details
        {where_clause}
        GROUP BY event_id, event_name, event_date, meal_type
        ORDER BY event_date DESC, event_id DESC,
                 CASE meal_type
                     WHEN 'lunch' THEN 1
                     ELSE 2
                 END
    """

    with get_connection() as conn:
        with conn.cursor() as cur:
            cur.execute(query, tuple(params))
            columns = [column.name for column in cur.description]
            return [
                dict(zip(columns, row))
                for row in cur.fetchall()
            ]
