# ------------------------------------------------------- the Google calendar --
# "Sign in with Google" for the meetings: the browser signs in and hands a code back to a
# one-time listener on this PC (OAuth for desktop apps, with PKCE). Read-only. The login is kept
# in google.dat, encrypted for this Windows user. Everything that waits on the network runs in a
# background runspace, so Clawd never freezes; Tick-Google picks up the result.

Add-Type -AssemblyName System.Security

$GoogleFile = Join-Path $petDir 'google.dat'
$GOOGLE = @{
  auth = 'https://accounts.google.com/o/oauth2/v2/auth'
  token = 'https://oauth2.googleapis.com/token'
  revoke = 'https://oauth2.googleapis.com/revoke'
  events = 'https://www.googleapis.com/calendar/v3/calendars/primary/events'
  scope = 'https://www.googleapis.com/auth/calendar.events.readonly'
  console = 'https://console.cloud.google.com/auth/clients'
  # clientId, clientSecret, refresh, account; null until a client file is chosen.
  login = $null
  access = ''; accessUntil = [DateTime]::MinValue
  # The background job (kind, ps, handle), and what last went wrong.
  job = $null; error = ''; listener = $null
}

function Google-Protect([string]$text) {
  $bytes = [Text.Encoding]::UTF8.GetBytes($text)
  return [Convert]::ToBase64String([Security.Cryptography.ProtectedData]::Protect($bytes, $null, 'CurrentUser'))
}

function Google-Unprotect([string]$text) {
  return [Text.Encoding]::UTF8.GetString([Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String($text), $null, 'CurrentUser'))
}

function Save-Google {
  [IO.File]::WriteAllText($GoogleFile, (Google-Protect ($GOOGLE.login | ConvertTo-Json -Compress)))
}

function Load-Google {
  if (-not [IO.File]::Exists($GoogleFile)) { return }
  try {
    $raw = Google-Unprotect ([IO.File]::ReadAllText($GoogleFile)) | ConvertFrom-Json
    $GOOGLE.login = @{ clientId = [string]$raw.clientId; clientSecret = [string]$raw.clientSecret; refresh = [string]$raw.refresh; account = [string]$raw.account }
  } catch { $GOOGLE.error = 'Couldn''t read the saved Google login. Sign in again.' }
}

function Is-GoogleOn { return [bool]($GOOGLE.login -and $GOOGLE.login.refresh) }
function Is-GoogleSigningIn { return [bool]($GOOGLE.job -and $GOOGLE.job.kind -eq 'login') }

# The file Google's console downloads for a "Desktop app" client.
function Import-GoogleClient([string]$path) {
  $c = $null
  try { $c = ([IO.File]::ReadAllText($path) | ConvertFrom-Json).installed } catch { }
  if (-not $c -or -not $c.client_id -or -not $c.client_secret) {
    $GOOGLE.error = 'That isn''t a Google client file. Create an OAuth client of type "Desktop app" and download its JSON.'
    return $false
  }
  $GOOGLE.login = @{ clientId = [string]$c.client_id; clientSecret = [string]$c.client_secret; refresh = ''; account = '' }
  $GOOGLE.error = ''
  Save-Google
  return $true
}

function Choose-GoogleClient {
  $dlg = [Microsoft.Win32.OpenFileDialog]::new()
  $dlg.Title = 'Choose the Google client file (client_secret_....json)'
  $dlg.Filter = 'JSON files|*.json'
  if ($dlg.ShowDialog() -ne $true) { return $false }
  if (Import-GoogleClient $dlg.FileName) { return $true }
  Say $GOOGLE.error 8 $true
  return $false
}

# ------------------------------------------------------------ in the background --

