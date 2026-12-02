from datetime import date
from pathlib import Path
from io import BytesIO
import re
import subprocess
import tempfile

import jdatetime

from flask import Blueprint, jsonify, render_template, request, send_file, current_app
from config import Config
from app.services.print_service import process_print_job, generate_ticket_preview
from openpyxl import Workbook
from openpyxl.styles import Font, Alignment, PatternFill
from reportlab.lib import colors
from reportlab.lib.enums import TA_CENTER, TA_RIGHT
from reportlab.lib.pagesizes import A4, landscape
from reportlab.lib.styles import getSampleStyleSheet, ParagraphStyle
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.platypus import (
    SimpleDocTemplate, Paragraph, Spacer, Table, TableStyle
)
import arabic_reshaper
from bidi.algorithm import get_display

from database import test_connection
from app.services.event_service import (
    get_active_events,
    get_all_events,
    get_event_details,
    get_event_for_edit,
    create_event,
    update_event,
    archive_event,
    restore_event,
)
from app.services.ticket_service import (
    issue_ticket,
    get_tickets,
    get_ticket_details,
    update_ticket_persons,
    cancel_ticket,
    restore_ticket,
    request_ticket_reprint,
    get_ticket_report,
)

def parse_jalali_date(value):
    if not isinstance(value, str):
        raise ValueError("تاریخ مراسم معتبر نیست.")

    value = value.translate(str.maketrans(
        "۰۱۲۳۴۵۶۷۸۹٠١٢٣٤٥٦٧٨٩",
        "01234567890123456789"
    )).strip().replace("-", "/")

    if not re.fullmatch(r"\d{4}/\d{1,2}/\d{1,2}", value):
        raise ValueError("تاریخ را به شکل ۱۴۰۵/۰۹/۱۰ وارد کنید.")

    try:
        year, month, day = map(int, value.split("/"))
        return jdatetime.date(year, month, day).togregorian()
    except ValueError:
        raise ValueError("تاریخ شمسی واردشده معتبر نیست.")


def format_jalali_date(value):
    if isinstance(value, str):
        value = date.fromisoformat(value[:10])

    jalali = jdatetime.date.fromgregorian(date=value)
    return jalali.strftime("%Y/%m/%d")


main = Blueprint("main", __name__)


@main.route("/")
def index():
    return render_template("index.html")


@main.route("/health")
def health():
    try:
        database, username, timezone = test_connection()
        return jsonify({
            "status": "healthy",
            "database": database,
            "database_user": username,
            "timezone": timezone
        })
    except Exception:
        return jsonify({
            "status": "unhealthy",
            "database": "connection failed"
        }), 503


@main.route("/issue")
def issue_page():
    events = get_active_events()
    return render_template("issue.html", events=events)


@main.route("/events")
def events_page():
    return render_template("events.html")


@main.route("/api/events", methods=["GET"])
def events_list():
    status = request.args.get("status") or None

    if status not in (None, "active", "archived"):
        return jsonify({
            "status": "error",
            "message": "فیلتر وضعیت معتبر نیست."
        }), 400

    try:
        return jsonify({
            "status": "success",
            "events": get_all_events(status)
        })
    except Exception:
        main.logger.exception("Loading events failed")
        return jsonify({
            "status": "error",
            "message": "دریافت فهرست مراسم‌ها ناموفق بود."
        }), 500


@main.route("/api/events/<int:event_id>", methods=["GET"])
def event_details(event_id):
    try:
        details = get_event_details(event_id)

        if not details:
            return jsonify({
                "status": "error",
                "message": "مراسم موردنظر پیدا نشد."
            }), 404

        return jsonify({
            "status": "success",
            "meals": details
        })
    except Exception:
        main.logger.exception("Loading event details failed")
        return jsonify({
            "status": "error",
            "message": "دریافت جزئیات مراسم ناموفق بود."
        }), 500



