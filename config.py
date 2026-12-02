import os
from pathlib import Path
from dotenv import load_dotenv

BASE_DIR = Path(__file__).resolve().parent

load_dotenv(BASE_DIR / ".env")


class Config:
    SECRET_KEY = os.getenv("SECRET_KEY", "change-this-before-production")

    DB_HOST = os.getenv("DB_HOST", "127.0.0.1")
    DB_PORT = int(os.getenv("DB_PORT", "5432"))
    DB_NAME = os.getenv("DB_NAME", "food_ticket")
    DB_USER = os.getenv("DB_USER", "attendance_admin")
    DB_PASSWORD = os.getenv("DB_PASSWORD", "")

    APP_HOST = os.getenv("APP_HOST", "127.0.0.1")
    APP_PORT = int(os.getenv("APP_PORT", "5000"))

    TIMEZONE = os.getenv("TIMEZONE", "Asia/Tehran")
    CHROME_BIN = os.getenv("CHROME_BIN", "/usr/bin/google-chrome")
    PRINTER_NAME = os.getenv("PRINTER_NAME", "SRP-330II-Bixolon-Test")