# Shared by both jobs. Each job returns @{ ok; error; expired; ... }.
$GOOGLE_COMMON = @'
param($a)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
function Fail($err) {
  $msg = $err.Exception.Message; $expired = $false
  try {
    $body = $err.ErrorDetails.Message | ConvertFrom-Json
    if ($body.error -is [string]) {
      $expired = $body.error -eq 'invalid_grant'
      $msg = $body.error; if ($body.error_description) { $msg = [string]$body.error_description }
    } elseif ($body.error.message) { $msg = [string]$body.error.message }
  } catch { }
  return @{ ok = $false; error = $msg; expired = $expired }
}
function Get-Token($form) {
  return Invoke-RestMethod -UseBasicParsing -Method Post -Uri $a.token -Body $form -TimeoutSec 30
}
'@

$GOOGLE_LOGIN = $GOOGLE_COMMON + @'

try {
  $until = [DateTime]::UtcNow.AddMinutes(5)
  $code = ''; $denied = ''
  while (-not $code -and -not $denied) {
    if ([DateTime]::UtcNow -gt $until) { return @{ ok = $false; error = 'The sign-in timed out. Try again.' } }
    if (-not $a.listener.Pending()) { Start-Sleep -Milliseconds 100; continue }
    $client = $a.listener.AcceptTcpClient()
    try {
      # A browser may open a connection it never uses.
      $client.ReceiveTimeout = 2000; $client.SendTimeout = 2000
      $stream = $client.GetStream()
      $line = [IO.StreamReader]::new($stream).ReadLine()
      $q = @{}
      if ($line -match '^GET /\?(\S+) HTTP') {
        foreach ($p in $Matches[1].Split('&')) {
          $kv = $p.Split('=', 2)
          if ($kv.Count -eq 2) { $q[$kv[0]] = [Uri]::UnescapeDataString($kv[1].Replace('+', ' ')) }
        }
      }
      # Only the answer to the question we asked.
      $mine = $q.state -ceq $a.state
      $status = '404 Not Found'; $text = 'Nothing here.'
      if ($mine -and $q.code) { $code = $q.code; $status = '200 OK'; $text = 'Almost there! You can close this tab and go back to Clawd.' }
      elseif ($mine -and $q.error) { $denied = $q.error; $status = '200 OK'; $text = 'Clawd was not connected. You can close this tab.' }
      $html = "<!doctype html><meta charset=utf-8><title>Clawd</title><body style='font:18px system-ui;text-align:center;margin-top:20vh'>$text</body>"
      $bytes = [Text.Encoding]::UTF8.GetBytes("HTTP/1.1 $status`r`nContent-Type: text/html; charset=utf-8`r`nContent-Length: $([Text.Encoding]::UTF8.GetByteCount($html))`r`nConnection: close`r`n`r`n$html")
      $stream.Write($bytes, 0, $bytes.Length); $stream.Flush()
    } catch { } finally { $client.Close() }
  }
  if ($denied -eq 'access_denied') { return @{ ok = $false; error = 'Google sign-in was cancelled.' } }
  if ($denied) { return @{ ok = $false; error = "Google said: $denied" } }
  $t = Get-Token @{ grant_type = 'authorization_code'; code = $code; client_id = $a.clientId; client_secret = $a.clientSecret; redirect_uri = $a.redirect; code_verifier = $a.verifier }
  if (-not $t.refresh_token) { return @{ ok = $false; error = 'Google sent no lasting login. Try again.' } }
  # Google lets people untick the calendar on its consent page.
  if (" $($t.scope) " -notlike "* $($a.scope) *") { return @{ ok = $false; error = 'Clawd needs the calendar box ticked on Google''s page. Try again.' } }
  return @{ ok = $true; refresh = [string]$t.refresh_token; access = [string]$t.access_token; seconds = [int]$t.expires_in }
} catch { return (Fail $_) } finally { $a.listener.Stop() }
'@

$GOOGLE_FETCH = $GOOGLE_COMMON + @'

