# Windows Installation

This guide covers Windows 10 and Windows 11.

## 1. Requirements

- Windows 10 or Windows 11 (64-bit)
- Python 3.11 or newer
- Docker Desktop with the WSL 2 backend
- Google Chrome for PDF reports
- PowerShell 5.1 or newer
- Git (if installing from the repository)

## 2. Install prerequisites

### Python

Download and install Python:
https://www.python.org/downloads/windows/

During installation, enable the option to add Python to PATH.

### Docker Desktop

Download and install Docker Desktop:
https://www.docker.com/products/docker-desktop/

Use the WSL 2 backend and complete the initial Docker Desktop setup.

### Google Chrome

Install Google Chrome:
https://www.google.com/chrome/

### Git

Install Git for Windows if you plan to clone the repository:
https://git-scm.com/download/win


## 3. Obtain the project

Clone the repository or copy the project directory to the Windows computer.

Open PowerShell and run:

`git clone REPOSITORY_URL Food-Ticket-System`

`cd Food-Ticket-System`

Replace `REPOSITORY_URL` with the actual repository URL.

## 4. Run the installer

Open PowerShell in the project directory.

If Windows blocks local script execution, allow script execution for this process only:

`Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass`

Run the installer:

`.\scripts\install.ps1`

The installer creates a Python virtual environment, installs dependencies, prepares `.env`, generates secrets when needed, and registers an automatic startup task.

Do not run the installer as Administrator unless a specific system operation requires it.

## 5. Initialize the database

Make sure Docker Desktop is running.

Start the PostgreSQL container:

`docker compose up -d postgres`

Wait until PostgreSQL is ready:

`docker compose exec postgres pg_isready -U attendance_admin -d food_ticket`

For a new, empty application database only, copy and import the initial schema:

```powershell
docker compose cp .\db\schema.sql postgres:/tmp/food_ticket_schema.sql
docker compose exec postgres sh -c 'psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -f /tmp/food_ticket_schema.sql'
docker compose exec postgres rm -f /tmp/food_ticket_schema.sql
```

Do not import this schema into an existing database. Back up any existing database before performing database changes.

## 6. Automatic startup

In Docker Desktop settings, enable:

**Start Docker Desktop when you sign in to your computer.**

The installer registers a Windows Task Scheduler task named `Food Ticket System`. The application starts automatically when the configured Windows user signs in.

The application does not start before Windows user sign-in. Docker Desktop must be running for the application and database to start.

## 7. Access the application

Open this address in a browser on the Windows computer:

`http://127.0.0.1:5000`

The default configuration listens on localhost only. Remote access requires deliberate changes to `APP_HOST` and Windows Firewall rules.


## 8. Manage automatic startup

Open Task Scheduler and find the task:

`Food Ticket System`

To start the application manually, run:

`.\scripts\start.ps1`

To stop the application, close the PowerShell window running it. The PostgreSQL container remains available.

To stop PostgreSQL:

`docker compose stop postgres`

To prevent automatic application startup, disable or delete the `Food Ticket System` task in Task Scheduler.

## 9. Important notes

- Keep `.env` private and never commit it to Git.
- Back up the PostgreSQL database regularly.
- Do not delete the Docker volume `food_ticket_pgdata` when updating the application.
- Google Chrome is required for PDF report generation.
- Physical ticket printing is not yet integrated into the application.
- The application listens on localhost by default.
- Docker Desktop must be running for the application to connect to PostgreSQL.
- Automatic startup occurs after the configured Windows user signs in.