@main.route("/api/events/<int:event_id>/edit-data", methods=["GET"])
def event_edit_data(event_id):
    try:
        event = get_event_for_edit(event_id)

        if not event:
            return jsonify({
                "status": "error",
                "message": "مراسم موردنظر پیدا نشد."
            }), 404

        if event["event_status"] != "active":
            return jsonify({
                "status": "error",
                "message": "مراسم آرشیوشده قابل ویرایش نیست."
            }), 409

        return jsonify({
            "status": "success",
            "event": event
        })
    except Exception:
        main.logger.exception("Loading event for edit failed")
        return jsonify({
            "status": "error",
            "message": "دریافت اطلاعات مراسم ناموفق بود."
        }), 500


@main.route("/api/events", methods=["POST"])
def event_create():
    data = request.get_json(silent=True) or {}

    try:
        name = data.get("event_name")
        event_date = data.get("event_date")
        location = data.get("event_location") or None
        notes = data.get("notes") or None

        if not isinstance(name, str) or not name.strip():
            raise ValueError("نام مراسم الزامی است.")

        if not isinstance(event_date, str):
            raise ValueError("تاریخ مراسم معتبر نیست.")

        event_date = parse_jalali_date(event_date).isoformat()

        event_id = create_event(
            name.strip(), event_date, location, notes
        )

        return jsonify({
            "status": "success",
            "message": "مراسم با موفقیت ایجاد شد.",
            "event_id": event_id
        }), 201

    except ValueError as exc:
        return jsonify({
            "status": "error",
            "message": str(exc)
        }), 400
    except Exception:
        main.logger.exception("Creating event failed")
        return jsonify({
            "status": "error",
            "message": "ایجاد مراسم ناموفق بود."
        }), 500


@main.route("/api/events/<int:event_id>", methods=["PUT"])
def event_update(event_id):
    data = request.get_json(silent=True) or {}

    try:
        name = data.get("event_name")
        event_date = data.get("event_date")
        location = data.get("event_location") or None
        notes = data.get("notes") or None

        if not isinstance(name, str) or not name.strip():
            raise ValueError("نام مراسم الزامی است.")

        if not isinstance(event_date, str):
            raise ValueError("تاریخ مراسم معتبر نیست.")

        event_date = parse_jalali_date(event_date).isoformat()

        updated = update_event(
            event_id, name.strip(), event_date, location, notes
        )

        if not updated:
            return jsonify({
                "status": "error",
                "message": "مراسم قابل ویرایش نیست."
            }), 409

        return jsonify({
            "status": "success",
            "message": "اطلاعات مراسم به‌روزرسانی شد."
        })

    except ValueError as exc:
        return jsonify({
            "status": "error",
            "message": str(exc)
        }), 400
    except Exception:
        main.logger.exception("Updating event failed")
        return jsonify({
            "status": "error",
            "message": "ویرایش مراسم ناموفق بود."
        }), 500


@main.route("/api/events/<int:event_id>/archive", methods=["POST"])
def event_archive(event_id):
    try:
        archived = archive_event(event_id)

        if not archived:
            return jsonify({
                "status": "error",
                "message": "آرشیو مراسم انجام نشد."
            }), 409

        return jsonify({
            "status": "success",
            "message": "مراسم به آرشیو منتقل شد."
        })
    except Exception:
        main.logger.exception("Archiving event failed")
        return jsonify({
            "status": "error",
            "message": "آرشیو مراسم ناموفق بود."
        }), 500


@main.route("/api/events/<int:event_id>/restore", methods=["POST"])
def event_restore(event_id):
    try:
        restored = restore_event(event_id)

        if not restored:
            return jsonify({
                "status": "error",
                "message": "بازیابی مراسم انجام نشد."
            }), 409

        return jsonify({
            "status": "success",
            "message": "مراسم بازیابی شد."
        })
    except Exception:
        main.logger.exception("Restoring event failed")
        return jsonify({
            "status": "error",
            "message": "بازیابی مراسم ناموفق بود."
        }), 500


