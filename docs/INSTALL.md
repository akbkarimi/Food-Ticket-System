# Food Ticket System - Installation Guide

This document is the main installation guide.

## Supported platforms

- Debian and Ubuntu
- Fedora and compatible distributions
- Arch Linux and compatible distributions
- Windows 10 and Windows 11 (64-bit)

## Choose your installation guide

- Linux: [Linux Installation](INSTALL-LINUX.md)
- Windows: [Windows Installation](INSTALL-WINDOWS.md)

## Application requirements

- Python 3.11 or newer
- PostgreSQL 18 (provided through Docker Compose)
- Docker Engine and Docker Compose on Linux
- Docker Desktop with WSL 2 on Windows
- Google Chrome or Chromium for PDF report generation

## Important

- Configure the environment variables in `.env` before deployment.
- Keep database credentials and secret keys private.
- Initialize the database schema only on a new, empty application database.
- Back up the database before upgrades or schema changes.
- Physical ticket printing is not yet integrated into the application.
- Automatic startup: Linux uses systemd; Windows starts the application after the configured user signs in.
