import subprocess
import tempfile
import xml.etree.ElementTree as ET

from pathlib import Path

from config import Config
from database import get_connection


PROJECT_DIR = Path(__file__).resolve().parents[2]
FONT_PATH = PROJECT_DIR / "ticket_templates/fonts/AP_Yekan_black_Bold__TrueType_.ttf"

SVG_NS = "http://www.w3.org/2000/svg"


def _add_ticket_text(svg_path, persons, ticket_code, meal_type):
    tree = ET.parse(svg_path)
    root = tree.getroot()

    namespace = ""
    if root.tag.startswith("{"):
        namespace = root.tag.split("}", 1)[0] + "}"

    def add_text(value, attributes):
        element = ET.SubElement(root, f"{namespace}text", attributes)
        element.text = str(value)

    persian_persons = str(persons).translate(
        str.maketrans("0123456789", "۰۱۲۳۴۵۶۷۸۹")
    )

    add_text(
        persian_persons,
        {
            "x": "66",
            "y": "82.5",
            "font-family": "APYekan",
            "font-weight": "900",
            "font-size": "100",
            "text-anchor": "middle",
            "dominant-baseline": "central",
            "fill": "#000000",
        },
    )

    serial_font_size = "7" if meal_type == "lunch" else "4.5"

    add_text(
        ticket_code,
        {
            "x": "5.5",
            "y": "95",
            "transform": "rotate(-90 5.5 95)",
            "font-family": "APYekan",
            "font-size": serial_font_size,
            "font-weight": "900",
            "text-anchor": "middle",
            "dominant-baseline": "central",
            "fill": "#000000",
        },
    )

    ET.register_namespace("", SVG_NS)
    ET.register_namespace("xlink", "http://www.w3.org/1999/xlink")
    return ET.tostring(root, encoding="unicode")


def _render_pdf(svg_path, persons, ticket_code, meal_type, output_path):
    if not FONT_PATH.is_file():
        raise FileNotFoundError(f"Font file not found: {FONT_PATH}")

    svg_content = _add_ticket_text(
        svg_path, persons, ticket_code, meal_type
    )

    html = f"""<!DOCTYPE html>
<html>
<head>
<meta charset="UTF-8">
<style>
@font-face {{
    font-family: APYekan;
    src: url('{FONT_PATH.as_uri()}') format('truetype');
    font-weight: 900;
}}
@page {{
    size: 80mm 50mm;
    margin: 0;
}}
html, body {{
    width: 80mm;
    height: 50mm;
    margin: 0;
    padding: 0;
    overflow: hidden;
}}
body {{
    display: flex;
    justify-content: center;
    align-items: center;
}}
svg {{
    display: block;
    flex: 0 0 80mm;
    width: 80mm;
    height: 50mm;
    transform: translate(-3mm, 0) scale(0.90);
    transform-origin: center center;
}}
</style>
</head>
<body>
{svg_content}
</body>
</html>
"""

    with tempfile.TemporaryDirectory(prefix="food-ticket-print-") as temp:
        temp_dir = Path(temp)
        html_path = temp_dir / "ticket.html"
        profile_path = temp_dir / "chrome-profile"

        html_path.write_text(html, encoding="utf-8")

        command = [
            Config.CHROME_BIN,
            "--headless",
            "--no-sandbox",
            "--disable-gpu",
            "--disable-dev-shm-usage",
            "--disable-background-networking",
            "--disable-extensions",
            "--no-first-run",
            "--no-pdf-header-footer",
            "--allow-file-access-from-files",
            f"--user-data-dir={profile_path}",
            f"--print-to-pdf={output_path}",
            html_path.as_uri(),
        ]

        result = subprocess.run(
            command,
            capture_output=True,
            text=True,
            timeout=45,
            check=False,
        )

        if result.returncode != 0:
            raise RuntimeError(
                f"Chrome PDF generation failed: {result.stderr[-1500:]}"
            )

        if not output_path.is_file() or output_path.stat().st_size == 0:
            raise RuntimeError("Generated PDF is missing or empty.")


