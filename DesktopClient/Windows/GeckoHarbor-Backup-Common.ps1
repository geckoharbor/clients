# SPDX-License-Identifier: GPL-3.0-or-later
# GeckoHarbor Desktop Backup for Windows: what the backup engine, the window and the tray icon share.
# Settings, the live status file, the text the tray icon shows, the schedule and the tray autostart.
# Windows PowerShell 5.1 (no PowerShell 7 syntax).

$GhVersion = "1.8"
$GhApp = "GeckoHarbor Backup"
$GhDir = Join-Path $env:LOCALAPPDATA "GeckoHarbor\Backup"
$GhConfigFile = Join-Path $GhDir "config.json"
$GhStatusFile = Join-Path $GhDir "status.json"
$GhLogFile = Join-Path $GhDir "last.log"
$GhTaskName = "GeckoHarbor Desktop Backup"
$GhRunKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
$GhRunName = "GeckoHarbor Backup"
$GhDefaultSkip = @("desktop.ini", "thumbs.db", "~$*", "*.tmp", '$RECYCLE.BIN/', "System Volume Information/")
$GhUtf8 = New-Object System.Text.UTF8Encoding($false)
$GhLangFile = Join-Path $GhDir "language"
$GhHistoryFile = Join-Path $GhDir "history.jsonl"            # every backup and missed time (the Logs tab)
$GhSchedStateFile = Join-Path $GhDir "schedule-state.json"   # {"Handled": the latest scheduled time covered}
$GhRunNowFile = Join-Path $GhDir "run-now"                   # "Back up now" started the scheduled task
$GhCatchUpTask = "GeckoHarbor Desktop Backup (missed backups)"
$GhGrace = 20 * 60          # a scheduled backup starting later than this after its time was missed
$GhHistoryKeep = 500
$GhLogsDir = Join-Path $GhDir "logs"                         # each backup's full log, <started>.log (the Logs tab)
$GhLogsKeep = 30

# ------------------------------------------------------------------ language
# English is built in; a language pack is lang\<code>.json next to these scripts (English text -> translation,
# with {0}, {1} for the values). The choice is saved in %LOCALAPPDATA%\GeckoHarbor\Backup\language.
# The scripts themselves stay ASCII (Windows PowerShell 5.1); the packs are UTF-8.

$script:GhTr = New-Object System.Collections.Hashtable([StringComparer]::Ordinal)
$script:GhLang = "en"

function Get-GhLanguages {
    # @(@{Code; Name}), English first
    $out = @(@{ Code = "en"; Name = "English" })
    foreach ($f in (Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot "lang") -Filter "*.json" -ErrorAction SilentlyContinue | Sort-Object Name)) {
        if ($f.BaseName -notmatch '^[a-z]{2,3}$') { continue }
        try {
            $j = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json
            $name = if ($j._language) { "$($j._language)" } else { $f.BaseName }
            $out += @{ Code = $f.BaseName; Name = $name }
        } catch { }
    }
    return ,$out
}

function Get-GhChosenLanguage {
    # the saved choice, or $null before the first choice
    if (-not (Test-Path -LiteralPath $GhLangFile)) { return $null }
    $code = ([IO.File]::ReadAllText($GhLangFile)).Trim()
    if ($code -match '^[a-z]{2,3}$') { return $code }
    return $null
}

function Import-GhLanguage($code) {
    $script:GhTr = New-Object System.Collections.Hashtable([StringComparer]::Ordinal)
    $script:GhLang = "en"
    if (-not $code -or $code -eq "en") { return }
    $file = Join-Path (Join-Path $PSScriptRoot "lang") "$code.json"
    if (-not (Test-Path -LiteralPath $file)) { return }
    try {
        $j = [IO.File]::ReadAllText($file, [Text.Encoding]::UTF8) | ConvertFrom-Json
        foreach ($p in $j.PSObject.Properties) {
            if (-not $p.Name.StartsWith("_") -and $p.Value) { $script:GhTr[$p.Name] = "$($p.Value)" }
        }
        $script:GhLang = $code
    } catch { }
}

function Save-GhLanguage($code) {
    New-Item -ItemType Directory -Force -Path $GhDir | Out-Null
    [IO.File]::WriteAllText($GhLangFile, "$code", $GhUtf8)
    Import-GhLanguage $code
}

