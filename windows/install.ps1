<#
.SYNOPSIS
  Sets up Stash shortcuts on Windows: a keyboard shortcut that saves the
  clipboard, and "Stash" in Explorer's right-click "Send to" menu.

.DESCRIPTION
  Copies Stash.ps1 to %LOCALAPPDATA%\Stash, saves the Stash address and
  access key in %APPDATA%\Stash\config.json, checks they work, and creates:

    Start menu  "Save clipboard to Stash"  (keyboard shortcut, Ctrl+Alt+S by default)
    Send to     "Stash"

  Run it again to change the address, key or shortcut. -Uninstall removes it all.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File install.ps1
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File install.ps1 -Server http://localhost:4000 -Key abc123 -Hotkey "CTRL+SHIFT+V"
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File install.ps1 -Uninstall
#>
[CmdletBinding()]
param(
  [string]$Server,
  [string]$Key,
  [string]$Hotkey = 'CTRL+ALT+S',
  [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'

$InstallDir = Join-Path $env:LOCALAPPDATA 'Stash'
$ConfigDir = Join-Path $env:APPDATA 'Stash'
$ConfigPath = Join-Path $ConfigDir 'config.json'
$Script = Join-Path $InstallDir 'Stash.ps1'
$HotkeyLink = Join-Path ([Environment]::GetFolderPath('Programs')) 'Save clipboard to Stash.lnk'
$SendToLink = Join-Path ([Environment]::GetFolderPath('SendTo')) 'Stash.lnk'

if ($Uninstall) {
  foreach ($path in @($HotkeyLink, $SendToLink, $InstallDir, $ConfigDir)) {
    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force }
  }
  Write-Host 'Stash shortcuts removed.' -ForegroundColor Green
  return
}

# Earlier answers are the defaults
$previous = if (Test-Path $ConfigPath) { Get-Content -Raw $ConfigPath | ConvertFrom-Json } else { $null }

if (-not $Server) {
  $default = if ($previous.server) { $previous.server } else { 'http://localhost:4000' }
  $answer = Read-Host "Stash address [$default]"
  $Server = if ($answer.Trim()) { $answer.Trim() } else { $default }
}
if ($Server -notmatch '^https?://') { $Server = 'http://' + $Server }
$Server = $Server.TrimEnd('/')

if (-not $Key) {
  Write-Host 'Find the access key in Stash: click the QR-code icon at the top, then "Access key".'
  $prompt = if ($previous.key) { 'Access key [keep current]' } else { 'Access key' }
  $answer = Read-Host $prompt
  $Key = if ($answer.Trim()) { $answer.Trim() } else { $previous.key }
}
if (-not $Key) { throw 'An access key is needed.' }

# Check the address and key before saving them
Write-Host "Checking $Server ..."
try {
  $null = Invoke-RestMethod -Uri "$Server/api/ping" -Headers @{ Authorization = "Bearer $Key" } -TimeoutSec 10
  Write-Host 'Connected.' -ForegroundColor Green
} catch {
  $status = $_.Exception.Response.StatusCode.value__
  if ($status -eq 401) { throw "Stash didn't accept that access key." }
  Write-Warning "Couldn't reach Stash at $Server ($($_.Exception.Message)). Saving the settings anyway; start Stash and try the shortcut."
}

New-Item -ItemType Directory -Force -Path $InstallDir, $ConfigDir | Out-Null
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'Stash.ps1') -Destination $Script -Force
@{ server = $Server; key = $Key } | ConvertTo-Json | Set-Content -Path $ConfigPath -Encoding UTF8

$powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Script`""
$shell = New-Object -ComObject WScript.Shell

# Keyboard shortcuts only work on shortcuts in the Start menu or on the desktop
$link = $shell.CreateShortcut($HotkeyLink)
$link.TargetPath = $powershell
$link.Arguments = "$arguments -Clipboard"
$link.WindowStyle = 7
$link.Hotkey = $Hotkey
$link.Description = 'Save what is on the clipboard to Stash'
$link.IconLocation = "$env:SystemRoot\System32\imageres.dll,-5302"
$link.Save()

$link = $shell.CreateShortcut($SendToLink)
$link.TargetPath = $powershell
$link.Arguments = $arguments
$link.WindowStyle = 7
$link.Description = 'Save these files to Stash'
$link.IconLocation = "$env:SystemRoot\System32\imageres.dll,-5302"
$link.Save()

Write-Host ''
Write-Host 'Done.' -ForegroundColor Green
Write-Host "  $Hotkey            saves what's on the clipboard (text, links, files, screenshots)"
Write-Host '  Right-click files > Send to > Stash   saves those files'
Write-Host '  (Windows 11: Send to is under "Show more options".)'