@main.route("/api/tickets", methods=["POST"])
def create_ticket():
    data = request.get_json(silent=True) or {}

    try:
        session_id = data.get("meal_session_id")
        persons = data.get("persons")
        request_id = data.get("request_id")

        if not isinstance(request_id, str) or not request_id.strip():
            raise ValueError("شناسه درخواست معتبر نیست.")

        if (isinstance(session_id, bool)
                or not isinstance(session_id, int)
                or session_id <= 0):
            raise ValueError("وعده غذایی انتخاب‌شده معتبر نیست.")

        if (isinstance(persons, bool)
                or not isinstance(persons, int)
                or not 1 <= persons <= 9):
            raise ValueError("تعداد نفرات باید عدد صحیح بین ۱ تا ۹ باشد.")

        result = issue_ticket(
            meal_session_id=session_id,
            persons=persons,
            request_id=request_id
        )

        print_result = None
        print_log_id = result.get("print_log_id")

        if print_log_id is not None:
            try:
                print_result = process_print_job(print_log_id)
            except Exception:
                main.logger.exception(
                    "Processing initial ticket print failed"
                )
                print_result = {
                    "print_log_id": print_log_id,
                    "print_status": "unknown",
                    "message": "وضعیت نهایی چاپ تأیید نشد؛ از ارسال مجدد خودداری کنید."
                }

        return jsonify({
            "status": "success",
            "message": "ژتون با موفقیت صادر شد.",
            "ticket": result,
            "print": print_result
        }), 201

    except ValueError as exc:
        return jsonify({
            "status": "error",
            "message": str(exc)
        }), 400

    except Exception:
        main.logger.exception("Ticket issuance failed")
        return jsonify({
            "status": "error",
            "message": "صدور ژتون انجام نشد. خطای داخلی رخ داده است."
        }), 500



@main.route("/reports")
def reports_page():
    return render_template("reports.html")


@main.route("/tickets")
def tickets_page():
    return render_template("tickets.html")



@main.route("/api/reports/tickets", methods=["GET"])
def ticket_report():
    try:
        start_value = request.args.get("start_date") or None
        end_value = request.args.get("end_date") or None
        event_value = request.args.get("event_id") or None
        meal_type = request.args.get("meal_type") or None

        start_date = (
            parse_jalali_date(start_value)
            if start_value else None
        )
        end_date = (
            parse_jalali_date(end_value)
            if end_value else None
        )

        if start_date and end_date and start_date > end_date:
            return jsonify({
                "status": "error",
                "message": "تاریخ شروع نباید بعد از تاریخ پایان باشد."
            }), 400

        if event_value:
            if not event_value.isdigit() or int(event_value) <= 0:
                return jsonify({
                    "status": "error",
                    "message": "شناسه مراسم معتبر نیست."
                }), 400
            event_value = int(event_value)

        if meal_type not in (None, "lunch", "dinner"):
            return jsonify({
                "status": "error",
                "message": "نوع وعده غذایی معتبر نیست."
            }), 400

        rows = get_ticket_report(
            start_date=start_date,
            end_date=end_date,
            event_id=event_value,
            meal_type=meal_type
        )

        for row in rows:
            row["event_date"] = format_jalali_date(
                row["event_date"]
            )

        return jsonify({
            "status": "success",
            "reports": rows
        })

    except ValueError as error:
        return jsonify({
            "status": "error",
            "message": str(error)
        }), 400

    except Exception:
        return jsonify({
            "status": "error",
            "message": "دریافت گزارش‌ها با خطا مواجه شد."
        }), 500

@main.route("/api/tickets", methods=["GET"])
def tickets_list():
    search = request.args.get("search", "").strip() or None
    status = request.args.get("status") or None
    meal_type = request.args.get("meal_type") or None

    if status not in (None, "valid", "cancelled"):
        return jsonify({
            "status": "error",
            "message": "فیلتر وضعیت ژتون معتبر نیست."
        }), 400

    if meal_type not in (None, "lunch", "dinner"):
        return jsonify({
            "status": "error",
            "message": "فیلتر وعده غذایی معتبر نیست."
        }), 400

    try:
        tickets = get_tickets(
            search=search,
            status=status,
            meal_type=meal_type
        )

        return jsonify({
            "status": "success",
            "tickets": tickets
        })

    except Exception:
        main.logger.exception("Loading tickets failed")
        return jsonify({
            "status": "error",
            "message": "دریافت فهرست ژتون‌ها ناموفق بود."
        }), 500