function T([string]$text) {
    # the text in the chosen language; {0}, {1}... are the other arguments
    $t = $script:GhTr[$text]
    if (-not $t) { $t = $text }
    for ($i = 0; $i -lt $args.Count; $i++) { $t = $t.Replace("{$i}", "$($args[$i])") }
    return $t
}

function N([int]$count, [string]$one, [string]$many) {
    if ($count -eq 1) { return (T $one $count) }
    return (T $many (Format-GhNumber $count))
}

function Get-GhCulture {
    $name = @{ en = "en-GB"; es = "es-ES"; de = "de-DE"; hi = "hi-IN" }[$script:GhLang]
    if (-not $name) { $name = $script:GhLang }
    try { return [Globalization.CultureInfo]::GetCultureInfo($name) } catch { return [Globalization.CultureInfo]::InvariantCulture }
}

function Format-GhNumber($v) {
    if ($null -eq $v) { $v = 0 }
    return ([int64]$v).ToString("N0", (Get-GhCulture))
}

function Get-GhFontName {
    # Segoe UI has no Devanagari; Nirmala UI (Windows 8 and later) does
    if ($script:GhLang -eq "hi") { return "Nirmala UI" }
    return "Segoe UI"
}

Import-GhLanguage (Get-GhChosenLanguage)

function ConvertTo-GhArray($x) {
    # ConvertFrom-Json gives $null, one object or an array; always an array here
    if ($null -eq $x) { return ,@() }
    return ,@($x)
}

function Get-GhConfig {
    if (-not (Test-Path -LiteralPath $GhConfigFile)) { return $null }
    try { $j = Get-Content -LiteralPath $GhConfigFile -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return $null }
    $c = @{
        Server = "$($j.Server)"; NasUser = "$($j.NasUser)"
        Folders = @(); Files = @(); Excludes = @()
        Schedule = "daily"; Time = "12:30"; EveryHours = 4; Mode = "sync"; CatchUp = $false
    }
    foreach ($f in (ConvertTo-GhArray $j.Folders)) {
        if ($f -is [string]) { $c.Folders += $f } elseif ($f.Path) { $c.Folders += "$($f.Path)" }   # 1.0 stored {Name, Path}
    }
    foreach ($f in (ConvertTo-GhArray $j.Files)) { $c.Files += "$f" }
    foreach ($f in (ConvertTo-GhArray $j.Excludes)) { $c.Excludes += "$f" }
    if ($j.Schedule) { $c.Schedule = "$($j.Schedule)" }
    if ($j.Time) { $c.Time = "$($j.Time)" }
    if ($j.EveryHours) { $c.EveryHours = [int]$j.EveryHours }
    if ("$($j.Mode)" -in @("add", "keep")) { $c.Mode = "$($j.Mode)" }      # sync: an exact copy (also for settings from before 1.5)
    if ($j.CatchUp -eq $true) { $c.CatchUp = $true }                        # missed backups: off unless chosen (also before 1.6)
    return $c
}

function Save-GhConfig($c) {
    New-Item -ItemType Directory -Force -Path $GhDir | Out-Null
    $o = [ordered]@{
        Server = $c.Server; NasUser = $c.NasUser
        Folders = @($c.Folders); Files = @($c.Files); Excludes = @($c.Excludes)
        Schedule = $c.Schedule; Time = $c.Time; EveryHours = [int]$c.EveryHours
        Mode = $(if ("$($c.Mode)" -in @("add", "keep")) { "$($c.Mode)" } else { "sync" }); CatchUp = [bool]$c.CatchUp
        Version = $GhVersion
    }
    $tmp = "$GhConfigFile.new"
    [IO.File]::WriteAllText($tmp, ($o | ConvertTo-Json -Depth 4), $GhUtf8)
    Move-Item -LiteralPath $tmp -Destination $GhConfigFile -Force
}

# how the files are copied (the same three on every client): keep = never overwrite, add = back up only, sync = keep in sync
function Get-GhModeName($m) {
    switch ($m) { "keep" { return (T "Never overwrite files") } "add" { return (T "Back up only") } default { return (T "Keep in sync") } }
}

# ------------------------------------------------------------------ the schedule, missed backups and the history