try {
  $access = $a.access; $seconds = 0
  if (-not $access) {
    $t = Get-Token @{ grant_type = 'refresh_token'; refresh_token = $a.refresh; client_id = $a.clientId; client_secret = $a.clientSecret }
    $access = [string]$t.access_token; $seconds = [int]$t.expires_in
  }
  $now = [DateTimeOffset]::Now
  $end = [DateTimeOffset]::new($a.until)
  $url = $a.events + '?singleEvents=true&orderBy=startTime&maxResults=50' +
    '&timeMin=' + [Uri]::EscapeDataString($now.ToString('yyyy-MM-ddTHH:mm:sszzz', [Globalization.CultureInfo]::InvariantCulture)) +
    '&timeMax=' + [Uri]::EscapeDataString($end.ToString('yyyy-MM-ddTHH:mm:sszzz', [Globalization.CultureInfo]::InvariantCulture))
  $r = Invoke-RestMethod -UseBasicParsing -Uri $url -Headers @{ Authorization = "Bearer $access" } -TimeoutSec 30
  $found = @()
  foreach ($e in @($r.items)) {
    # All-day events have a date and no time.
    if (-not $e -or -not $e.start.dateTime -or $e.status -eq 'cancelled' -or $e.eventType -eq 'workingLocation') { continue }
    if (@($e.attendees | Where-Object { $_.self -and $_.responseStatus -eq 'declined' }).Count) { continue }
    $subject = [string]$e.summary; if (-not $subject) { $subject = '(No title)' }
    $start = [DateTimeOffset]::Parse([string]$e.start.dateTime, [Globalization.CultureInfo]::InvariantCulture).LocalDateTime
    $found += @{ start = $start; subject = $subject; where = [string]$e.location }
  }
  return @{ ok = $true; items = $found; account = [string]$r.summary; access = $access; seconds = $seconds }
} catch { return (Fail $_) }
'@

function Start-GoogleJob([string]$kind, [string]$script, [hashtable]$with) {
  $ps = [PowerShell]::Create()
  [void]$ps.AddScript($script).AddArgument($with)
  $GOOGLE.job = @{ kind = $kind; ps = $ps; handle = $ps.BeginInvoke() }
}

# Forgets the running job; its result, if any, is dropped.
function Stop-GoogleJob {
  $job = $GOOGLE.job; $GOOGLE.job = $null
  if ($GOOGLE.listener) { try { $GOOGLE.listener.Stop() } catch { }; $GOOGLE.listener = $null }
  if ($job) { try { [void]$job.ps.BeginStop($null, $null) } catch { } }
}

