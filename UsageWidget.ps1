<#
  Claude Usage Widget
  A small iPad-style desktop card showing Claude plan limits (current session and
  weekly %), the same figures Claude Code's /usage shows.

  How it works (details in README.md):
  - Claude Code writes every conversation to  %USERPROFILE%\.claude\projects\**\*.jsonl
    Each assistant reply in those files carries a "usage" block (token counts).
  - This script reads only the NEW bytes of those files each refresh, counts every
    reply once (by its message id), and keeps its own running history in
    data\history.json, so totals survive when Claude deletes old transcripts.
  - Official limits: reads the Claude sign-in token Claude Code saved in
    .claude\.credentials.json and asks api.anthropic.com/api/oauth/usage. The token
    is never shown, logged, copied or renewed by this script.
  - Local token counts appear when you hover over the card.

  Runs on Windows PowerShell 5.1 (built in, signed by Microsoft), so Smart App
  Control does not block it.
#>

param(
  [switch]$Once,        # -Once: print the stats to the console and exit (for testing)
  [string]$Snapshot     # -Snapshot <file.png>: draw the widget to a picture and exit (for testing / docs)
)

$ErrorActionPreference = 'Stop'
$AppDir      = Split-Path -Parent $MyInvocation.MyCommand.Path
$DataDir     = Join-Path $AppDir 'data'
$HistoryFile = Join-Path $DataDir 'history.json'
$ProjectsDir = Join-Path $env:USERPROFILE '.claude\projects'
$StartupLnk  = Join-Path ([Environment]::GetFolderPath('Startup')) 'Claude Usage Widget.lnk'
New-Item -ItemType Directory -Force $DataDir | Out-Null

# ---------------------------------------------------------------- state ----
# history.json layout:
#   offsets : { "<file path>": <bytes already read> }
#   (replies are de-duplicated by the message id stored in each event)
#   events  : [ [unixSeconds, in, out, cacheWrite, cacheRead, "model", "msgId"] ]  (last 10 days)
#   days    : { "yyyy-MM-dd": { in, out, cw, cr, msgs } }   (kept forever, local dates)
#   models  : { "<model>": { out, msgs } }                  (all time)
#   since   : first day tracked
#   ui      : { left, top, topmost }
function New-State {
  [pscustomobject]@{ offsets=@{}; events=New-Object System.Collections.ArrayList; days=@{}; models=@{}; since=(Get-Date -Format 'yyyy-MM-dd'); ui=@{ left=-1; top=-1; topmost=$true; theme='light'; autorenew=$true } }
}
function ConvertTo-Hash($obj) {
  $h = @{}; if ($obj) { foreach ($p in $obj.PSObject.Properties) { $h[$p.Name] = $p.Value } }; $h
}
function Read-State {
  if (-not (Test-Path $HistoryFile)) { return New-State }
  try {
    $j = Get-Content $HistoryFile -Raw -Encoding UTF8 | ConvertFrom-Json
    $s = New-State
    $s.offsets = ConvertTo-Hash $j.offsets
    $s.models  = @{}; foreach ($p in $j.models.PSObject.Properties) { $s.models[$p.Name] = ConvertTo-Hash $p.Value }
    $s.days    = @{}; foreach ($p in $j.days.PSObject.Properties)   { $s.days[$p.Name]   = ConvertTo-Hash $p.Value }
    foreach ($e in @($j.events)) { [void]$s.events.Add(@($e)) }
    if ($j.since) { $s.since = $j.since }
    if ($j.ui)    { $s.ui = ConvertTo-Hash $j.ui }
    return $s
  } catch {
    # Corrupt file: keep a copy and start fresh rather than crash.
    Copy-Item $HistoryFile "$HistoryFile.bad" -Force
    return New-State
  }
}
function Save-State($s) {
  $out = [ordered]@{ since=$s.since; ui=$s.ui; offsets=$s.offsets; days=$s.days; models=$s.models; events=$s.events }
  $tmp = "$HistoryFile.tmp"
  ($out | ConvertTo-Json -Depth 6 -Compress) | Set-Content $tmp -Encoding UTF8
  Move-Item $tmp $HistoryFile -Force
}

