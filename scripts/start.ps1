$ErrorActionPreference = "Stop"

$ProjectDir = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
Set-Location $ProjectDir

$Python = Join-Path $ProjectDir ".venv\Scripts\python.exe"

if (-not (Test-Path $Python)) {
    throw "Python virtual environment not found. Run scripts/install.ps1 first."
}

if (-not (Test-Path ".env")) {
    throw ".env file not found. Configure it first."
}

if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    throw "Docker Desktop is not installed."
}

Write-Host "Waiting for Docker Desktop..."
$DockerReady = $false

for ($Attempt = 1; $Attempt -le 60; $Attempt++) {
    docker info *> $null

    if ($LASTEXITCODE -eq 0) {
        $DockerReady = $true
        break
    }

    Start-Sleep -Seconds 2
}

if (-not $DockerReady) {
    throw "Docker Desktop did not become ready within 120 seconds."
}

docker compose up -d postgres
if ($LASTEXITCODE -ne 0) {
    throw "Docker Compose failed to start PostgreSQL."
}

Write-Host "Waiting for PostgreSQL..."
$DatabaseReady = $false

for ($Attempt = 1; $Attempt -le 60; $Attempt++) {
    & $Python -c "from database import test_connection; test_connection()" 2>$null

    if ($LASTEXITCODE -eq 0) {
        $DatabaseReady = $true
        break
    }

    Start-Sleep -Seconds 2
}

if (-not $DatabaseReady) {
    throw "PostgreSQL did not become ready within 120 seconds."
}

Write-Host "Starting Food Ticket System..."
& $Python run.py
exit $LASTEXITCODE
