$ErrorActionPreference = "Stop"

$ProjectDir = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
Set-Location $ProjectDir

function Stop-Install([string]$Message) {
    throw "Installation failed: $Message"
}

if ([Environment]::OSVersion.Platform -ne "Win32NT") {
    Stop-Install "Windows is required."
}

Write-Host "Checking Python..."
$PythonCommand = Get-Command python -ErrorAction SilentlyContinue
if ($null -eq $PythonCommand) {
    Stop-Install "Python 3.11 or newer is required. Add Python to PATH."
}
$Python = $PythonCommand.Source

& $Python -c "import sys; raise SystemExit(0 if sys.version_info >= (3,11) else 1)"
if ($LASTEXITCODE -ne 0) {
    Stop-Install "Python 3.11 or newer is required."
}

Write-Host "Checking Docker Desktop..."
if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    Stop-Install "Install Docker Desktop and retry."
}

docker compose version | Out-Null
if ($LASTEXITCODE -ne 0) {
    Stop-Install "Docker Compose is unavailable."
}

docker info | Out-Null
if ($LASTEXITCODE -ne 0) {
    Stop-Install "Start Docker Desktop and retry."
}

Write-Host "Finding Google Chrome..."
$ChromeCandidates = @(
    (Join-Path $env:ProgramFiles "Google\Chrome\Application\chrome.exe"),
    (Join-Path ${env:ProgramFiles(x86)} "Google\Chrome\Application\chrome.exe"),
    (Join-Path $env:LOCALAPPDATA "Google\Chrome\Application\chrome.exe")
)

$ChromePath = $ChromeCandidates |
    Where-Object { $_ -and (Test-Path $_) } |
    Select-Object -First 1

if (-not $ChromePath) {
    Stop-Install "Google Chrome is required for PDF reports."
}

Write-Host "PDF browser: $ChromePath"

Write-Host "Creating Python environment..."
$VenvPython = Join-Path $ProjectDir ".venv\Scripts\python.exe"

if (-not (Test-Path $VenvPython)) {
    & $Python -m venv .venv
    if ($LASTEXITCODE -ne 0) {
        Stop-Install "Could not create virtual environment."
    }
}

& $VenvPython -m pip install --upgrade pip
if ($LASTEXITCODE -ne 0) {
    Stop-Install "Could not upgrade pip."
}

& $VenvPython -m pip install -r requirements.txt
if ($LASTEXITCODE -ne 0) {
    Stop-Install "Could not install Python requirements."
}

Write-Host "Preparing .env..."
$EnvFile = Join-Path $ProjectDir ".env"

if (-not (Test-Path $EnvFile)) {
    Copy-Item (Join-Path $ProjectDir ".env.example") $EnvFile
}

$Lines = @(Get-Content -LiteralPath $EnvFile)

function New-SecureHex([int]$ByteCount) {
    $Bytes = New-Object byte[] $ByteCount
    $Generator = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $Generator.GetBytes($Bytes)
    }
    finally {
        $Generator.Dispose()
    }
    return ([BitConverter]::ToString($Bytes)).Replace("-", "")
}

$Values = @{
    "SECRET_KEY" = New-SecureHex 48
    "DB_PASSWORD" = New-SecureHex 32
    "CHROME_BIN" = $ChromePath
}

$Result = [System.Collections.Generic.List[string]]::new()
$Seen = @{}

foreach ($Line in $Lines) {
    if ($Line -match '^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=') {
        $Key = $Matches[1]

        if ($Values.ContainsKey($Key)) {
            if ($Seen.ContainsKey($Key)) {
                continue
            }

            $Seen[$Key] = $true
            $CurrentValue = ($Line -split '=', 2)[1]

            if ($Key -eq "CHROME_BIN" -or
                [string]::IsNullOrWhiteSpace($CurrentValue) -or
                $CurrentValue -match '^replace-with-') {
                $Result.Add("$Key=$($Values[$Key])")
            }
            else {
                $Result.Add($Line)
            }

            continue
        }
    }

    $Result.Add($Line)
}

foreach ($Key in $Values.Keys) {
    if (-not $Seen.ContainsKey($Key)) {
        $Result.Add("$Key=$($Values[$Key])")
    }
}

$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllLines($EnvFile, $Result, $Utf8NoBom)

Write-Host "Registering automatic startup task..."

$TaskName = "Food Ticket System"
$PowerShellCommand = Get-Command powershell.exe -ErrorAction SilentlyContinue
if (-not $PowerShellCommand) {
    Stop-Install "Windows PowerShell 5.1 was not found."
}

$StartScript = Join-Path $ProjectDir "scripts\start.ps1"
if (-not (Test-Path -LiteralPath $StartScript -PathType Leaf)) {
    Stop-Install "Startup script not found: $StartScript"
}

if (-not (Get-Command Register-ScheduledTask -ErrorAction SilentlyContinue)) {
    Stop-Install "Task Scheduler PowerShell module is unavailable."
}

$PowerShellExe = $PowerShellCommand.Source
$UserId = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name

try {
    $Action = New-ScheduledTaskAction `
        -Execute $PowerShellExe `
        -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$StartScript`""

    $Trigger = New-ScheduledTaskTrigger -AtLogOn -User $UserId

    $Principal = New-ScheduledTaskPrincipal `
        -UserId $UserId `
        -LogonType Interactive `
        -RunLevel Limited

    $Settings = New-ScheduledTaskSettingsSet `
        -StartWhenAvailable `
        -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries

    $Task = New-ScheduledTask `
        -Action $Action `
        -Trigger $Trigger `
        -Principal $Principal `
        -Settings $Settings

    Register-ScheduledTask -TaskName $TaskName -InputObject $Task -Force -ErrorAction Stop |
        Out-Null
}
catch {
    Stop-Install "Could not register the startup task. $($_.Exception.Message)"
}

Write-Host ""
Write-Host "Installation preparation completed."
Write-Host "The startup task has been registered but NOT started now."
Write-Host "Enable 'Start Docker Desktop when you sign in' in Docker Desktop settings."
Write-Host "Food Ticket System will start after you sign in to Windows."