# ---------------------------------------------------------------- scan -----
$rxId    = [regex]'"id":"(msg_[^"]+)"'
$rxModel = [regex]'"model":"([^"]+)"'
$rxTime  = [regex]'"timestamp":"([^"]+)"'
$rxIn    = [regex]'"input_tokens":(\d+)'
$rxOut   = [regex]'"output_tokens":(\d+)'
$rxCW    = [regex]'"cache_creation_input_tokens":(\d+)'
$rxCR    = [regex]'"cache_read_input_tokens":(\d+)'

function Update-FromLogs($s) {
  if (-not (Test-Path $ProjectsDir)) { return }
  $seen = @{}; foreach ($e in $s.events) { $seen[[string]$e[6]] = 1 }
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  foreach ($f in Get-ChildItem $ProjectsDir -Recurse -Filter *.jsonl -File -ErrorAction SilentlyContinue) {
    $path = $f.FullName
    $off  = 0; if ($s.offsets.ContainsKey($path)) { $off = [int64]$s.offsets[$path] }
    if ($f.Length -lt $off) { $off = 0 }          # file was rewritten
    if ($f.Length -eq $off) { continue }
    try {
      $fs = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite,Delete')
      [void]$fs.Seek($off, 'Begin')
      $len = $fs.Length - $off
      $buf = New-Object byte[] $len
      $read = 0; while ($read -lt $len) { $n = $fs.Read($buf, $read, $len - $read); if ($n -le 0) { break }; $read += $n }
      $fs.Close()
    } catch { continue }
    # Only use complete lines; a half-written last line is read next time.
    $lastNl = [Array]::LastIndexOf($buf, [byte]10, [int]($read - 1))
    if ($lastNl -lt 0) { continue }
    $text = $utf8.GetString($buf, 0, $lastNl + 1)
    $s.offsets[$path] = $off + $lastNl + 1
    foreach ($line in $text.Split("`n")) {
      if ($line.IndexOf('"type":"assistant"') -lt 0) { continue }
      $u = $line.IndexOf('"usage":{'); if ($u -lt 0) { continue }
      $mId = $rxId.Match($line); if (-not $mId.Success) { continue }
      $id = $mId.Groups[1].Value
      if ($seen.ContainsKey($id)) { continue }    # same reply is written once per content block
      $model = $rxModel.Match($line).Groups[1].Value
      if (-not $model -or $model -like '<*') { continue }   # synthetic / error placeholders
      $tm = $rxTime.Match($line); if (-not $tm.Success) { continue }
      $usage = $line.Substring($u)
      $in  = [int64]$rxIn.Match($usage).Groups[1].Value
      $out = [int64]$rxOut.Match($usage).Groups[1].Value
      $cw  = [int64]$rxCW.Match($usage).Groups[1].Value
      $cr  = [int64]$rxCR.Match($usage).Groups[1].Value
      $t   = [DateTimeOffset]::Parse($tm.Groups[1].Value)
      $seen[$id] = 1
      [void]$s.events.Add(@($t.ToUnixTimeSeconds(), $in, $out, $cw, $cr, $model, $id))
      $day = $t.LocalDateTime.ToString('yyyy-MM-dd')
      if (-not $s.days.ContainsKey($day)) { $s.days[$day] = @{ in=0; out=0; cw=0; cr=0; msgs=0 } }
      $d = $s.days[$day]; $d.in += $in; $d.out += $out; $d.cw += $cw; $d.cr += $cr; $d.msgs += 1
      if (-not $s.models.ContainsKey($model)) { $s.models[$model] = @{ out=0; msgs=0 } }
      $s.models[$model].out += $out; $s.models[$model].msgs += 1
      if ($day -lt $s.since) { $s.since = $day }
    }
  }
  # Forget offsets for deleted files and events older than 10 days.
  foreach ($k in @($s.offsets.Keys)) { if (-not (Test-Path -LiteralPath $k)) { $s.offsets.Remove($k) } }
  $cut = [DateTimeOffset]::UtcNow.AddDays(-10).ToUnixTimeSeconds()
  $keep = New-Object System.Collections.ArrayList
  foreach ($e in ($s.events | Sort-Object { [int64]$_[0] })) { if ([int64]$e[0] -ge $cut) { [void]$keep.Add($e) } }
  $s.events = $keep
}