@main.route("/api/tickets/<int:ticket_id>", methods=["GET"])
def ticket_details(ticket_id):
    try:
        ticket = get_ticket_details(ticket_id)

        if ticket is None:
            return jsonify({
                "status": "error",
                "message": "ژتون موردنظر پیدا نشد."
            }), 404

        return jsonify({
            "status": "success",
            "ticket": ticket
        })

    except Exception:
        main.logger.exception("Loading ticket details failed")
        return jsonify({
            "status": "error",
            "message": "دریافت جزئیات ژتون ناموفق بود."
        }), 500


@main.route("/api/tickets/<int:ticket_id>/preview", methods=["GET"])
def ticket_preview(ticket_id):
    try:
        pdf_data = generate_ticket_preview(ticket_id)

        return send_file(
            BytesIO(pdf_data),
            mimetype="application/pdf",
            as_attachment=False,
            download_name=f"ticket-{ticket_id}.pdf",
        )

    except LookupError:
        return jsonify({
            "status": "error",
            "message": "ژتون موردنظر پیدا نشد."
        }), 404

    except PermissionError as exc:
        return jsonify({
            "status": "error",
            "message": str(exc)
        }), 409

    except Exception:
        main.logger.exception("Generating ticket preview failed")
        return jsonify({
            "status": "error",
            "message": "ساخت پیش‌نمایش ژتون ناموفق بود."
        }), 500


@main.route("/api/tickets/<int:ticket_id>/persons", methods=["PUT"])
def ticket_update_persons(ticket_id):
    data = request.get_json(silent=True) or {}
    persons = data.get("persons")

    if (
        isinstance(persons, bool)
        or not isinstance(persons, int)
        or not 1 <= persons <= 9
    ):
        return jsonify({
            "status": "error",
            "message": "تعداد نفرات باید عدد صحیح بین ۱ تا ۹ باشد."
        }), 400

    try:
        result = update_ticket_persons(ticket_id, persons)

        return jsonify({
            "status": "success",
            "message": "تعداد نفرات ژتون به‌روزرسانی شد.",
            "result": result
        })

    except Exception:
        main.logger.exception("Updating ticket persons failed")
        return jsonify({
            "status": "error",
            "message": "ویرایش تعداد نفرات انجام نشد."
        }), 409


@main.route("/api/tickets/<int:ticket_id>/cancel", methods=["POST"])
def ticket_cancel(ticket_id):
    data = request.get_json(silent=True) or {}
    reason = data.get("reason")

    if not isinstance(reason, str) or not reason.strip():
        return jsonify({
            "status": "error",
            "message": "ذکر دلیل ابطال ژتون الزامی است."
        }), 400

    try:
        result = cancel_ticket(ticket_id, reason.strip())

        return jsonify({
            "status": "success",
            "message": "ژتون با موفقیت باطل شد.",
            "result": result
        })

    except Exception:
        main.logger.exception("Cancelling ticket failed")
        return jsonify({
            "status": "error",
            "message": "ابطال ژتون انجام نشد."
        }), 409


@main.route("/api/tickets/<int:ticket_id>/restore", methods=["POST"])
def ticket_restore(ticket_id):
    try:
        result = restore_ticket(ticket_id)

        return jsonify({
            "status": "success",
            "message": "ژتون با موفقیت بازیابی شد.",
            "result": result
        })

    except Exception:
        main.logger.exception("Restoring ticket failed")
        return jsonify({
            "status": "error",
            "message": "بازیابی ژتون انجام نشد."
        }), 409


