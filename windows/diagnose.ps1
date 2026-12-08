[CmdletBinding()]
param(
    [string]$AppDir = $PSScriptRoot,
    [string]$OutputDir = [Environment]::GetFolderPath('Desktop')
)

$ErrorActionPreference = 'SilentlyContinue'
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$work = Join-Path $env:TEMP ("VoxStone-Diag-" + $stamp)
New-Item -ItemType Directory -Path $work -Force | Out-Null
$summary = Join-Path $work 'summary.txt'

function Add-Line {
    param([string]$Text)
    Add-Content -Path $summary -Value $Text -Encoding UTF8
}

Add-Line "VoxStone diagnostics - $stamp"
Add-Line ("PowerShell: " + $PSVersionTable.PSVersion + " " + $PSVersionTable.PSEdition)
Add-Line ("OS: " + [Environment]::OSVersion.VersionString)
Add-Line ("Arch: " + $env:PROCESSOR_ARCHITECTURE)
Add-Line ("AppDir: " + $AppDir)
Add-Line ""

$exe = Join-Path $AppDir 'VoxStone.App.exe'
if (-not (Test-Path $exe)) {
    $found = Get-ChildItem -Path (Split-Path $PSScriptRoot -Parent) -Filter 'VoxStone.App.exe' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -ne $found) {
        $exe = $found.FullName
        $AppDir = $found.DirectoryName
    }
}

Add-Line ("Exe: " + $exe)
if (Test-Path $exe) {
    $vi = (Get-Item $exe).VersionInfo
    Add-Line ("Version: " + $vi.FileVersion + " / " + $vi.ProductVersion)
}
Add-Line ""

Add-Line "Processes:"
$procs = Get-Process -Name 'VoxStone*' -ErrorAction SilentlyContinue
if ($procs) {
    foreach ($p in $procs) {
        Add-Line ("  " + $p.ProcessName + " pid=" + $p.Id + " mem=" + [math]::Round($p.WorkingSet64 / 1MB, 1) + "MB")
    }
}
else {
    Add-Line "  (not running)"
}

Add-Line ""
Add-Line "AppDir files (first 200):"
Get-ChildItem -Path $AppDir -File -ErrorAction SilentlyContinue |
    Sort-Object Name |
    Select-Object -First 200 |
    ForEach-Object { Add-Line ("  " + $_.Name + " " + $_.Length) }

Add-Line ""
Add-Line ("XAML resources.pri: " + $(if (Test-Path (Join-Path $AppDir 'resources.pri')) { 'present' } else { 'MISSING' }))
Add-Line "Whisper native files:"
Get-ChildItem -Path $AppDir -Recurse -File -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -match '^(whisper|ggml|libwhisper).*\.(dll|so|dylib)$' } |
    ForEach-Object { Add-Line ("  " + $_.FullName.Substring($AppDir.Length)) }

$appData = Join-Path $env:APPDATA 'VoxStone'
$settings = Join-Path $appData 'settings.json'
Add-Line ""
Add-Line ("Settings: " + $settings)
if (Test-Path $settings) {
    Copy-Item $settings $work -Force
}

$models = Join-Path $env:LOCALAPPDATA 'VoxStone\models'
Add-Line ("Models: " + $models)
if (Test-Path $models) {
    Get-ChildItem -Path $models -File -ErrorAction SilentlyContinue | ForEach-Object {
        $hash = ''
        if ($_.Length -lt 500MB) {
            $hash = (Get-FileHash -Path $_.FullName -Algorithm SHA256 -ErrorAction SilentlyContinue).Hash
        }
        Add-Line ("  " + $_.Name + " " + $_.Length + " sha256=" + $hash)
    }
}

$logs = Join-Path $appData 'logs'
Add-Line ("Logs: " + $logs)
if (Test-Path $logs) {
    Get-ChildItem -Path $logs -Filter 'app-*.log' -File |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 3 |
        ForEach-Object { Copy-Item $_.FullName $work -Force }
}

Add-Line ""
Add-Line "Startup registry:"
$run = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -ErrorAction SilentlyContinue
if ($run) {
    Add-Line ("  VoxStone=" + $run.VoxStone)
}
else {
    Add-Line "  (key not found)"
}

Add-Line ""
Add-Line "Audio devices:"
Get-CimInstance -ClassName Win32_SoundDevice -ErrorAction SilentlyContinue |
    ForEach-Object { Add-Line ("  " + $_.Name + " status=" + $_.Status) }

Add-Line ""
Add-Line "Recent application errors (last 2 days):"
try {
    $events = Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = (Get-Date).AddDays(-2) } -MaxEvents 300 -ErrorAction Stop
    $matched = $events | Where-Object { $_.Message -match 'VoxStone|Whisper|H.NotifyIcon' } | Select-Object -First 20
    if ($matched) {
        foreach ($e in $matched) {
            Add-Line ("  " + $e.TimeCreated + " id=" + $e.Id + " " + $e.LevelDisplayName)
            Add-Line ("    " + ($e.Message -replace "`r?`n", " "))
        }
    }
    else {
        Add-Line "  (none)"
    }
}
catch {
    Add-Line ("  (unavailable: " + $_.Exception.Message + ")")
}

if (-not (Test-Path $OutputDir)) {
    $OutputDir = $env:TEMP
}

$zip = Join-Path $OutputDir ("VoxStone-Diag-" + $stamp + ".zip")
Compress-Archive -Path (Join-Path $work '*') -DestinationPath $zip -Force
Remove-Item $work -Recurse -Force

Write-Host ""
Write-Host "Diagnostics saved to:"
Write-Host ("  " + $zip)
Write-Host "Please send this zip file together with a description of the problem."