# ---------------------------------------------------------------- stats ----
function Get-Stats($s) {
  $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  # 5-hour windows: a window opens at the hour of the first reply after the
  # previous window ended and lasts 5 hours (same rule the subscription uses).
  $blockStart = $null; $b = @{ in=0; out=0; cw=0; cr=0; msgs=0 }
  foreach ($e in $s.events) {
    $t = [int64]$e[0]
    if ($null -eq $blockStart -or $t -ge $blockStart + 18000) {
      $blockStart = $t - ($t % 3600); $b = @{ in=0; out=0; cw=0; cr=0; msgs=0 }
    }
    $b.in += [int64]$e[1]; $b.out += [int64]$e[2]; $b.cw += [int64]$e[3]; $b.cr += [int64]$e[4]; $b.msgs++
  }
  $active = ($null -ne $blockStart -and $now -lt $blockStart + 18000)
  $today = (Get-Date).ToString('yyyy-MM-dd')
  $week = @()
  for ($i = 6; $i -ge 0; $i--) {
    $k = (Get-Date).AddDays(-$i).ToString('yyyy-MM-dd')
    $d = if ($s.days.ContainsKey($k)) { $s.days[$k] } else { @{ in=0; out=0; cw=0; cr=0; msgs=0 } }
    $week += [pscustomobject]@{ day=$k; label=(Get-Date $k).ToString('ddd').Substring(0,2); d=$d }
  }
  $all = @{ in=0; out=0; cw=0; cr=0; msgs=0 }
  foreach ($d in $s.days.Values) { $all.in += $d.in; $all.out += $d.out; $all.cw += $d.cw; $all.cr += $d.cr; $all.msgs += $d.msgs }
  $wk = @{ in=0; out=0; cw=0; cr=0; msgs=0 }
  foreach ($w in $week) { $wk.in += $w.d.in; $wk.out += $w.d.out; $wk.cw += $w.d.cw; $wk.cr += $w.d.cr; $wk.msgs += $w.d.msgs }
  $topModel = ($s.models.GetEnumerator() | Sort-Object { $_.Value.msgs } -Descending | Select-Object -First 1)
  [pscustomobject]@{
    active=$active; block=$b; blockStart=$blockStart
    left=$(if ($active) { $blockStart + 18000 - $now } else { 0 })
    today=$(if ($s.days.ContainsKey($today)) { $s.days[$today] } else { @{ in=0; out=0; cw=0; cr=0; msgs=0 } })
    week=$week; weekTotal=$wk; all=$all; since=$s.since
    topModel=$(if ($topModel) { $topModel.Key } else { '' })
  }
}

function Format-N([double]$n) {
  if ($n -ge 1e9) { return '{0:0.0}B' -f ($n/1e9) }
  if ($n -ge 1e6) { return '{0:0.0}M' -f ($n/1e6) }
  if ($n -ge 1e3) { return '{0:0.0}k' -f ($n/1e3) }
  return [string][int64]$n
}
# "Fresh" tokens = everything except cache reads (cache reads are cheap re-reads
# of the same conversation and would swamp the number).
function Get-Fresh($d) { [double]($d.in + $d.out + $d.cw) }
function Format-Left([int64]$sec) { '{0}h {1:00}m' -f [math]::Floor($sec/3600), [math]::Floor(($sec % 3600)/60) }

# ------------------------------------------------------------- official ----
# The real "% of limit used" figures, the same ones Claude Code's /usage shows.
# Uses the Claude sign-in that Claude Code saves in .claude\.credentials.json.
# The token is only read and sent to api.anthropic.com; it is never shown, logged
# or saved elsewhere. When the sign-in is about to expire (it lasts ~8 hours) the
# widget renews it the same way Claude Code does and writes the new tokens back
# into the same file, so Claude Code keeps working too. Right-click >
# "Renew sign-in automatically" turns this off (it is on by default).
$CredFile     = Join-Path $env:USERPROFILE '.claude\.credentials.json'
$ClientId     = '9d1c250a-e61b-44d9-88ed-5944d1962f5e'   # Claude Code's public sign-in id
$TokenUrls    = 'https://platform.claude.com/v1/oauth/token', 'https://console.anthropic.com/v1/oauth/token'