function Url64([byte[]]$bytes) { return [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_') }

function Random64 {
  $bytes = [byte[]]::new(32)
  $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
  try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
  return Url64 $bytes
}

# Starts listening and returns the page to open in the browser.
function Start-GoogleLogin {
  Stop-GoogleJob
  $GOOGLE.error = ''
  $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
  $listener.Start()
  $GOOGLE.listener = $listener
  $redirect = "http://127.0.0.1:$($listener.LocalEndpoint.Port)"
  $state = Random64; $verifier = Random64
  $sha = [Security.Cryptography.SHA256]::Create()
  try { $challenge = Url64 ($sha.ComputeHash([Text.Encoding]::ASCII.GetBytes($verifier))) } finally { $sha.Dispose() }
  Start-GoogleJob 'login' $GOOGLE_LOGIN @{
    listener = $listener; state = $state; verifier = $verifier; redirect = $redirect; token = $GOOGLE.token
    scope = $GOOGLE.scope; clientId = $GOOGLE.login.clientId; clientSecret = $GOOGLE.login.clientSecret
  }
  $query = [ordered]@{
    client_id = $GOOGLE.login.clientId; redirect_uri = $redirect; response_type = 'code'; scope = $GOOGLE.scope
    state = $state; code_challenge = $challenge; code_challenge_method = 'S256'
    access_type = 'offline'; prompt = 'consent select_account'
  }
  return "$($GOOGLE.auth)?" + (($query.Keys | ForEach-Object { "$_=$([Uri]::EscapeDataString($query[$_]))" }) -join '&')
}

function Connect-Google {
  if (-not $GOOGLE.login -and -not (Choose-GoogleClient)) { return }
  try {
    Start-Process (Start-GoogleLogin)
    Say 'Sign in with Google in your browser 🔑' 6 $true
  } catch {
    Stop-GoogleJob
    $GOOGLE.error = "Couldn't start the sign-in: $($_.Exception.Message)"
    Say $GOOGLE.error 8 $true
  }
}

function Start-GoogleFetch {
  if ($GOOGLE.job) { return }
  $access = ''; if ((Get-Date) -lt $GOOGLE.accessUntil) { $access = $GOOGLE.access }
  Start-GoogleJob 'fetch' $GOOGLE_FETCH @{
    access = $access; refresh = $GOOGLE.login.refresh; clientId = $GOOGLE.login.clientId; clientSecret = $GOOGLE.login.clientSecret
    token = $GOOGLE.token; events = $GOOGLE.events; until = (Calendar-Until (Get-Date))
  }
}

# Signs out here and at Google; the client file's details stay, for signing in again.
function Disconnect-Google {
  Stop-GoogleJob
  $refresh = $GOOGLE.login.refresh
  $GOOGLE.login.refresh = ''; $GOOGLE.login.account = ''
  $GOOGLE.access = ''; $GOOGLE.accessUntil = [DateTime]::MinValue; $GOOGLE.error = ''
  Save-Google
  $CAL.items = @(); $CAL.since = 300.0
  if ($refresh) {
    Start-GoogleJob 'revoke' ($GOOGLE_COMMON + "`ntry { [void](Invoke-RestMethod -UseBasicParsing -Method Post -Uri `$a.revoke -Body @{ token = `$a.refresh } -TimeoutSec 15); @{ ok = `$true } } catch { Fail `$_ }") @{ revoke = $GOOGLE.revoke; refresh = $refresh }
  }
}

function Keep-GoogleAccess($r) {
  if ($r.seconds -gt 0) { $GOOGLE.access = $r.access; $GOOGLE.accessUntil = (Get-Date).AddSeconds($r.seconds - 60) }
}

# Picks up a finished job.
function Tick-Google {
  $job = $GOOGLE.job
  if (-not $job -or -not $job.handle.IsCompleted) { return }
  $GOOGLE.job = $null
  $r = $null
  try { $r = @($job.ps.EndInvoke($job.handle))[-1] } catch { $r = @{ ok = $false; error = $_.Exception.Message } } finally { $job.ps.Dispose() }
  if (-not $r) { $r = @{ ok = $false; error = 'Google didn''t answer.' } }
  switch ($job.kind) {
    'login' {
      $GOOGLE.listener = $null
      if ($r.ok) {
        $GOOGLE.login.refresh = $r.refresh
        $GOOGLE.error = ''
        Keep-GoogleAccess $r
        Save-Google
        $CAL.items = @(); $CAL.since = 300.0
        Say 'Google Calendar connected! 📅' 5 $true
      } else {
        $GOOGLE.error = $r.error
        Say $r.error 8 $true
      }
    }
    'fetch' {
      if ($r.ok) {
        Keep-GoogleAccess $r
        $GOOGLE.error = ''
        $CAL.items = @($r.items)
        if ($r.account -and $r.account -ne $GOOGLE.login.account) { $GOOGLE.login.account = $r.account; Save-Google }
      } elseif ($r.expired) {
        $GOOGLE.login.refresh = ''; $GOOGLE.access = ''; $GOOGLE.accessUntil = [DateTime]::MinValue
        $GOOGLE.error = 'Your Google sign-in ran out. Sign in again.'
        Save-Google
        $CAL.items = @()
        Say $GOOGLE.error 8 $true
      } else {
        # Offline, say: keep the meetings we have, and ask for a new token next time.
        $GOOGLE.access = ''; $GOOGLE.accessUntil = [DateTime]::MinValue
        $GOOGLE.error = $r.error
      }
    }
  }
  if ($HUBUI.win -and -not $HUBUI.closing -and $HUBUI.tab -eq 'focus') { Show-HubTab 'focus' }
}

Load-Google