function Get-GhNow {
    if ($env:GH_NOW) { return [int64]$env:GH_NOW }            # for testing only
    return [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
}

function ConvertTo-GhUnix([datetime]$d) { return ([DateTimeOffset]$d).ToUnixTimeSeconds() }

function Get-GhPrevSlot($c, [int64]$now) {
    # the latest scheduled time at or before $now; $null for "Only when I click Back up now"
    if ($c.Schedule -eq "manual") { return $null }
    $t = [DateTimeOffset]::FromUnixTimeSeconds($now).LocalDateTime
    if ($c.Schedule -eq "hourly") {
        $every = [Math]::Max(1, [int]$c.EveryHours)
        return (ConvertTo-GhUnix ($t.Date.AddHours($t.Hour - ($t.Hour % $every))))
    }
    $hm = "$($c.Time)" -split ":"
    $d = $t.Date.AddHours([int]$hm[0]).AddMinutes([int]$hm[1])
    if ($d -gt $t) { $d = $d.AddDays(-1) }
    return (ConvertTo-GhUnix $d)
}

function Read-GhHandledFile {
    try {
        $j = Get-Content -LiteralPath $GhSchedStateFile -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json
        if ($null -ne $j.Handled) { return [int64]$j.Handled }
    } catch { }
    return $null
}

function Set-GhHandled($slot) {
    # the latest scheduled time covered, never backwards; kept across restarts
    if ($null -eq $slot) { return }
    $cur = Read-GhHandledFile
    if ($null -ne $cur -and $cur -ge [int64]$slot) { return }
    New-Item -ItemType Directory -Force -Path $GhDir | Out-Null
    $tmp = "$GhSchedStateFile.tmp"
    [IO.File]::WriteAllText($tmp, (@{ Handled = [int64]$slot } | ConvertTo-Json -Compress), $GhUtf8)
    Move-Item -LiteralPath $tmp -Destination $GhSchedStateFile -Force
}

function Get-GhHandled($c) {
    # the first time: the latest scheduled time now, so nothing from before is caught up
    $h = Read-GhHandledFile
    if ($null -eq $h) {
        $h = Get-GhPrevSlot $c (Get-GhNow)
        if ($null -eq $h) { $h = 0 }
        Set-GhHandled $h
    }
    return [int64]$h
}

function Save-GhRunLog($started, $parts) {
    # this backup's full log (last.log and the robocopy logs), kept as logs\<started>.log for the Logs tab; its name
    try {
        New-Item -ItemType Directory -Force -Path $GhLogsDir | Out-Null
        $name = "$started.log"
        $text = foreach ($p in $parts) { if (Test-Path -LiteralPath $p) { "== $(Split-Path $p -Leaf)"; Get-Content -LiteralPath $p -Raw -ErrorAction SilentlyContinue } }
        [IO.File]::WriteAllText((Join-Path $GhLogsDir $name), (($text | Where-Object { $_ }) -join "`r`n"), $GhUtf8)
        Get-ChildItem -LiteralPath $GhLogsDir -Filter "*.log" | Where-Object { $_.BaseName -match '^\d+$' } |
            Sort-Object { [int64]$_.BaseName } | Select-Object -SkipLast $GhLogsKeep | Remove-Item -Force -ErrorAction SilentlyContinue
        return $name
    } catch { return $null }
}

function Add-GhHistory($trigger, $result, $started, $finished, $files, $bytes, $errors, $message, $slot, $log = $null) {
    # one line for the Logs tab; the file keeps the newest $GhHistoryKeep lines
    try {
        New-Item -ItemType Directory -Force -Path $GhDir | Out-Null
        $o = [ordered]@{ device = $env:COMPUTERNAME; trigger = $trigger; result = $result; started = $started; finished = $finished
            files = [int64]$files; bytes = [int64]$bytes; errors = [int]$errors; message = "$message"; slot = $slot; log = $log }
        [IO.File]::AppendAllText($GhHistoryFile, (($o | ConvertTo-Json -Compress) + "`n"), $GhUtf8)
        $lines = [IO.File]::ReadAllLines($GhHistoryFile, $GhUtf8)
        if ($lines.Count -gt ($GhHistoryKeep + 50)) { [IO.File]::WriteAllLines($GhHistoryFile, [string[]]($lines | Select-Object -Last $GhHistoryKeep), $GhUtf8) }
    } catch { }
}

function Read-GhHistory($device) {
    # this computer's entries, newest first; throws when the file exists but can't be read
    $out = @()
    if (-not (Test-Path -LiteralPath $GhHistoryFile)) { return ,$out }
    foreach ($l in [IO.File]::ReadAllLines($GhHistoryFile, $GhUtf8)) {
        if (-not $l.Trim()) { continue }
        try { $e = $l | ConvertFrom-Json } catch { continue }          # a line cut short
        if ("$($e.device)" -eq $device) { $out += $e }
    }
    return ,@($out | Sort-Object -Descending -Property @{ Expression = { if ($_.finished) { [int64]$_.finished } elseif ($_.started) { [int64]$_.started } else { 0 } } })
}

function Get-GhShare($c) { return "\\$($c.Server)\Backup-$($c.NasUser)" }
function Get-GhTarget($c) { return (Join-Path (Get-GhShare $c) $env:COMPUTERNAME) }

function Get-GhFileTarget($path) {
    # where a single file goes under Files\: C:\Users\me\a.txt -> C\Users\me\a.txt; \\srv\sh\a.txt -> UNC\srv\sh\a.txt
    if ($path -match '^([A-Za-z]):\\(.*)$') { return "$($Matches[1])\$($Matches[2])" }
    if ($path -match '^\\\\(.*)$') { return "UNC\$($Matches[1])" }
    return ($path -replace '[:]', '')
}

function Test-GhPid($procId) {
    if (-not $procId) { return $false }
    return [bool](Get-Process -Id ([int]$procId) -ErrorAction SilentlyContinue)
}

function Get-GhStatus {
    if (-not (Test-Path -LiteralPath $GhStatusFile)) { return @{} }
    try { $j = Get-Content -LiteralPath $GhStatusFile -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return @{} }
    $s = @{}
    foreach ($p in $j.PSObject.Properties) { $s[$p.Name] = $p.Value }
    if (($s.state -eq "running" -or $s.state -eq "connecting") -and -not (Test-GhPid $s.pid)) {
        $s.state = "idle"; $s.result = "interrupted"; $s.message = (T "The last backup was interrupted")
    }
    return $s
}

function Write-GhStatus([hashtable]$s) {
    New-Item -ItemType Directory -Force -Path $GhDir | Out-Null
    $s.updated = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $s.pid = $PID
    $tmp = "$GhStatusFile.tmp"
    try {
        [IO.File]::WriteAllText($tmp, ($s | ConvertTo-Json -Compress), $GhUtf8)
        Move-Item -LiteralPath $tmp -Destination $GhStatusFile -Force
    } catch { }
}

function Format-GhWhen($unix) {
    # today at 12:30, yesterday at 12:30, tomorrow at 12:30, Tue 10 Nov at 12:30: in the chosen language
    if (-not $unix) { return (T "never") }
    $d = [DateTimeOffset]::FromUnixTimeSeconds([int64]$unix).LocalDateTime
    return (Format-GhDate $d)
}

function Format-GhDate([datetime]$d) {
    $today = (Get-Date).Date
    $hm = $d.ToString("HH:mm")
    if ($d.Date -eq $today) { return (T "today at {0}" $hm) }
    if ($d.Date -eq $today.AddDays(-1)) { return (T "yesterday at {0}" $hm) }
    if ($d.Date -eq $today.AddDays(1)) { return (T "tomorrow at {0}" $hm) }
    return (T "{0} at {1}" $d.ToString("ddd d MMM", (Get-GhCulture)) $hm)
}

function Get-GhWhat($c, [switch]$English) {
    # "2 folders and 1 file"; -English for the result the NAS shows
    $saved = $script:GhTr
    if ($English) { $script:GhTr = @{} }
    try {
        $parts = @()
        $nf = @($c.Folders).Count; $nfi = @($c.Files).Count
        if ($nf) { $parts += (N $nf "1 folder" "{0} folders") }
        if ($nfi) { $parts += (N $nfi "1 file" "{0} files") }
        if ($parts.Count -eq 2) { return (T "{0} and {1}" $parts[0] $parts[1]) }
        if ($parts.Count -eq 1) { return $parts[0] }
        return (T "nothing chosen yet")
    } finally { $script:GhTr = $saved }
}

function Get-GhScheduleText($c) {
    switch ($c.Schedule) {
        "manual" { return (T "Only when you click Back up now") }
        "hourly" { return (N ([int]$c.EveryHours) "every hour" "every {0} hours") }
        default { return (T "every day at {0}" $c.Time) }
    }
}

function Get-GhNextRun($c) {
    if (-not $c -or $c.Schedule -eq "manual") { return $null }
    try {
        $i = Get-ScheduledTask -TaskName $GhTaskName -ErrorAction Stop | Get-ScheduledTaskInfo
        if ($i.NextRunTime) { return (Format-GhDate $i.NextRunTime) }
    } catch { }
    return $null
}

function Get-GhItemName($item) {
    if ($item -eq "Files") { return (T "Files") }
    return $item
}

function Get-GhSummary($c, $s, $next) {
    # @{Level; Head; Lines}: for the window, the tray icon and its tooltip. Level: none, running, ok, warn, bad
    if (-not $c) { return @{ Level = "none"; Head = (T "Not set up yet"); Lines = @((T "Click to connect to your NAS")) } }
    if ($s.state -eq "connecting") { return @{ Level = "running"; Head = (T "Connecting to {0}..." $c.Server); Lines = @() } }
    if ($s.state -eq "running") {
        $msg = if ($s.message) { $s.message } else { T "Backing up" }
        $item = if ($s.item) { Get-GhItemName $s.item } else { "..." }
        return @{ Level = "running"; Head = (T "Backing up {0}" $item)
                  Lines = @((T "{0} ({1} of {2})" $msg $s.index $s.total), (T "{0} files copied so far, started {1}" (Format-GhNumber $s.files) (Format-GhWhen $s.started))) }
    }
    $sched = ""
    if ($next) { $sched = T "Next: {0}" $next } elseif ($c.Schedule -eq "manual") { $sched = T "Only when you click Back up now" }
    $fin = Format-GhWhen $s.finished
    switch ($s.result) {
        $null        { return @{ Level = "warn"; Head = (T "No backup yet"); Lines = @((Get-GhWhat $c), $sched) } }
        "ok"         { return @{ Level = "ok"; Head = (T "Backed up {0}" $fin)
                                 Lines = @((T "{0}, {1} files copied" (Get-GhWhat $c) (Format-GhNumber $s.files)), $sched) } }
        "partial"    { return @{ Level = "warn"; Head = (T "Last backup {0} was incomplete" $fin); Lines = @("$($s.message)", $sched) } }
        "unreachable" { return @{ Level = "warn"; Head = (T "The NAS wasn't reachable {0}" $fin)
                                  Lines = @((T "It is tried again at the next scheduled time."), $sched) } }
        "interrupted" { return @{ Level = "warn"; Head = (T "The last backup was interrupted"); Lines = @($sched) } }
        default      { return @{ Level = "bad"; Head = (T "The last backup failed {0}" $fin); Lines = @("$($s.message)", $sched) } }
    }
}

function Get-GhSuggestedLanguage {
    # what the language dialog preselects: the NAS's "language for new PCs" (DesktopClient\language.json, next to
    # this Windows folder when Install.cmd runs from the share), else the Windows display language, else English
    $codes = @(Get-GhLanguages | ForEach-Object { $_ } | ForEach-Object { $_.Code })
    $hint = Join-Path (Split-Path $PSScriptRoot -Parent) "language.json"
    try {
        if (Test-Path -LiteralPath $hint) {
            $c = "$(([IO.File]::ReadAllText($hint, [Text.Encoding]::UTF8) | ConvertFrom-Json).language)"
            if ($codes -contains $c) { return $c }
        }
    } catch { }
    try {
        $c = (Get-UICulture).TwoLetterISOLanguageName
        if ($codes -contains $c) { return $c }
    } catch { }
    return "en"
}

function Show-GhLanguageDialog([string]$preselect = "en") {
    # the language at install; returns the code, or $null if closed
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    [Windows.Forms.Application]::EnableVisualStyles()
    $langs = Get-GhLanguages
    $f = New-Object Windows.Forms.Form
    $f.Text = $GhApp; $f.FormBorderStyle = "FixedDialog"; $f.MaximizeBox = $false; $f.MinimizeBox = $false
    $f.StartPosition = "CenterScreen"; $f.ClientSize = New-Object Drawing.Size(380, 300); $f.TopMost = $true
    $f.Font = New-Object Drawing.Font("Segoe UI", 10)
    $ico = Join-Path $PSScriptRoot "GeckoHarbor.ico"
    if (Test-Path -LiteralPath $ico) { $f.Icon = New-Object Drawing.Icon($ico) }
    $head = New-Object Windows.Forms.Label; $head.Location = New-Object Drawing.Point(16, 14); $head.Size = New-Object Drawing.Size(350, 24)
    $head.Font = New-Object Drawing.Font("Segoe UI Semibold", 11); $head.Text = "Choose your language"
    $list = New-Object Windows.Forms.ListBox; $list.Location = New-Object Drawing.Point(16, 44); $list.Size = New-Object Drawing.Size(348, 150)
    $list.Font = New-Object Drawing.Font("Nirmala UI", 11)          # has Latin and Devanagari
    foreach ($l in $langs) { [void]$list.Items.Add($l.Name) }
    $note = New-Object Windows.Forms.Label; $note.Location = New-Object Drawing.Point(16, 204); $note.Size = New-Object Drawing.Size(350, 44)
    $ok = New-Object Windows.Forms.Button; $ok.Location = New-Object Drawing.Point(254, 256); $ok.Size = New-Object Drawing.Size(110, 32)
    $ok.DialogResult = "OK"; $f.AcceptButton = $ok
    $f.Controls.AddRange(@($head, $list, $note, $ok))
    $list.Tag = @{ Langs = $langs; Head = $head; Note = $note; Ok = $ok }
    $list.Add_SelectedIndexChanged({
        param($s, $e)
        # the dialog's own text in the language being chosen
        $t = $s.Tag
        Import-GhLanguage $t.Langs[[Math]::Max($s.SelectedIndex, 0)].Code
        $t.Head.Text = T "Choose your language"
        $t.Note.Text = T "You can change it later at the bottom of the GeckoHarbor Backup window."
        $t.Ok.Text = T "Continue"
    })
    $list.Add_DoubleClick({ param($s, $e) $s.FindForm().DialogResult = "OK" })
    $list.SelectedIndex = [Math]::Max([Array]::IndexOf(@($langs | ForEach-Object { $_.Code }), $preselect), 0)
    $r = $f.ShowDialog()
    $code = $langs[[Math]::Max($list.SelectedIndex, 0)].Code
    $f.Dispose()
    if ($r -eq "OK") { return $code }
    return $null
}

function Get-GhTooltip($sum) {
    # the tray tooltip: Windows allows 127 characters
    $t = (@($GhApp, $sum.Head) + @($sum.Lines | Where-Object { $_ })) -join "`n"
    if ($t.Length -gt 127) { $t = $t.Substring(0, 124) + "..." }
    return $t
}

function Set-GhSchedule($c) {
    $script = Join-Path $GhDir "GeckoHarbor-Backup.ps1"
    # -Scheduled: a late start (after the PC was off or asleep) counts as a missed backup
    $action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$script`" -Run -Scheduled"
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -ExecutionTimeLimit (New-TimeSpan -Hours 12) -MultipleInstances IgnoreNew
    # a task of this user, only while signed in, so it can use the NAS password in Credential Manager
    $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited
    $p = @{ TaskName = $GhTaskName; Action = $action; Settings = $settings; Principal = $principal; Force = $true }
    switch ($c.Schedule) {
        "manual" { }                                              # no trigger: runs only when started (Back up now)
        "hourly" { $p.Trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).Date -RepetitionInterval (New-TimeSpan -Hours ([int]$c.EveryHours)) }
        default  { $p.Trigger = New-ScheduledTaskTrigger -Daily -At $c.Time }
    }
    Register-ScheduledTask @p | Out-Null
    # missed backups: a second task looks after sign-in and every 10 minutes, only while chosen
    if ($c.CatchUp -and $c.Schedule -ne "manual") {
        $ca = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$script`" -CatchUp"
        $ct = @((New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"),
                (New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 10)))
        Register-ScheduledTask -TaskName $GhCatchUpTask -Action $ca -Trigger $ct -Settings $settings -Principal $principal -Force | Out-Null
    } else {
        Unregister-ScheduledTask -TaskName $GhCatchUpTask -Confirm:$false -ErrorAction SilentlyContinue
    }
}

function Set-GhTrayAutostart([bool]$on) {
    if ($on) {
        $app = Join-Path $GhDir "GeckoHarbor-Backup-App.ps1"
        Set-ItemProperty -Path $GhRunKey -Name $GhRunName -Value "powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$app`" -Tray"
    } else {
        Remove-ItemProperty -Path $GhRunKey -Name $GhRunName -ErrorAction SilentlyContinue
    }
}

function Test-GhTrayAutostart {
    return [bool](Get-ItemProperty -Path $GhRunKey -Name $GhRunName -ErrorAction SilentlyContinue)
}