function Update-SignIn {
  # Renews the access token if it expires within 5 minutes. Returns $true when
  # the saved sign-in is usable afterwards. Re-reads the file first, in case
  # Claude Code renewed it a moment ago.
  $c = Get-Content $CredFile -Raw -Encoding UTF8 | ConvertFrom-Json
  $o = $c.claudeAiOauth
  if (-not $o -or -not $o.refreshToken) { return $false }
  if ([int64]$o.expiresAt -gt [DateTimeOffset]::UtcNow.AddMinutes(5).ToUnixTimeMilliseconds()) { return $true }
  $backup = "$CredFile.widget-backup"
  if (-not (Test-Path $backup)) { Copy-Item $CredFile $backup }   # one safety copy, made once
  $body = @{ grant_type='refresh_token'; refresh_token=$o.refreshToken; client_id=$ClientId } | ConvertTo-Json
  foreach ($u in $TokenUrls) {
    try { $r = Invoke-RestMethod -Method Post -Uri $u -ContentType 'application/json' -Body $body -TimeoutSec 15 -UserAgent 'claude-usage-widget/1.0' }
    catch {
      $code = ''; try { $code = [int]$_.Exception.Response.StatusCode } catch {}
      Add-Content (Join-Path $DataDir 'renew-log.txt') "$(Get-Date -Format s)  $u  failed $code $($_.Exception.Message)"
      continue
    }
    if (-not $r.access_token) { continue }
    $o.accessToken = $r.access_token
    if ($r.refresh_token) { $o.refreshToken = $r.refresh_token }
    if ($r.expires_in) { $o.expiresAt = [DateTimeOffset]::UtcNow.AddSeconds([int]$r.expires_in).ToUnixTimeMilliseconds() }
    $tmp = "$CredFile.tmp"
    [IO.File]::WriteAllText($tmp, ($c | ConvertTo-Json -Depth 20 -Compress), (New-Object Text.UTF8Encoding($false)))
    Move-Item $tmp $CredFile -Force
    return $true
  }
  $false
}

$OfficialFile = Join-Path $DataDir 'official.json'   # last good answer (percentages only)
$LimitNames = [ordered]@{
  five_hour='Current session'; seven_day='Weekly · All models'; seven_day_opus='Weekly · Opus'
  seven_day_sonnet='Weekly · Sonnet'; seven_day_oauth_apps='Weekly · Apps'
}

