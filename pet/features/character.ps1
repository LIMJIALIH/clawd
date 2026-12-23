# ----------------------------------------------------------- the characters --
# Who is on the desktop: Clawd, drawn from rectangles in clawd-pet.ps1, or a sprite character from
# characters\<key>\ (a sheet of 64x64 frames and its timings per animation). A sprite character
# moves and behaves like Clawd; Draw-Character only picks the animation that fits the moment.

# Who can be picked. Clawd is put away for now: add  clawd = '🦀 Clawd'  here to bring the crab back.
$CHARACTERS = [ordered]@{ pomu = '☁ Pomu' }
$CHAR = @{ key = 'clawd'; sheets = @{}; anim = ''; since = 0.0; image = $null }

# Two DIPs a pixel, so a frame is as wide as Clawd; three empty rows under the feet.
$CHAR_PX = 2
$charImage = [Windows.Controls.Image]::new()
$charImage.Width = 64 * $CHAR_PX; $charImage.Height = 64 * $CHAR_PX
$charImage.Stretch = 'Fill'
$charImage.IsHitTestVisible = $false
$charImage.Visibility = 'Collapsed'
[Windows.Media.RenderOptions]::SetBitmapScalingMode($charImage, 'NearestNeighbor')
[Windows.Controls.Canvas]::SetTop($charImage, $ART_H - 61 * $CHAR_PX)
# Over the wings and flames, under the laptop and what is held.
[void]$body.Children.Insert($body.Children.IndexOf($laptop), $charImage)

function Load-Character([string]$key) {
  $dir = Join-Path (Split-Path $PetScript) "characters\$key"
  $sheets = @{}
  foreach ($file in [IO.Directory]::GetFiles($dir, '*.json')) {
    $bmp = [Windows.Media.Imaging.BitmapImage]::new()
    $bmp.BeginInit()
    $bmp.CacheOption = 'OnLoad'
    $bmp.UriSource = [Uri]::new([IO.Path]::ChangeExtension($file, 'png'))
    $bmp.EndInit()
    $frames = @(); $ends = @(); $total = 0.0
    foreach ($f in ([IO.File]::ReadAllText($file) | ConvertFrom-Json).frames) {
      $crop = [Windows.Media.Imaging.CroppedBitmap]::new($bmp, [Windows.Int32Rect]::new($f.frame.x, $f.frame.y, $f.frame.w, $f.frame.h))
      $crop.Freeze()
      $total += $f.duration / 1000.0
      $frames += $crop; $ends += $total
    }
    $sheets[[IO.Path]::GetFileNameWithoutExtension($file)] = @{ frames = $frames; ends = $ends; total = $total }
  }
  foreach ($need in @('idle', 'walking', 'running', 'sleeping', 'happy', 'sad', 'sitting', 'dragging')) {
    if (-not $sheets.ContainsKey($need)) { throw "no '$need' animation in $dir" }
  }
  return $sheets
}

# Shows the character from the settings; one that can't be loaded leaves Clawd there.
function Apply-Character {
  $key = [string]$SET.character
  if (-not $CHARACTERS.Contains($key)) { $key = 'pomu' }
  if ($key -ne 'clawd' -and -not $CHAR.sheets.ContainsKey($key)) {
    try { $CHAR.sheets[$key] = Load-Character $key }
    catch { [Console]::Error.WriteLine("clawd-pet: character $key : $($_.Exception.Message)"); $key = 'clawd' }
  }
  $CHAR.key = $key; $CHAR.anim = ''
  $sprite = $key -ne 'clawd'
  $mine = 'Visible'; $theirs = 'Collapsed'; if ($sprite) { $mine = 'Collapsed'; $theirs = 'Visible' }
  $charImage.Visibility = $theirs
  # Clawd's own parts, and the outfits cut to Clawd's shape.
  foreach ($part in @($torso, $armL, $armR, $eyeL, $eyeR, $wearFront, $wearBack) + $legs) { $part.Visibility = $mine }
  $FIGURE.sprite = $sprite
  $FIGURE.name = 'Clawd'; if ($sprite) { $FIGURE.name = $CHARACTERS[$key] -replace '^\S+\s', '' }
  $FIGURE.height = $ART_H; if ($sprite) { $FIGURE.height = 57 * $CHAR_PX }
  # Where the mouse catches, and where the wings, the parachute and the balloon hang on.
  $w = $ART_W; $wingIn = 0; $wingRow = 0.4; $lift = 0
  if ($sprite) { $w = 52 * $CHAR_PX; $wingIn = 1.5; $wingRow = 0.9; $lift = 56 }
  $grab.Width = $w; $grab.Height = $FIGURE.height
  [Windows.Controls.Canvas]::SetLeft($grab, ($ART_W - $w) / 2)
  [Windows.Controls.Canvas]::SetTop($grab, $ART_H - $FIGURE.height)
  Move-Rect $wingL (-2.6 + $wingIn) $wingRow
  Move-Rect $wingR (15.6 - $wingIn) $wingRow
  [Windows.Controls.Canvas]::SetTop($chute, $chuteTop - $lift)
  [Windows.Controls.Canvas]::SetTop($balloon, $SPRITE_Y - 120 - $lift)
  Set-Outfit $S.outfit
  Fit-Prop
}

# Things held to the side suit anyone. Things worn on the head or eyes are cut for Clawd.
function Fit-Prop {
  $show = 'Visible'; $up = 0
  if ($FIGURE.sprite) {
    if ($PROP.shown -in @('read', 'edit', 'nightcap')) { $show = 'Collapsed' }
    if ($PROP.shown -eq 'umbrella') { $up = -58 }
  }
  $wearProp.Visibility = $show
  [Windows.Controls.Canvas]::SetTop($wearProp, $up)
}

# The animation for what is going on.
function Character-Anim([string]$action) {
  if ($S.dragging) { return 'dragging' }
  if ($S.sky) { return 'happy' }
  if ($S.air) { if ($S.vy -gt 500 -and $action -ne 'backflip') { return 'dragging' }; return 'happy' }
  switch ($action) {
    'walk' { return 'walking' }
    { $_ -in 'run', 'chase', 'flee' } { return 'running' }
    'sleep' { return 'sleeping' }
    { $_ -in 'sit', 'type', 'look' } { return 'sitting' }
    { $_ -in 'wave', 'dance', 'break' } { return 'happy' }
    'shake' { return 'sad' }
  }
  if ($S.mood -eq 'worried') { return 'sad' }
  return 'idle'
}

function Draw-Character([double]$now) {
  $anim = Character-Anim $S.action
  if ($anim -ne $CHAR.anim) { $CHAR.anim = $anim; $CHAR.since = $now }
  $sheet = $CHAR.sheets[$CHAR.key][$anim]
  $t = ($now - $CHAR.since) % $sheet.total
  $i = 0
  while ($i -lt $sheet.ends.Count - 1 -and $t -ge $sheet.ends[$i]) { $i++ }
  if (-not [object]::ReferenceEquals($charImage.Source, $sheet.frames[$i])) { $charImage.Source = $sheet.frames[$i] }
}

function Choose-Character([string]$key) {
  Set-Setting 'character' $key
  Apply-Character
  Start-Action 'wave' 2.5
  if ($CHAR.key -eq 'clawd') { Say 'Clawd''s here! 🦀' 2.5 $true } else { Say "Hi, I'm $($CHARACTERS[$CHAR.key] -replace '^\S+\s', '')!" 2.5 $true }
}