def generate_ticket_preview(ticket_id):
    if isinstance(ticket_id, bool) or int(ticket_id) <= 0:
        raise ValueError("شناسه ژتون معتبر نیست.")

    ticket_id = int(ticket_id)

    with get_connection() as conn:
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT
                    t.id AS ticket_id,
                    t.ticket_code,
                    t.persons,
                    t.status AS ticket_status,
                    ms.meal_type,
                    tt.file_path AS template_path
                FROM public.tickets AS t
                JOIN public.meal_sessions AS ms
                    ON ms.id = t.meal_session_id
                JOIN public.ticket_templates AS tt
                    ON tt.id = t.template_id
                WHERE t.id = %s
                """,
                (ticket_id,),
            )

            row = cur.fetchone()
            if row is None:
                raise LookupError("ژتون موردنظر پیدا نشد.")

            columns = [item.name for item in cur.description]
            ticket = dict(zip(columns, row))

    if ticket["ticket_status"] != "valid":
        raise PermissionError("پیش‌نمایش ژتون لغوشده امکان‌پذیر نیست.")

    template_path = (
        PROJECT_DIR / ticket["template_path"]
    ).resolve()

    if not template_path.is_relative_to(PROJECT_DIR):
        raise ValueError("مسیر قالب خارج از پوشه پروژه است.")

    if not template_path.is_file():
        raise FileNotFoundError("فایل قالب ژتون پیدا نشد.")

    with tempfile.TemporaryDirectory(
        prefix="food-ticket-preview-"
    ) as temp:
        pdf_path = Path(temp) / "ticket.pdf"

        _render_pdf(
            template_path,
            ticket["persons"],
            ticket["ticket_code"],
            ticket["meal_type"],
            pdf_path,
        )

        return pdf_path.read_bytes()


class PrintSubmissionUncertain(RuntimeError):
    """CUPS submission may have succeeded, but confirmation was not received."""


def _submit_pdf(pdf_path, printer_name):
    command = [
        "lp",
        "-d", printer_name,
        "-o", "PageSize=78X80MMY50MM",
        "-o", "PageCut=2PageCutFeed",
        "-o", "Resolution=180dpi",
        "-o", "scaling=100",
        str(pdf_path),
    ]

    try:
        result = subprocess.run(
            command,
            capture_output=True,
            text=True,
            timeout=30,
            check=False,
        )
    except subprocess.TimeoutExpired as exc:
        raise PrintSubmissionUncertain(
            "مهلت انتظار پاسخ CUPS تمام شد؛ ممکن است درخواست چاپ ثبت شده باشد."
        ) from exc
    except OSError as exc:
        raise PrintSubmissionUncertain(
            f"وضعیت ارسال به CUPS نامشخص است: {exc}"
        ) from exc

    if result.returncode != 0:
        raise PrintSubmissionUncertain(
            f"پاسخ CUPS موفقیت ارسال را تأیید نکرد: {result.stderr[-1500:]}"
        )

    return result.stdout.strip()


def process_print_job(print_log_id):
    if isinstance(print_log_id, bool) or int(print_log_id) <= 0:
        raise ValueError("شناسه درخواست چاپ معتبر نیست.")

    print_log_id = int(print_log_id)

    # Claim the job atomically. The transaction ends before PDF rendering.
    with get_connection() as conn:
        with conn.cursor() as cur:
            cur.execute(
                """
                UPDATE public.ticket_print_logs
                SET print_status = 'processing',
                    processing_started_at = CURRENT_TIMESTAMP
                WHERE id = %s
                  AND print_status = 'queued'
                RETURNING id
                """,
                (print_log_id,),
            )
            claimed = cur.fetchone()

            if claimed is None:
                cur.execute(
                    """
                    SELECT print_status
                    FROM public.ticket_print_logs
                    WHERE id = %s
                    """,
                    (print_log_id,),
                )
                row = cur.fetchone()

                if row is None:
                    raise ValueError("درخواست چاپ پیدا نشد.")

                return {
                    "print_log_id": print_log_id,
                    "print_status": row[0],
                    "message": "این درخواست قبلاً دریافت یا پردازش شده است.",
                }

            cur.execute(
                """
                SELECT
                    pl.printer_name,
                    t.id AS ticket_id,
                    t.ticket_code,
                    t.persons,
                    t.status AS ticket_status,
                    ms.meal_type,
                    tt.file_path AS template_path
                FROM public.ticket_print_logs AS pl
                JOIN public.tickets AS t ON t.id = pl.ticket_id
                JOIN public.meal_sessions AS ms
                    ON ms.id = t.meal_session_id
                JOIN public.ticket_templates AS tt
                    ON tt.id = t.template_id
                WHERE pl.id = %s
                """,
                (print_log_id,),
            )

            row = cur.fetchone()
            if row is None:
                raise RuntimeError("اطلاعات ژتون یا قالب چاپ پیدا نشد.")

            columns = [item.name for item in cur.description]
            job = dict(zip(columns, row))

    def finish(status, error=None):
        with get_connection() as conn:
            with conn.cursor() as cur:
                cur.execute(
                    """
                    SELECT public.complete_print_job(
                        %s, %s, %s
                    )
                    """,
                    (print_log_id, status, error),
                )
                result = cur.fetchone()

                if result is None or result[0] is not True:
                    raise RuntimeError("ثبت نتیجه چاپ انجام نشد.")

    if job["ticket_status"] != "valid":
        error = "چاپ به دلیل لغو ژتون انجام نشد."
        finish("failed", error)
        return {
            "print_log_id": print_log_id,
            "print_status": "failed",
            "error": error,
        }

    printer_name = (job["printer_name"] or Config.PRINTER_NAME)
    if not isinstance(printer_name, str) or not printer_name.strip():
        error = "نام چاپگر معتبر نیست."
        finish("failed", error)
        return {
            "print_log_id": print_log_id,
            "print_status": "failed",
            "error": error,
        }

    printer_name = printer_name.strip()

    submission_started = False

    try:
        template_path = (
            PROJECT_DIR / job["template_path"]
        ).resolve()

        if not template_path.is_relative_to(PROJECT_DIR):
            raise ValueError("مسیر قالب خارج از پوشه پروژه است.")

        if not template_path.is_file():
            raise FileNotFoundError(
                f"Ticket template not found: {template_path}"
            )

        with tempfile.TemporaryDirectory(
            prefix="food-ticket-pdf-"
        ) as temp:
            pdf_path = Path(temp) / "ticket.pdf"

            _render_pdf(
                template_path,
                job["persons"],
                job["ticket_code"],
                job["meal_type"],
                pdf_path,
            )

            # Lock the ticket until CUPS confirms submission.
            # This serializes printing against concurrent cancellation.
            with get_connection() as conn:
                with conn.cursor() as cur:
                    cur.execute(
                        """
                        SELECT status
                        FROM public.tickets
                        WHERE id = %s
                        FOR UPDATE
                        """,
                        (job["ticket_id"],),
                    )
                    ticket_row = cur.fetchone()

                    if ticket_row is None or ticket_row[0] != "valid":
                        raise RuntimeError(
                            "چاپ به دلیل لغو یا نامعتبر بودن ژتون متوقف شد."
                        )

                submission_started = True
                cups_result = _submit_pdf(pdf_path, printer_name)

    except PrintSubmissionUncertain as exc:
        error = str(exc).strip() or type(exc).__name__

        return {
            "print_log_id": print_log_id,
            "print_status": "processing",
            "message": (
                "نتیجه ارسال به چاپگر نامشخص است؛ "
                "برای جلوگیری از چاپ تکراری، درخواست دوباره ارسال نشد."
            ),
            "error": error[:2000],
        }

    except Exception as exc:
        error = str(exc).strip() or type(exc).__name__
        error = error[:2000]

        if submission_started:
            return {
                "print_log_id": print_log_id,
                "print_status": "processing",
                "message": (
                    "نتیجه ارسال به چاپگر نامشخص است؛ "
                    "برای جلوگیری از چاپ تکراری، درخواست دوباره ارسال نشد."
                ),
                "error": error,
            }

        finish("failed", error)

        return {
            "print_log_id": print_log_id,
            "print_status": "failed",
            "error": error,
        }

    finish("printed")

    return {
        "print_log_id": print_log_id,
        "print_status": "printed",
        "printer_name": printer_name,
        "cups_result": cups_result,
    }