function Get-Official {
  # Returns @{ ok; limits=@(@{name;pct;resets}); fetched; error }
  $res = @{ ok=$false; limits=@(); fetched=$null; error='' }
  if (Test-Path $OfficialFile) {
    try { $old = Get-Content $OfficialFile -Raw -Encoding UTF8 | ConvertFrom-Json; $res.limits = @($old.limits); $res.fetched = [DateTime]$old.fetched } catch {}
  }
  if (-not (Test-Path $CredFile)) { $res.error = 'Not signed in. Run "claude" once in a terminal.'; return $res }
  try {
    if ($state.ui.autorenew -ne $false) {
      $renewed = $false; try { $renewed = Update-SignIn } catch {}
      if (-not $renewed) { $res.error = 'Could not renew the sign-in. Run "claude" once in a terminal.'; return $res }
    }
    $o = (Get-Content $CredFile -Raw -Encoding UTF8 | ConvertFrom-Json).claudeAiOauth
    if ([int64]$o.expiresAt -lt [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()) {
      $res.error = 'Sign-in expired. Run "claude" once in a terminal, or right-click > Renew sign-in automatically.'; return $res
    }
    $r = Invoke-RestMethod -Uri 'https://api.anthropic.com/api/oauth/usage' -TimeoutSec 10 `
          -Headers @{ Authorization = "Bearer $($o.accessToken)"; 'anthropic-beta' = 'oauth-2025-04-20' }
    $o = $null
    $list = @()
    foreach ($p in $r.PSObject.Properties) {
      $v = $p.Value
      if ($null -eq $v -or $null -eq $v.PSObject.Properties['utilization'] -or $null -eq $v.utilization) { continue }
      $name = if ($LimitNames.Contains($p.Name)) { $LimitNames[$p.Name] } else { ($p.Name -replace '_', ' ') }
      $order = [array]::IndexOf(@($LimitNames.Keys), $p.Name); if ($order -lt 0) { $order = 99 }
      $list += [pscustomobject]@{ key=$p.Name; name=$name; pct=[double]$v.utilization; resets=[string]$v.resets_at; order=$order }
    }
    $res.limits = @($list | Sort-Object order)
    $res.fetched = Get-Date; $res.ok = $true
    @{ fetched=$res.fetched.ToString('o'); limits=$res.limits } | ConvertTo-Json -Depth 4 | Set-Content $OfficialFile -Encoding UTF8
  } catch {
    $code = $null; try { $code = [int]$_.Exception.Response.StatusCode } catch {}
    $res.error = if ($code -eq 401) { 'Sign-in expired. Run "claude" once in a terminal.' } elseif ($code) { "Claude answered with error $code." } else { 'Offline - showing last known figures.' }
  }
  $res
}

function Format-Reset([string]$iso, [string]$key) {
  if (-not $iso) { return '' }
  try { $t = [DateTimeOffset]::Parse($iso).LocalDateTime } catch { return '' }
  $span = $t - (Get-Date)
  if ($span.TotalMinutes -le 0) { return '' }
  if ($key -eq 'five_hour' -or $span.TotalHours -lt 24) {
    if ($span.TotalMinutes -lt 60) { return "Resets in $([int]$span.TotalMinutes) min" }
    return "Resets $($t.ToString('h:mm tt'))"
  }
  "Resets $($t.ToString('dddd'))"
}
function Format-Age($t) {
  if (-not $t) { return 'Not updated yet' }
  $m = ((Get-Date) - $t).TotalMinutes
  if ($m -lt 1) { 'Updated now' } elseif ($m -lt 60) { "Updated $([int]$m)m" } elseif ($m -lt 1440) { "Updated $([int]($m/60))h" } else { "Updated $([int]($m/1440))d" }
}

# ---------------------------------------------------------------- -Once ----
$state = Read-State
Update-FromLogs $state
Save-State $state
if ($Once) {
  $off = Get-Official
  if ($off.error) { "Official limits: $($off.error)" }
  foreach ($l in $off.limits) { "  {0,-22} {1,5:0}%  {2}" -f $l.name, $l.pct, (Format-Reset $l.resets $l.key) }
  $st = Get-Stats $state
  "5-hour window : " + $(if ($st.active) { "active, $($st.block.msgs) replies, $(Format-N (Get-Fresh $st.block)) fresh tokens, resets in $(Format-Left $st.left)" } else { 'none active' })
  "Today         : $($st.today.msgs) replies, $(Format-N (Get-Fresh $st.today)) fresh, $(Format-N $st.today.out) output"
  "Last 7 days   : $($st.weekTotal.msgs) replies, $(Format-N (Get-Fresh $st.weekTotal)) fresh"
  return
}

# ---------------------------------------------------------------- window ---
Add-Type -Name Win -Namespace Native -MemberDefinition '[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow(); [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int n);'
$cw = [Native.Win]::GetConsoleWindow(); if ($cw -ne [IntPtr]::Zero) { [void][Native.Win]::ShowWindow($cw, 0) }

$mutex = New-Object Threading.Mutex($false, 'Local\ClaudeUsageWidget')
if (-not $mutex.WaitOne(0)) { return }

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

# Two looks: light (default, like an iPad widget) and dark. Colours are swapped
# into the layout below before it is loaded.
$Themes = @{
  light = @{ Card='#FAFAF8'; Edge='#14000000'; Text='#2B2A28'; Sub='#6E6C68'; Track='#D3E2F6'; Fill='#2F78D6'; Shadow='0.28' }
  dark  = @{ Card='#262624'; Edge='#22FFFFFF'; Text='#F2F1EE'; Sub='#A3A19C'; Track='#3A4658'; Fill='#5A9CF0'; Shadow='0.5' }
}
if (-not $state.ui.theme) { $state.ui.theme = 'light' }

$xamlTpl = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Claude Usage" Width="360" SizeToContent="Height"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        ResizeMode="NoResize" ShowInTaskbar="False" Topmost="True" FontFamily="Segoe UI Variable Text, Segoe UI">
  <Border Margin="14" CornerRadius="26" Background="{Card}" BorderBrush="{Edge}" BorderThickness="1" Padding="24,20,24,24">
    <Border.Effect><DropShadowEffect BlurRadius="22" ShadowDepth="3" Direction="270" Opacity="{Shadow}"/></Border.Effect>
    <StackPanel>
      <DockPanel Margin="0,0,0,18">
        <TextBlock x:Name="Refresh" DockPanel.Dock="Right" Text="&#x27F3;" Foreground="{Text}" FontSize="17" Margin="8,-2,0,0" Cursor="Hand" ToolTip="Refresh now"/>
        <TextBlock x:Name="Updated" DockPanel.Dock="Right" Foreground="{Sub}" FontSize="12.5" VerticalAlignment="Center"/>
        <StackPanel Orientation="Horizontal">
          <TextBlock Text="&#x273B;" Foreground="#D97757" FontSize="19" Margin="0,-1,6,0" VerticalAlignment="Center"/>
          <TextBlock Text="Claude" Foreground="{Text}" FontFamily="Georgia" FontSize="19" VerticalAlignment="Center"/>
        </StackPanel>
      </DockPanel>
      <StackPanel x:Name="Rows"/>
      <TextBlock x:Name="Note" Foreground="{Sub}" FontSize="11.5" TextWrapping="Wrap" Margin="0,6,0,0" Visibility="Collapsed"/>
    </StackPanel>
  </Border>
</Window>
'@

$script:win = $null; $script:ui = @{}; $script:official = $null

function Add-Row($rows, $t, $name, $pct, $right) {
  $sp = New-Object Windows.Controls.StackPanel; $sp.Margin = '0,0,0,14'
  $dp = New-Object Windows.Controls.DockPanel; $dp.Margin = '0,0,0,6'
  $r = New-Object Windows.Controls.TextBlock; [Windows.Controls.DockPanel]::SetDock($r, 'Right'); $r.VerticalAlignment = 'Bottom'
  $pctRun = New-Object Windows.Documents.Run ("{0:0}%" -f $pct); $pctRun.FontWeight = 'SemiBold'; $pctRun.Foreground = $t.Text
  [void]$r.Inlines.Add($pctRun)
  if ($right) { $s = New-Object Windows.Documents.Run ("  ·  $right"); $s.Foreground = $t.Sub; [void]$r.Inlines.Add($s) }
  $r.FontSize = 12.5
  $l = New-Object Windows.Controls.TextBlock; $l.Text = $name; $l.FontSize = 15; $l.Foreground = $t.Sub
  [void]$dp.Children.Add($r); [void]$dp.Children.Add($l)
  $g = New-Object Windows.Controls.Grid; $g.Height = 5
  $track = New-Object Windows.Controls.Border; $track.CornerRadius = 2.5; $track.Background = $t.Track
  $fill  = New-Object Windows.Controls.Border; $fill.CornerRadius = 2.5; $fill.HorizontalAlignment = 'Left'
  $fill.Background = $(if ($pct -ge 90) { '#D9534F' } elseif ($pct -ge 75) { '#E08A2E' } else { $t.Fill })
  $fill.Width = [math]::Max(0.0, [math]::Min(1.0, $pct / 100.0)) * 282
  [void]$g.Children.Add($track); [void]$g.Children.Add($fill)
  [void]$sp.Children.Add($dp); [void]$sp.Children.Add($g)
  [void]$rows.Children.Add($sp)
}

function Show-All {
  $t = $Themes[$state.ui.theme]
  $off = $script:official
  $ui.Rows.Children.Clear()
  if ($off -and $off.limits.Count -gt 0) {
    foreach ($l in $off.limits) { Add-Row $ui.Rows $t $l.name $l.pct (Format-Reset $l.resets $l.key) }
  } else {
    # No official figures yet: fall back to the local estimate from transcripts.
    $st = Get-Stats $state
    $pct = if ($st.active) { 100.0 * (18000 - $st.left) / 18000 } else { 0 }
    Add-Row $ui.Rows $t 'Session time used' $pct $(if ($st.active) { "Resets in $(Format-Left $st.left)" } else { 'No session open' })
  }
  $ui.Updated.Text = Format-Age $(if ($off) { $off.fetched } else { $null })
  if ($off -and $off.error) { $ui.Note.Text = $off.error; $ui.Note.Visibility = 'Visible' } else { $ui.Note.Visibility = 'Collapsed' }
  # Local token counts on hover.
  $st = Get-Stats $state
  $win.ToolTip = "Unofficial widget - figures from Anthropic's usage service.`nFrom this PC's Claude Code records:`nToday: $($st.today.msgs) replies, $(Format-N (Get-Fresh $st.today)) tokens`nLast 7 days: $($st.weekTotal.msgs) replies, $(Format-N (Get-Fresh $st.weekTotal)) tokens"
}

function Invoke-Refresh([switch]$Official) {
  try { Update-FromLogs $state; Save-State $state } catch { }
  if ($Official -or -not $script:official) { $script:official = Get-Official }
  Show-All
}

function New-Window {
  $t = $Themes[$state.ui.theme]
  $x = $xamlTpl; foreach ($k in $t.Keys) { $x = $x.Replace("{$k}", $t[$k]) }
  $script:win = [Windows.Markup.XamlReader]::Parse($x)
  $script:ui = @{}; foreach ($n in 'Refresh','Updated','Rows','Note') { $script:ui[$n] = $win.FindName($n) }
  $wa = [Windows.SystemParameters]::WorkArea
  if ([double]$state.ui.left -ge -20 -and [double]$state.ui.left -lt $wa.Right - 80 -and [double]$state.ui.top -lt $wa.Bottom - 80 -and $state.ui.left -ne -1) {
    $win.Left = [double]$state.ui.left; $win.Top = [double]$state.ui.top
  } else { $win.Left = $wa.Right - 380; $win.Top = $wa.Top + 10 }
  $win.Topmost = [bool]$state.ui.topmost
  $win.Add_MouseLeftButtonDown({ try { $win.DragMove() } catch {}; $state.ui.left = $win.Left; $state.ui.top = $win.Top; Save-State $state })
  $ui.Refresh.Add_MouseLeftButtonUp({ $ui.Updated.Text = 'Updating...'; $win.Dispatcher.Invoke([action]{}, 'Background'); Invoke-Refresh -Official; $_.Handled = $true })

  $menu = New-Object Windows.Controls.ContextMenu
  $add = { param($text, $check, $action)
    $mi = New-Object Windows.Controls.MenuItem; $mi.Header = $text
    if ($null -ne $check) { $mi.IsCheckable = $true; $mi.IsChecked = $check }
    $mi.Add_Click($action); [void]$menu.Items.Add($mi) }
  & $add 'Refresh now' $null { Invoke-Refresh -Official }
  & $add 'Dark look' ($state.ui.theme -eq 'dark') { $state.ui.theme = $(if ($this.IsChecked) { 'dark' } else { 'light' }); Save-State $state; $script:restyle = $true; $win.Close() }
  & $add 'Renew sign-in automatically' ($state.ui.autorenew -ne $false) { $state.ui.autorenew = [bool]$this.IsChecked; Save-State $state; Invoke-Refresh -Official }
  & $add 'Always on top' $win.Topmost { $win.Topmost = $this.IsChecked; $state.ui.topmost = $this.IsChecked; Save-State $state }
  & $add 'Start with Windows' (Test-Path $StartupLnk) {
    if ($this.IsChecked) {
      $sh = New-Object -ComObject WScript.Shell; $l = $sh.CreateShortcut($StartupLnk)
      $l.TargetPath = "$env:WINDIR\System32\conhost.exe"
      $l.Arguments = "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$AppDir\UsageWidget.ps1`""
      $l.WorkingDirectory = $AppDir; $l.Description = 'Claude Code usage widget'; $l.Save()
    } else { Remove-Item $StartupLnk -ErrorAction SilentlyContinue } }
  & $add 'Open widget folder' $null { Start-Process explorer.exe $AppDir }
  [void]$menu.Items.Add((New-Object Windows.Controls.Separator))
  & $add 'Close widget' $null { $win.Close() }
  $win.ContextMenu = $menu
  Show-All
}

# Local records every minute; official figures every 5 minutes (they change slowly).
$script:tick = 0
$timer = New-Object Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromSeconds(60)
$timer.Add_Tick({ $script:tick++; if ($script:tick % 5 -eq 0) { Invoke-Refresh -Official } else { Invoke-Refresh } })

$script:official = Get-Official
do {
  $script:restyle = $false
  New-Window
  if ($Snapshot) {
    $win.Left = -3000; $win.Show(); $win.UpdateLayout()
    $bmp = New-Object Windows.Media.Imaging.RenderTargetBitmap -ArgumentList ([int]($win.ActualWidth * 2)), ([int]($win.ActualHeight * 2)), 192.0, 192.0, ([Windows.Media.PixelFormats]::Pbgra32)
    $bmp.Render($win.Content)
    $enc = New-Object Windows.Media.Imaging.PngBitmapEncoder; $enc.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bmp))
    $fs = [IO.File]::Create($Snapshot); $enc.Save($fs); $fs.Close(); $win.Close(); break
  }
  $timer.Start()
  [void]$win.ShowDialog()
  $timer.Stop()
} while ($script:restyle)
$mutex.ReleaseMutex()
