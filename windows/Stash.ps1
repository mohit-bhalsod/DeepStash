<#
.SYNOPSIS
  Sends files, or whatever is on the clipboard, to Stash.

.DESCRIPTION
  Installed by install.ps1, which wires it to a keyboard shortcut
  (-Clipboard) and to Explorer's "Send to" menu (file paths). Reads the Stash
  address and access key from %APPDATA%\Stash\config.json.

  Clipboard: copied files are uploaded, an image (e.g. a screenshot) is
  uploaded as a PNG, text is saved as a link when it is one, otherwise as a
  note.

.EXAMPLE
  Stash.ps1 -Clipboard
.EXAMPLE
  Stash.ps1 C:\Users\me\Downloads\report.pdf D:\photo.jpg
#>
[CmdletBinding()]
param(
  [switch]$Clipboard,
  [Parameter(ValueFromRemainingArguments = $true)]
  [string[]]$Paths
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Net.Http
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$ConfigPath = Join-Path $env:APPDATA 'Stash\config.json'

# A Windows notification. Falls back to a tray balloon where toasts aren't available.
function Show-Note([string]$Title, [string]$Message, [switch]$IsError) {
  try {
    $null = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
    $null = [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime]
    $escape = { param($s) [System.Security.SecurityElement]::Escape($s) }
    $xml = New-Object Windows.Data.Xml.Dom.XmlDocument
    $xml.LoadXml("<toast><visual><binding template=`"ToastGeneric`"><text>$(& $escape $Title)</text><text>$(& $escape $Message)</text></binding></visual></toast>")
    $appId = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
    [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($appId).Show(
      [Windows.UI.Notifications.ToastNotification]::new($xml))
  } catch {
    $icon = New-Object System.Windows.Forms.NotifyIcon
    $icon.Icon = if ($IsError) { [System.Drawing.SystemIcons]::Error } else { [System.Drawing.SystemIcons]::Information }
    $icon.Visible = $true
    $tip = if ($IsError) { [System.Windows.Forms.ToolTipIcon]::Error } else { [System.Windows.Forms.ToolTipIcon]::Info }
    $icon.ShowBalloonTip(4000, $Title, $Message, $tip)
    Start-Sleep -Seconds 5
    $icon.Dispose()
  }
}

function Get-Config {
  if (-not (Test-Path $ConfigPath)) {
    throw "Stash isn't set up on this PC yet. Run install.ps1 from the Stash 'windows' folder."
  }
  $config = Get-Content -Raw -Path $ConfigPath | ConvertFrom-Json
  if (-not $config.key) { throw "No access key in $ConfigPath. Run install.ps1 again." }
  if (-not $config.server) { $config | Add-Member -NotePropertyName server -NotePropertyValue 'http://localhost:4000' -Force }
  $config
}

function New-StashClient($Config) {
  $client = New-Object System.Net.Http.HttpClient
  $client.Timeout = [TimeSpan]::FromMinutes(30)
  $client.BaseAddress = [Uri]($Config.server.TrimEnd('/') + '/')
  $client.DefaultRequestHeaders.Authorization =
    New-Object System.Net.Http.Headers.AuthenticationHeaderValue('Bearer', $Config.key)
  $client.DefaultRequestHeaders.Accept.Add(
    (New-Object System.Net.Http.Headers.MediaTypeWithQualityHeaderValue('application/json')))
  $client
}

# Returns @{ Ok; Duplicate; Title; Error }
function Read-StashResponse($Response) {
  $body = $Response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
  $data = $null
  try { $data = $body | ConvertFrom-Json } catch { }
  $status = [int]$Response.StatusCode

  if ($Response.IsSuccessStatusCode -and $data.item) {
    $title = if ($data.item.title) { $data.item.title } else { $data.item.url }
    return @{ Ok = $true; Duplicate = [bool]$data.duplicate; Title = $title }
  }
  if ($status -eq 401) { return @{ Ok = $false; Error = "Stash didn't accept the access key. Run install.ps1 again with the current key." } }
  $message = if ($data.error) { $data.error } else { "Stash answered $status." }
  @{ Ok = $false; Error = $message }
}

function Send-Text($Client, [string]$Text) {
  $json = @{ text = $Text } | ConvertTo-Json -Compress
  $content = New-Object System.Net.Http.StringContent($json, [System.Text.Encoding]::UTF8, 'application/json')
  Read-StashResponse ($Client.PostAsync('api/items', $content).GetAwaiter().GetResult())
}

function Send-File($Client, [string]$Path) {
  $name = [System.IO.Path]::GetFileName($Path)
  $stream = [System.IO.File]::OpenRead($Path)
  try {
    $file = New-Object System.Net.Http.StreamContent($stream)
    $file.Headers.ContentType = New-Object System.Net.Http.Headers.MediaTypeHeaderValue('application/octet-stream')
    $disposition = New-Object System.Net.Http.Headers.ContentDispositionHeaderValue('form-data')
    $disposition.Name = '"file"'
    # Plain ASCII names go in filename; anything else as RFC 5987 filename*
    if ($name -match '^[\x20-\x7E]+$' -and $name -notmatch '"') {
      $disposition.FileName = '"' + $name + '"'
    } else {
      $disposition.FileNameStar = $name
    }
    $file.Headers.ContentDisposition = $disposition

    $form = New-Object System.Net.Http.MultipartFormDataContent
    $form.Add($file)
    Read-StashResponse ($Client.PostAsync('api/items', $form).GetAwaiter().GetResult())
  } finally {
    $stream.Dispose()
  }
}

# What to send: @( @{ Kind = 'file' | 'text'; Value; Label; Temp } )
function Get-ClipboardItems {
  $files = [System.Windows.Forms.Clipboard]::GetFileDropList()
  if ($files.Count -gt 0) {
    return @($files | ForEach-Object { @{ Kind = 'file'; Value = $_; Label = [IO.Path]::GetFileName($_) } })
  }

  if ([System.Windows.Forms.Clipboard]::ContainsImage()) {
    $image = [System.Windows.Forms.Clipboard]::GetImage()
    $dir = Join-Path ([IO.Path]::GetTempPath()) ('stash-' + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $dir | Out-Null
    $path = Join-Path $dir ('Clipboard ' + (Get-Date -Format 'yyyy-MM-dd HHmmss') + '.png')
    $image.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
    $image.Dispose()
    return @(@{ Kind = 'file'; Value = $path; Label = 'Clipboard image'; Temp = $dir })
  }

  if ([System.Windows.Forms.Clipboard]::ContainsText()) {
    $text = [System.Windows.Forms.Clipboard]::GetText()
    if ($text.Trim()) { return @(@{ Kind = 'text'; Value = $text; Label = 'Clipboard text' }) }
  }

  @()
}

try {
  $config = Get-Config

  $items = if ($Clipboard) {
    Get-ClipboardItems
  } else {
    @($Paths | Where-Object { $_ } | ForEach-Object {
      if (Test-Path -LiteralPath $_ -PathType Container) {
        # Folders: every file inside
        Get-ChildItem -LiteralPath $_ -File -Recurse | ForEach-Object { @{ Kind = 'file'; Value = $_.FullName; Label = $_.Name } }
      } elseif (Test-Path -LiteralPath $_ -PathType Leaf) {
        @{ Kind = 'file'; Value = (Resolve-Path -LiteralPath $_).ProviderPath; Label = [IO.Path]::GetFileName($_) }
      }
    })
  }

  if ($items.Count -eq 0) {
    $what = if ($Clipboard) { 'The clipboard is empty.' } else { 'No files were given.' }
    Show-Note 'Nothing to save' $what
    exit 0
  }

  $client = New-StashClient $config
  $saved = 0; $duplicates = 0; $errors = @()

  foreach ($item in $items) {
    try {
      $result = if ($item.Kind -eq 'file') { Send-File $client $item.Value } else { Send-Text $client $item.Value }
      if (-not $result.Ok) { $errors += "$($item.Label): $($result.Error)" }
      elseif ($result.Duplicate) { $duplicates++; $lastTitle = $result.Title }
      else { $saved++; $lastTitle = $result.Title }
    } catch [System.Net.Http.HttpRequestException] {
      throw "Can't reach Stash at $($config.server). Is it running?"
    } catch {
      $inner = $_.Exception
      while ($inner.InnerException) { $inner = $inner.InnerException }
      if ($inner -is [System.Net.Sockets.SocketException] -or $inner -is [System.Net.WebException]) {
        throw "Can't reach Stash at $($config.server). Is it running?"
      }
      $errors += "$($item.Label): $($inner.Message)"
    } finally {
      if ($item.Temp) { Remove-Item -LiteralPath $item.Temp -Recurse -Force -ErrorAction SilentlyContinue }
    }
  }

  if ($errors.Count -gt 0) {
    Show-Note "Stash couldn't save $($errors.Count) of $($items.Count)" ($errors -join "`n") -IsError
    exit 1
  }

  $message = if ($items.Count -eq 1) {
    if ($duplicates) { "Already saved: $lastTitle" } else { $lastTitle }
  } else {
    "$saved saved" + $(if ($duplicates) { ", $duplicates already there" } else { '' })
  }
  Show-Note $(if ($saved) { 'Saved to Stash' } else { 'Already in Stash' }) $message
} catch {
  Show-Note "Couldn't save to Stash" $_.Exception.Message -IsError
  exit 1
}
