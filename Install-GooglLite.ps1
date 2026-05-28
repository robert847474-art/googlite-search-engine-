param(
    [switch]$NoDesktopShortcut
)

$ErrorActionPreference = "Stop"

$appDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$launcher = Join-Path $appDir "GooglLite.cmd"

if (-not (Test-Path -LiteralPath $launcher)) {
    throw "GooglLite launcher was not found at $launcher"
}

function New-AppShortcut {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Target
    )

    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut($Path)
    $shortcut.TargetPath = $Target
    $shortcut.WorkingDirectory = Split-Path -Parent $Target
    $shortcut.Description = "GooglLite search with AI answers"
    $shortcut.IconLocation = "$env:SystemRoot\System32\shell32.dll,14"
    $shortcut.Save()
}

$startMenuDir = Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs"
$startMenuShortcut = Join-Path $startMenuDir "GooglLite.lnk"
New-AppShortcut -Path $startMenuShortcut -Target $launcher

$desktopShortcut = $null
if (-not $NoDesktopShortcut) {
    $desktop = [Environment]::GetFolderPath("Desktop")
    $desktopShortcut = Join-Path $desktop "GooglLite.lnk"
    New-AppShortcut -Path $desktopShortcut -Target $launcher
}

[pscustomobject]@{
    Installed = $true
    App = $launcher
    StartMenuShortcut = $startMenuShortcut
    DesktopShortcut = $desktopShortcut
} | ConvertTo-Json