@main.route("/api/tickets/<int:ticket_id>/reprint", methods=["POST"])
def ticket_reprint(ticket_id):
    data = request.get_json(silent=True) or {}
    printer_name = data.get("printer_name", Config.PRINTER_NAME)

    if not isinstance(printer_name, str) or not printer_name.strip():
        return jsonify({
            "status": "error",
            "message": "نام چاپگر معتبر نیست."
        }), 400

    try:
        result = request_ticket_reprint(
            ticket_id,
            printer_name.strip()
        )

        print_result = None
        print_log_id = result.get("result_print_log_id")

        if print_log_id is not None:
            try:
                print_result = process_print_job(print_log_id)
            except Exception:
                main.logger.exception(
                    "Processing ticket reprint failed"
                )
                print_result = {
                    "print_log_id": print_log_id,
                    "print_status": "unknown",
                    "message": "وضعیت نهایی چاپ مجدد تأیید نشد؛ از ارسال مجدد خودداری کنید."
                }

        return jsonify({
            "status": "success",
            "message": "درخواست چاپ مجدد پردازش شد.",
            "result": result,
            "print": print_result
        })

    except Exception:
        main.logger.exception("Requesting ticket reprint failed")
        return jsonify({
            "status": "error",
            "message": "ثبت درخواست چاپ مجدد انجام نشد."
        }), 409


