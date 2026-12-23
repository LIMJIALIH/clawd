# ------------------------------------------------------------- the meetings --
# Today's meetings, read every 5 minutes: from Google Calendar once signed in (google.ps1), else
# from a running Outlook through COM. Clawd waves 5 minutes before each. With neither, this
# quietly does nothing.

$CAL = @{ since = 300.0; items = @(); warned = @{}; ok = $true }

# How far ahead to look: the rest of today, and late in the evening an hour past midnight, so a
# meeting early in the new day still gets its alert.
function Calendar-Until([DateTime]$now) {
  $midnight = $now.Date.AddDays(1)
  $soon = $now.AddHours(1)
  if ($soon -gt $midnight) { return $soon }
  return $midnight
}

function Meeting-Label($m) {
  $day = ''; if ($m.start.Date -gt (Get-Date).Date) { $day = 'Tomorrow ' }
  return "$day$($m.start.ToString('HH:mm'))  $($m.subject)"
}

function Read-Calendar {
  $outlook = $null
  try {
    # Only an Outlook that is already running: never start one.
    $outlook = [Runtime.InteropServices.Marshal]::GetActiveObject('Outlook.Application')
  } catch { return @() }
  $found = @()
  try {
    $items = $outlook.Session.GetDefaultFolder(9).Items
    $items.IncludeRecurrences = $true
    $items.Sort('[Start]')
    $from = (Get-Date).ToString('g'); $to = (Calendar-Until (Get-Date)).ToString('g')
    $today = $items.Restrict("[Start] >= '$from' AND [Start] < '$to'")
    foreach ($a in $today) {
      if ($a.AllDayEvent) { continue }
      $found += @{ start = [DateTime]$a.Start; subject = [string]$a.Subject; where = [string]$a.Location }
      if ($found.Count -ge 20) { break }
    }
  } catch { }
  return $found
}

# Google answers later, through Tick-Google; Outlook right away.
function Refresh-Calendar {
  $CAL.since = 0
  if (Is-GoogleOn) { Start-GoogleFetch } else { $CAL.items = @(Read-Calendar) }
}

function Tick-Calendar([double]$dt) {
  Tick-Google
  if (-not $SET.meetings) { return }
  $CAL.since += $dt
  if ($CAL.since -ge 300) { Refresh-Calendar }
  $now = Get-Date
  foreach ($m in $CAL.items) {
    $mins = ($m.start - $now).TotalMinutes
    $key = "$($m.start.ToString('s'))|$($m.subject)"
    if ($mins -le 5 -and $mins -gt 0 -and -not $CAL.warned.ContainsKey($key)) {
      $CAL.warned[$key] = $true
      Hold-Prop 'sign' 15
      Start-Action 'wave' 4
      $where = ''; if ($m.where) { $where = " ($($m.where))" }
      Say "📅 $($m.subject) in $([Math]::Ceiling($mins)) min$where" 20 $true
      Play-Cue 'Exclamation'
      Speak-Line "Meeting in $([Math]::Ceiling($mins)) minutes: $($m.subject)"
      Send "toast 📅 $($m.subject) starts at $($m.start.ToString('HH:mm'))"
    }
  }
}

function Add-CalendarMenu($parent) {
  if (-not $SET.meetings) { return }
  $m = [Windows.Controls.MenuItem]::new()
  $m.Header = 'Today''s meetings 📅'
  $upcoming = @($CAL.items | Where-Object { $_.start -gt (Get-Date) })
  if (-not $upcoming.Count) {
    $from = 'Outlook'; if (Is-GoogleOn) { $from = 'Google' }
    $none = Menu-Item "Nothing coming up (from $from)" { }
    $none.IsEnabled = $false
    [void]$m.Items.Add($none)
  }
  foreach ($a in $upcoming) {
    $i = Menu-Item (Meeting-Label $a) { }
    $i.IsEnabled = $false
    [void]$m.Items.Add($i)
  }
  [void]$m.Items.Add([Windows.Controls.Separator]::new())
  if (Is-GoogleOn) { [void]$m.Items.Add((Menu-Item 'Sign out of Google' { Disconnect-Google })) }
  else { [void]$m.Items.Add((Menu-Item 'Sign in with Google...' { Connect-Google })) }
  [void]$parent.Items.Add($m)
}
