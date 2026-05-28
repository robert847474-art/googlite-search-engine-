$ErrorActionPreference = "Stop"

$paths = @(
    (Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs\GooglLite.lnk"),
    (Join-Path ([Environment]::GetFolderPath("Desktop")) "GooglLite.lnk")
)

$removed = @()
foreach ($path in $paths) {
    if (Test-Path -LiteralPath $path) {
        Remove-Item -LiteralPath $path -Force
        $removed += $path
    }
}

[pscustomobject]@{
    Uninstalled = $true
    RemovedShortcuts = $removed
} | ConvertTo-Json