@main.route("/api/reports/tickets/excel", methods=["GET"])
def export_ticket_report_excel():
    try:
        start_value = request.args.get("start_date") or None
        end_value = request.args.get("end_date") or None
        event_value = request.args.get("event_id") or None
        meal_type = request.args.get("meal_type") or None

        start_date = parse_jalali_date(start_value) if start_value else None
        end_date = parse_jalali_date(end_value) if end_value else None

        if start_date and end_date and start_date > end_date:
            return jsonify({
                "status": "error",
                "message": "تاریخ شروع نباید بعد از تاریخ پایان باشد."
            }), 400

        if event_value:
            if not event_value.isdigit() or int(event_value) <= 0:
                return jsonify({
                    "status": "error",
                    "message": "شناسه مراسم معتبر نیست."
                }), 400
            event_value = int(event_value)

        if meal_type not in (None, "lunch", "dinner"):
            return jsonify({
                "status": "error",
                "message": "نوع وعده غذایی معتبر نیست."
            }), 400

        rows = get_ticket_report(
            start_date=start_date,
            end_date=end_date,
            event_id=event_value,
            meal_type=meal_type
        )

        for row in rows:
            row["event_date"] = format_jalali_date(row["event_date"])

        workbook = Workbook()
        summary = workbook.active
        summary.title = "خلاصه گزارش"
        summary.sheet_view.rightToLeft = True

        details = workbook.create_sheet("جزئیات")
        details.sheet_view.rightToLeft = True

        headers = [
            "نام مراسم", "تاریخ مراسم", "وعده غذایی",
            "کل ژتون‌ها", "ژتون معتبر", "ژتون باطل‌شده",
            "نفرات معتبر", "نفرات باطل‌شده"
        ]

        totals = {
            "tickets": sum(r["total_tickets"] for r in rows),
            "valid": sum(r["valid_tickets"] for r in rows),
            "cancelled": sum(r["cancelled_tickets"] for r in rows),
            "valid_persons": sum(r["valid_persons"] for r in rows),
            "cancelled_persons": sum(r["cancelled_persons"] for r in rows),
        }

        summary.append(["گزارش سامانه ژتون"])
        summary.append(["تاریخ شروع", start_value or "همه"])
        summary.append(["تاریخ پایان", end_value or "همه"])
        summary.append(["تعداد کل ژتون‌ها", totals["tickets"]])
        summary.append(["ژتون‌های معتبر", totals["valid"]])
        summary.append(["ژتون‌های باطل‌شده", totals["cancelled"]])
        summary.append(["نفرات دارای ژتون معتبر", totals["valid_persons"]])
        summary.append(["نفرات ژتون‌های باطل‌شده", totals["cancelled_persons"]])

        details.append(headers)

        for row in rows:
            details.append([
                row["event_name"],
                row["event_date"],
                "ناهار" if row["meal_type"] == "lunch" else "شام",
                row["total_tickets"],
                row["valid_tickets"],
                row["cancelled_tickets"],
                row["valid_persons"],
                row["cancelled_persons"],
            ])

        header_fill = PatternFill(
            fill_type="solid",
            fgColor="1E3A5F"
        )

        for sheet in (summary, details):
            for row in sheet.iter_rows():
                for cell in row:
                    cell.font = Font(name="Arial", size=11)
                    cell.alignment = Alignment(
                        horizontal="right",
                        vertical="center"
                    )

        for cell in details[1]:
            cell.font = Font(
                name="Arial",
                size=11,
                bold=True,
                color="FFFFFF"
            )
            cell.fill = header_fill
            cell.alignment = Alignment(
                horizontal="center",
                vertical="center"
            )

        for cell in summary[1]:
            cell.font = Font(name="Arial", size=14, bold=True)

        widths = [32, 16, 16, 15, 15, 18, 16, 18]
        for index, width in enumerate(widths, start=1):
            details.column_dimensions[
                details.cell(row=1, column=index).column_letter
            ].width = width

        summary.column_dimensions["A"].width = 32
        summary.column_dimensions["B"].width = 24

        details.freeze_panes = "A2"
        details.auto_filter.ref = details.dimensions

        # تنظیمات چاپ شیت خلاصه
        summary.print_area = "A1:B8"
        summary.page_setup.orientation = "portrait"
        summary.page_setup.paperSize = summary.PAPERSIZE_A4
        summary.page_setup.fitToWidth = 1
        summary.page_setup.fitToHeight = 1
        summary.sheet_properties.pageSetUpPr.fitToPage = True
        summary.page_margins.left = 0.3
        summary.page_margins.right = 0.3
        summary.page_margins.top = 0.6
        summary.page_margins.bottom = 0.6
        summary.oddHeader.center.text = "&Bگزارش سامانه ژتون غذا"
        summary.oddFooter.center.text = "صفحه &P از &N"
        summary.print_options.horizontalCentered = True

        # تنظیمات چاپ شیت جزئیات
        details.print_area = f"A1:H{details.max_row}"
        details.print_title_rows = "1:1"
        details.page_setup.orientation = "landscape"
        details.page_setup.paperSize = details.PAPERSIZE_A4
        details.page_setup.fitToWidth = 1
        details.page_setup.fitToHeight = 0
        details.sheet_properties.pageSetUpPr.fitToPage = True
        details.page_margins.left = 0.25
        details.page_margins.right = 0.25
        details.page_margins.top = 0.6
        details.page_margins.bottom = 0.6
        details.oddHeader.center.text = "&Bگزارش سامانه ژتون غذا"
        details.oddFooter.center.text = "صفحه &P از &N"
        details.print_options.horizontalCentered = True

        output = BytesIO()
        workbook.save(output)
        output.seek(0)

        return send_file(
            output,
            as_attachment=True,
            download_name="food-ticket-report.xlsx",
            mimetype="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        )

    except ValueError as error:
        return jsonify({
            "status": "error",
            "message": str(error)
        }), 400

    except Exception:
        main.logger.exception("Exporting ticket report to Excel failed")
        return jsonify({
            "status": "error",
            "message": "ساخت فایل Excel با خطا مواجه شد."
        }), 500


@main.route("/api/reports/tickets/pdf", methods=["GET"])
def export_ticket_report_pdf():
    try:
        start_value = request.args.get("start_date") or None
        end_value = request.args.get("end_date") or None
        event_value = request.args.get("event_id") or None
        meal_type = request.args.get("meal_type") or None

        start_date = parse_jalali_date(start_value) if start_value else None
        end_date = parse_jalali_date(end_value) if end_value else None

        if start_date and end_date and start_date > end_date:
            return jsonify({
                "status": "error",
                "message": "تاریخ شروع نباید بعد از تاریخ پایان باشد."
            }), 400

        if event_value:
            if not event_value.isdigit() or int(event_value) <= 0:
                return jsonify({
                    "status": "error",
                    "message": "شناسه مراسم معتبر نیست."
                }), 400
            event_value = int(event_value)

        if meal_type not in (None, "lunch", "dinner"):
            return jsonify({
                "status": "error",
                "message": "نوع وعده غذایی معتبر نیست."
            }), 400

        rows = get_ticket_report(
            start_date=start_date,
            end_date=end_date,
            event_id=event_value,
            meal_type=meal_type
        )

        def fa_number(value):
            return str(value).translate(str.maketrans(
                "0123456789",
                "۰۱۲۳۴۵۶۷۸۹"
            ))

        totals = {
            "tickets": fa_number(sum(int(r["total_tickets"]) for r in rows)),
            "valid": fa_number(sum(int(r["valid_tickets"]) for r in rows)),
            "cancelled": fa_number(sum(int(r["cancelled_tickets"]) for r in rows)),
            "persons": fa_number(sum(int(r["valid_persons"]) for r in rows)),
        }

        display_rows = []
        for row in rows:
            display_rows.append({
                "event_name": row["event_name"],
                "event_date": fa_number(
                    format_jalali_date(row["event_date"])
                ),
                "meal_name": (
                    "ناهار" if row["meal_type"] == "lunch" else "شام"
                ),
                "total_tickets": fa_number(row["total_tickets"]),
                "valid_tickets": fa_number(row["valid_tickets"]),
                "cancelled_tickets": fa_number(row["cancelled_tickets"]),
                "valid_persons": fa_number(row["valid_persons"]),
                "cancelled_persons": fa_number(row["cancelled_persons"]),
            })

        event_name = "همه مراسم‌ها"
        if event_value:
            event_name = (
                rows[0]["event_name"] if rows
                else f"مراسم شماره {fa_number(event_value)}"
            )

        meal_name = {
            None: "ناهار و شام",
            "lunch": "ناهار",
            "dinner": "شام",
        }[meal_type]

        filters = {
            "start_date": fa_number(start_value) if start_value else "همه",
            "end_date": fa_number(end_value) if end_value else "همه",
            "event": event_name,
            "meal": meal_name,
        }

        html = render_template(
            "report_pdf.html",
            rows=display_rows,
            totals=totals,
            filters=filters,
        )

        chrome = current_app.config["CHROME_BIN"]

        if not Path(chrome).is_file():
            raise FileNotFoundError("Google Chrome پیدا نشد.")

        with tempfile.TemporaryDirectory(prefix="food-ticket-pdf-") as temp_dir:
            temp_path = Path(temp_dir)
            html_path = temp_path / "report.html"
            pdf_path = temp_path / "report.pdf"
            profile_path = temp_path / "chrome-profile"

            html_path.write_text(html, encoding="utf-8")

            command = [
                chrome,
                "--headless",
                "--no-sandbox",
                "--disable-gpu",
                "--disable-dev-shm-usage",
                "--disable-background-networking",
                "--disable-extensions",
                "--no-first-run",
                "--no-pdf-header-footer",
                f"--user-data-dir={profile_path}",
                f"--print-to-pdf={pdf_path}",
                html_path.as_uri(),
            ]

            subprocess.run(
                command,
                check=True,
                capture_output=True,
                text=True,
                timeout=90,
            )

            if not pdf_path.is_file() or pdf_path.stat().st_size == 0:
                raise RuntimeError("فایل PDF ساخته نشد.")

            pdf_bytes = pdf_path.read_bytes()

        return send_file(
            BytesIO(pdf_bytes),
            as_attachment=True,
            download_name="food-ticket-report.pdf",
            mimetype="application/pdf"
        )

    except ValueError as error:
        return jsonify({
            "status": "error",
            "message": str(error)
        }), 400

    except Exception:
        current_app.logger.exception("Exporting ticket report to PDF failed")
        return jsonify({
            "status": "error",
            "message": "ساخت فایل PDF با خطا مواجه شد."
        }), 500
