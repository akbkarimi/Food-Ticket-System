# Troubleshooting

This guide covers common installation and runtime problems.

## 1. General checks

Before troubleshooting:

- Confirm that Docker Engine or Docker Desktop is running.
- Confirm that the project `.env` file exists and is configured.
- Run commands from the project directory.
- Check that the required Python virtual environment exists.
- Review the application and Docker logs before changing configuration.

## 2. Docker problems

### Docker command not found

Install Docker Engine on Linux or Docker Desktop on Windows, then open a new terminal.

### Docker daemon is unavailable

On Linux, check the Docker service:

`sudo systemctl status docker`

On Windows, start Docker Desktop and wait until its engine is ready.

### Docker Compose is unavailable

Check the installed Compose plugin:

`docker compose version`

Install or update Docker Compose if the command is unavailable.

## 3. PostgreSQL problems

### Database connection refused

Check whether the PostgreSQL container is running:

```bash
docker compose ps
docker compose logs postgres
```

If the container is stopped, check that the PostgreSQL host port configured by `DB_PORT` in `.env` is not already in use by another service. Resolve any port conflict before starting the container.

Then start PostgreSQL:

```bash
docker compose up -d postgres
```

### Database credentials are incorrect

Check the following settings in `.env`:

- `DB_HOST`
- `DB_PORT`
- `DB_NAME`
- `DB_USER`
- `DB_PASSWORD`

These values must match the PostgreSQL Compose configuration. Restart the application after changing `.env`.

### Database is not ready

Check PostgreSQL readiness:

```bash
docker compose exec postgres sh -c 'pg_isready -U "$POSTGRES_USER" -d "$POSTGRES_DB"'
```

Wait for the database health check to pass before starting the application.
## 4. Application problems

### Application does not start

Check that the Python virtual environment and dependencies are installed.

Linux:

```bash
.venv/bin/python -m pip check
```

Windows PowerShell:

```powershell
.\.venv\Scripts\python.exe -m pip check
```

Check the application configuration in `.env`, then inspect the terminal output for Python errors.

### Port 5000 is already in use

Check whether another process is using port 5000. Stop the conflicting application or configure a different `APP_PORT` in `.env`.

### Application cannot connect to PostgreSQL

Confirm that PostgreSQL is healthy before starting Flask. Check the database credentials and connection settings in `.env`.

## 5. PDF report problems

### Chrome or Chromium not found

Check the `CHROME_BIN` setting in `.env`. It must point to an installed Chrome or Chromium executable.

### PDF generation fails

- Confirm that Chrome or Chromium is installed.
- Confirm that the configured executable path exists.
- Check the application terminal output for browser or rendering errors.
- Restart the application after changing `.env`.
## 6. Automatic startup problems

### Linux systemd service does not start

Check the service status:

```bash
sudo systemctl status food-ticket.service
```

Inspect the service logs:

```bash
sudo journalctl -u food-ticket.service -n 100 --no-pager
```

Check that the service user has permission to access Docker. Membership in the `docker` group grants privileges effectively equivalent to root.

### Windows startup task does not run

- Open Task Scheduler.
- Find the `Food Ticket System` task.
- Check its Last Run Result and task history.
- Confirm that Docker Desktop starts when the user signs in.
- Confirm that the task is registered for the intended Windows user.

### Application starts but database is unavailable

Wait for Docker Desktop or Docker Engine to become ready. Check PostgreSQL container status and logs before restarting the application.

## 7. Getting further help

When reporting a problem, include:

- Operating system and version.
- Python version.
- Docker and Docker Compose versions.
- Relevant application error messages.
- Relevant PostgreSQL or systemd logs.

Never share passwords, secret keys, `.env` contents, or unredacted database backups.
