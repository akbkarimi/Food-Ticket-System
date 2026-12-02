# Linux Installation

This guide covers Debian, Ubuntu, Fedora, Arch Linux, and compatible distributions.

## 1. Requirements

- Python 3.11 or newer
- Docker Engine
- Docker Compose plugin
- Google Chrome or Chromium for PDF reports
- systemd
- Git (if installing from the repository)

## 2. Install system dependencies
### Debian / Ubuntu

```bash
sudo apt update
sudo apt install -y python3 python3-venv python3-pip git curl ca-certificates
```

Install Docker Engine and Docker Compose:
https://docs.docker.com/engine/install/

### Fedora

```bash
sudo dnf install -y python3 python3-pip git curl
```

Install Docker Engine and Docker Compose:
https://docs.docker.com/engine/install/fedora/

### Arch Linux

```bash
sudo pacman -Syu --needed python python-pip git docker docker-compose
sudo systemctl enable --now docker
```

Install Google Chrome or Chromium separately.

## 3. Obtain the project

Clone the repository or copy the project directory to the target computer. Replace the placeholder with the actual repository URL:

`git clone REPOSITORY_URL Food-Ticket-System`

`cd Food-Ticket-System`

## 4. Run the installer

Run as a regular user, not as root:

`chmod +x scripts/install.sh`

`./scripts/install.sh`

The installer creates a Python virtual environment, installs dependencies, prepares `.env` and generates secrets when needed. It also prepares the systemd service.

**Security warning:** Membership in the `docker` group grants privileges effectively equivalent to root. Approve this only if you accept the security implications.

If group membership changes, log out and sign in again before continuing.

## 5. Initialize the database

Start PostgreSQL:

`docker compose up -d postgres`

For a new, empty application database only, copy and import the schema:

```bash
docker compose cp db/schema.sql postgres:/tmp/food_ticket_schema.sql
docker compose exec postgres sh -c 'psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -f /tmp/food_ticket_schema.sql'
docker compose exec postgres rm -f /tmp/food_ticket_schema.sql
```

Complete database initialization before enabling the application service. Do not import this schema into an existing database without verifying it and taking a backup.

## 6. Enable automatic startup

After database initialization and configuration, enable the service:

`sudo systemctl enable --now food-ticket.service`

The application will start automatically on subsequent system boots.

## 7. Access the application

Default local address:

`http://127.0.0.1:5000`

The default configuration listens on localhost only. Configure `APP_HOST` and firewall rules deliberately if remote access is required.

## 8. Service management

Check status:

`sudo systemctl status food-ticket.service`

Follow logs:

`sudo journalctl -u food-ticket.service -f`

Restart:

`sudo systemctl restart food-ticket.service`

Stop:

`sudo systemctl stop food-ticket.service`

Disable automatic startup:

`sudo systemctl disable food-ticket.service`

## 9. Important notes

- Keep `.env` private and never commit it to Git.
- Back up the PostgreSQL database regularly.
- Do not delete the Docker volume `food_ticket_pgdata` when updating the application.
- PDF report generation requires Google Chrome or Chromium.
- Physical ticket printing is not yet integrated into the application.
- The application currently defaults to local-only access.
