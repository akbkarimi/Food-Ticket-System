# Database Backup and Restore

This guide explains how to back up and restore the Food Ticket System database.

## 1. Important precautions

- Back up the database regularly.
- Store backups outside the project directory.
- Protect backup files because they contain application data.
- Keep a separate secure copy of the `.env` file.
- Never commit database backups or `.env` to Git.
- Do not delete the Docker volume `food_ticket_pgdata` during normal updates.

## 2. Linux backup

Run the following commands from the project directory. Backups are stored outside the project directory.

```bash
set -Eeuo pipefail

BACKUP_DIR="$HOME/food-ticket-backups"
mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"

BACKUP_NAME="food_ticket_$(date +%Y%m%d_%H%M%S).dump"
TEMP_BACKUP="/tmp/food_ticket_backup.dump"

docker compose exec -T postgres sh -c 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc -f /tmp/food_ticket_backup.dump'
docker compose cp "postgres:$TEMP_BACKUP" "$BACKUP_DIR/$BACKUP_NAME"
docker compose exec -T postgres rm -f "$TEMP_BACKUP"
chmod 600 "$BACKUP_DIR/$BACKUP_NAME"

echo "Backup created: $BACKUP_DIR/$BACKUP_NAME"
```

## 3. Windows backup

Run PowerShell from the project directory. Backups are stored outside the project directory.

```powershell
$ErrorActionPreference = "Stop"

$BackupDir = Join-Path $env:USERPROFILE "food-ticket-backups"
New-Item -ItemType Directory -Force $BackupDir | Out-Null

$Backup = "food_ticket_$(Get-Date -Format yyyyMMdd_HHmmss).dump"
$TempBackup = "/tmp/food_ticket_backup.dump"

docker compose exec -T postgres sh -c 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc -f /tmp/food_ticket_backup.dump'
if ($LASTEXITCODE -ne 0) { throw "Database backup failed." }

docker compose cp "postgres:$TempBackup" (Join-Path $BackupDir $Backup)
if ($LASTEXITCODE -ne 0) { throw "Copying the backup failed." }

docker compose exec -T postgres rm -f $TempBackup
if ($LASTEXITCODE -ne 0) { throw "Removing the temporary backup failed." }

Write-Host "Backup created: $(Join-Path $BackupDir $Backup)"
```

## 4. Linux database restore

**Warning:** Restoring a backup replaces data in the target database. Stop the application and verify the target database before proceeding. Make a separate backup of the current database first.

Set the actual backup filename and restore:

```bash
set -Eeuo pipefail

BACKUP_FILE="food_ticket_backup.dump"
BACKUP_PATH="$HOME/food-ticket-backups/$BACKUP_FILE"
TEMP_RESTORE="/tmp/food_ticket_restore.dump"

if [[ ! -f "$BACKUP_PATH" ]]; then
    echo "Backup file not found: $BACKUP_PATH" >&2
    exit 1
fi

docker compose cp "$BACKUP_PATH" "postgres:$TEMP_RESTORE"
docker compose exec -T postgres sh -c 'pg_restore --exit-on-error -U "$POSTGRES_USER" -d "$POSTGRES_DB" --clean --if-exists /tmp/food_ticket_restore.dump'
docker compose exec -T postgres rm -f "$TEMP_RESTORE"
```

Replace `food_ticket_backup.dump` with the actual backup filename. Restore only after verifying the backup and target database.

## 5. Windows database restore

**Warning:** Restoring a backup replaces data in the target database. Stop the application and verify the target database before proceeding. Make a separate backup of the current database first.

Set the actual backup filename and restore:

```powershell
$ErrorActionPreference = "Stop"

$BackupFile = "food_ticket_backup.dump"
$BackupDir = Join-Path $env:USERPROFILE "food-ticket-backups"
$BackupPath = Join-Path $BackupDir $BackupFile
$TempRestore = "/tmp/food_ticket_restore.dump"

if (-not (Test-Path -LiteralPath $BackupPath -PathType Leaf)) {
    throw "Backup file not found: $BackupPath"
}

docker compose cp $BackupPath "postgres:$TempRestore"
if ($LASTEXITCODE -ne 0) { throw "Copying the backup failed." }

docker compose exec -T postgres sh -c 'pg_restore --exit-on-error -U "$POSTGRES_USER" -d "$POSTGRES_DB" --clean --if-exists /tmp/food_ticket_restore.dump'
if ($LASTEXITCODE -ne 0) { throw "Database restore failed." }

docker compose exec -T postgres rm -f $TempRestore
if ($LASTEXITCODE -ne 0) { throw "Removing the temporary restore file failed." }
```

Replace `food_ticket_backup.dump` with the actual backup filename. Restore only after verifying the backup and target database.

## 6. Verify a backup before restoring

Before restoring, inspect the backup archive. If inspection fails, do not restore that backup.

Linux:

```bash
set -Eeuo pipefail

BACKUP_FILE="food_ticket_backup.dump"
BACKUP_PATH="$HOME/food-ticket-backups/$BACKUP_FILE"
TEMP_CHECK="/tmp/food_ticket_check.dump"

if [[ ! -f "$BACKUP_PATH" ]]; then
    echo "Backup file not found: $BACKUP_PATH" >&2
    exit 1
fi

docker compose cp "$BACKUP_PATH" "postgres:$TEMP_CHECK"
docker compose exec -T postgres pg_restore --list "$TEMP_CHECK"
docker compose exec -T postgres rm -f "$TEMP_CHECK"
```

Windows PowerShell:

```powershell
$ErrorActionPreference = "Stop"

$BackupFile = "food_ticket_backup.dump"
$BackupDir = Join-Path $env:USERPROFILE "food-ticket-backups"
$BackupPath = Join-Path $BackupDir $BackupFile
$TempCheck = "/tmp/food_ticket_check.dump"

if (-not (Test-Path -LiteralPath $BackupPath -PathType Leaf)) {
    throw "Backup file not found: $BackupPath"
}

docker compose cp $BackupPath "postgres:$TempCheck"
if ($LASTEXITCODE -ne 0) { throw "Copying the backup failed." }

docker compose exec -T postgres pg_restore --list $TempCheck
if ($LASTEXITCODE -ne 0) { throw "Backup archive inspection failed. Do not restore this backup." }

docker compose exec -T postgres rm -f $TempCheck
if ($LASTEXITCODE -ne 0) { throw "Removing the temporary inspection file failed." }
```

Replace `food_ticket_backup.dump` with the actual backup filename.

## 7. Security and retention

- Store backups on a separate disk or secure remote storage.
- Restrict access to backup files; they may contain personal and operational data.
- Keep multiple backup generations instead of overwriting the only backup.
- Periodically test restoration using a separate test database.
- Protect `.env` separately because it contains database credentials and application secrets.
- Never upload backups to public repositories or commit them to Git.
