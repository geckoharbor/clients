# SPDX-License-Identifier: GPL-3.0-or-later
# GeckoHarbor Desktop Backup client for Windows 10 and 11 (Windows PowerShell 5.1): the backup engine.
#
#   Install.cmd                       (double-click) install for this Windows user, then set it up in the window
#   GeckoHarbor-Backup.ps1 -Run       back up now
#   GeckoHarbor-Backup.ps1 -Run -Scheduled   the scheduled task (also "Back up now", which leaves a run-now file)
#   GeckoHarbor-Backup.ps1 -CatchUp   the missed-backups task: a missed backup, when chosen and the NAS is reachable
#   GeckoHarbor-Backup.ps1 -Status    settings and the last result
#   Uninstall.cmd                     remove it (backups on the NAS stay)
#
# Folders are copied with robocopy into \\<NAS>\Backup-<NAS user>\<computer name>\<folder>, single files into
# ...\<computer name>\Files\<drive>\<path>, and kept an exact copy. While it runs, status.json in
# %LOCALAPPDATA%\GeckoHarbor\Backup says how far it is (the tray icon shows it). After each completed
# backup the NAS keeps a read-only version, which Windows shows under "Previous versions" on the share.
# Missed backups: a scheduled time that passed while the PC was off, asleep or offline is caught up once when
# "Automatically run missed backups" is on (CatchUp), as soon as the NAS is reachable; several give one backup and
# a regular backup that is due covers them. Off (the default): only noted in history.jsonl (the Logs tab).

[CmdletBinding()]
param([switch]$Install, [switch]$Run, [switch]$Scheduled, [switch]$CatchUp, [switch]$Status, [switch]$Uninstall)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "GeckoHarbor-Backup-Common.ps1")
$ClientFiles = @("GeckoHarbor-Backup.ps1", "GeckoHarbor-Backup-Common.ps1", "GeckoHarbor-Backup-App.ps1", "GeckoHarbor.ico")

function Fail($text) { Write-Host ""; Write-Host $text -ForegroundColor Red; exit 1 }

function Write-NasStatus($c, $target, $result, $started, $finished, $files, $bytes, $errors, $message) {
    # the result the NAS shows in Desktop Backup and Health
    $os = (Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue).Caption
    $what = @($c.Folders | ForEach-Object { Split-Path $_ -Leaf })
    if (@($c.Files).Count) { $what += "Files ($(@($c.Files).Count))" }
    $obj = [ordered]@{
        client = "windows"; client_version = $GhVersion; os = "$os"; device = $env:COMPUTERNAME; user = $env:USERNAME
        result = $result; started = $started; finished = $finished
        files_copied = $files; bytes = $bytes; errors = $errors; message = $message; folders = $what; mode = "$($c.Mode)"
    }
    try {
        $tmp = Join-Path $target ".geckoharbor-backup.json.tmp"
        [IO.File]::WriteAllText($tmp, ($obj | ConvertTo-Json -Compress), $GhUtf8)
        Move-Item -LiteralPath $tmp -Destination (Join-Path $target ".geckoharbor-backup.json") -Force
    } catch { }
}

# ------------------------------------------------------------------ install

function Stop-GhApp {
    # the window and tray icon of this user (a backup that is running is the scheduled task, not this: it isn't touched)
    $procs = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like "*GeckoHarbor-Backup-App.ps1*" -and $_.ProcessId -ne $PID })
    if ($procs.Count) {
        Write-Host "Closing GeckoHarbor Backup before the update..."
        $procs | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
        Start-Sleep -Seconds 2
    }
}

function Do-Install {
    Write-Host "Installing GeckoHarbor Backup for $env:USERNAME..." -ForegroundColor Cyan
    Stop-GhApp                                   # an update: the new files replace ones the old window isn't using
    New-Item -ItemType Directory -Force -Path $GhDir | Out-Null
    foreach ($f in $ClientFiles) {
        $src = Join-Path $PSScriptRoot $f
        if (-not (Test-Path -LiteralPath $src)) { Fail "$f is missing next to this script; copy the whole Windows folder." }
        Copy-Item -LiteralPath $src -Destination (Join-Path $GhDir $f) -Force
    }
    # the language packs, and the language: chosen once, at the first install (English is preselected)
    $langDir = Join-Path $GhDir "lang"
    New-Item -ItemType Directory -Force -Path $langDir | Out-Null
    Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot "lang") -Filter "*.json" -ErrorAction SilentlyContinue |
        ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $langDir -Force }
    if (-not (Get-GhChosenLanguage)) {
        Write-Host "Choose your language in the window that opened..."
        $code = Show-GhLanguageDialog (Get-GhSuggestedLanguage)
        if (-not $code) { $code = "en" }
        Save-GhLanguage $code
    }
    # Start menu entry for the window
    $app = Join-Path $GhDir "GeckoHarbor-Backup-App.ps1"
    $menu = Join-Path ([Environment]::GetFolderPath("Programs")) "GeckoHarbor Backup.lnk"
    $sh = New-Object -ComObject WScript.Shell
    $lnk = $sh.CreateShortcut($menu)
    $lnk.TargetPath = "powershell.exe"
    $lnk.Arguments = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$app`""
    $lnk.IconLocation = (Join-Path $GhDir "GeckoHarbor.ico")
    $lnk.Description = "Choose folders and files to back up to your GeckoHarbor NAS"
    $lnk.WindowStyle = 7
    $lnk.Save()
    Set-GhTrayAutostart $true
    # an existing 1.0 setup keeps working: re-register its task with the new engine
    $c = Get-GhConfig
    if ($c) { Set-GhSchedule $c }
    Write-Host "Installed. Opening GeckoHarbor Backup..." -ForegroundColor Green
    Start-Process powershell.exe -ArgumentList "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$app`"" -WindowStyle Hidden
}

# ------------------------------------------------------------------ backup

function Invoke-Robocopy($src, $dest, $skipFiles, $skipDirs, $log, [ref]$live, $mode) {
    # sync: /MIR (deletes in the copy what is gone here); add: /E (new and changed, never deletes);
    # keep: /E without changed, newer or older files (only files the NAS doesn't have yet)
    $how = switch ($mode) { "keep" { @("/E", "/XC", "/XN", "/XO") } "add" { @("/E") } default { @("/MIR") } }
    $rargs = @($src, $dest) + $how + @("/FFT", "/XJ", "/R:1", "/W:2", "/MT:8", "/COPY:DAT", "/DCOPY:T", "/NP", "/NDL", "/BYTES", "/TEE", "/UNILOG:$log")
    if ($skipFiles.Count) { $rargs += "/XF"; $rargs += $skipFiles }
    if ($skipDirs.Count) { $rargs += "/XD"; $rargs += $skipDirs }
    $last = Get-Date
    # count copied files as robocopy lists them ("<tab>size<tab>path"), for the tray icon
    & robocopy.exe @rargs | ForEach-Object {
        if ($_ -match '\t\s*\d+\t(.+[^\\])$') {
            $live.Value.files++
            if (((Get-Date) - $last).TotalSeconds -ge 1) {
                $last = Get-Date
                $live.Value.message = T "Copying {0}" (Split-Path $Matches[1] -Leaf)
                Write-GhStatus $live.Value
            }
        }
    }
    $rc = $LASTEXITCODE
    # the real numbers from the summary: "Files : total copied skipped mismatch FAILED extras" (and "Bytes : ...")
    $copied = 0; $bytes = 0
    foreach ($m in (Get-Content -LiteralPath $log -ErrorAction SilentlyContinue | Select-String -Pattern '^\s*(Files|Bytes)\s*:\s*([\d\s]+)$')) {
        $n = $m.Matches[0].Groups[2].Value.Trim() -split '\s+'
        if ($n.Count -ge 5) { if ($m.Matches[0].Groups[1].Value -eq "Files") { $copied += [int64]$n[1] } else { $bytes += [int64]$n[1] } }
    }
    return @{ rc = $rc; copied = $copied; bytes = $bytes }
}

function Do-Run([string]$trigger = "manual") {
    $c = Get-GhConfig
    if (-not $c) { Fail "GeckoHarbor Backup isn't set up. Open GeckoHarbor Backup from the Start menu." }
    if (-not (@($c.Folders).Count + @($c.Files).Count)) { Fail "Nothing to back up: choose folders or files in GeckoHarbor Backup." }
    New-Item -ItemType Directory -Force -Path $GhDir | Out-Null
    # one backup at a time (the scheduled and the missed-backups task are two tasks)
    try { $script:GhLock = [IO.File]::Open((Join-Path $GhDir "lock"), "OpenOrCreate", "ReadWrite", "None") }
    catch {
        if ($trigger -eq "manual") { Fail "A backup is already running." }
        exit 0                                       # scheduled or missed: the running backup covers it
    }
    $slot = Get-GhPrevSlot $c (Get-GhNow)            # the scheduled time this backup covers when it completes
    $share = Get-GhShare $c
    $target = Get-GhTarget $c
    $started = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $total = @($c.Folders).Count + $(if (@($c.Files).Count) { 1 } else { 0 })
    $st = @{ state = "connecting"; item = ""; index = 0; total = $total; files = 0; bytes = 0; errors = 0; message = (T "Connecting to {0}" $c.Server); started = $started; result = $null; finished = $null }
    Write-GhStatus $st
    "GeckoHarbor Backup $GhVersion on $env:COMPUTERNAME, $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), started by: $trigger, to $share ($($c.Mode))" | Out-File $GhLogFile -Encoding utf8
    Get-ChildItem -LiteralPath $GhDir -Filter "robocopy-*.log" -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue   # this backup's only

    $reachable = $false
    for ($i = 0; $i -lt 6; $i++) {             # after sleep or at sign-in the network can take a moment
        if (Test-Path $share) { $reachable = $true; break }
        Start-Sleep -Seconds 10
    }
    if (-not $reachable) {
        "The NAS share $share isn't reachable." | Out-File $GhLogFile -Append -Encoding utf8
        $st.state = "idle"; $st.result = "unreachable"; $st.finished = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds(); $st.message = (T "The NAS {0} wasn't reachable" $c.Server)
        Write-GhStatus $st
        Add-GhHistory $trigger "unreachable" $started $st.finished 0 0 0 $st.message $slot (Save-GhRunLog $started @($GhLogFile))
        exit 2
    }
    New-Item -ItemType Directory -Force -Path $target | Out-Null
    Write-NasStatus $c $target "running" $started $null 0 0 0 "Backing up"

    $skipFiles = @($GhDefaultSkip | Where-Object { -not $_.EndsWith("/") }) + @($c.Excludes | Where-Object { -not $_.EndsWith("/") })
    $skipDirs = @($GhDefaultSkip | Where-Object { $_.EndsWith("/") } | ForEach-Object { $_.TrimEnd("/") }) + @($c.Excludes | Where-Object { $_.EndsWith("/") } | ForEach-Object { $_.TrimEnd("/") })
    $failed = $false; $message = ""; $lmessage = ""; $skipped = @(); $copied = 0; $bytes = 0
    $st.state = "running"
    foreach ($f in $c.Folders) {
        $name = Split-Path $f -Leaf
        $st.index++; $st.item = $name; $st.message = (T "Backing up {0}" $name)
        Write-GhStatus $st
        if (-not (Test-Path -LiteralPath $f -PathType Container)) {
            # never mirror a missing folder: that would empty its copy on the NAS
            $skipped += $name; $st.errors++; continue
        }
        $log = Join-Path $GhDir "robocopy-$name.log"
        $r = Invoke-Robocopy $f (Join-Path $target $name) $skipFiles $skipDirs $log ([ref]$st) $c.Mode
        $copied += $r.copied; $bytes += $r.bytes
        "== ${f}: robocopy exit code $($r.rc)" | Out-File $GhLogFile -Append -Encoding utf8
        if ($r.rc -ge 16) { $failed = $true; $message = "robocopy couldn't run for $name (code $($r.rc))"; $lmessage = (T "robocopy couldn't run for {0} (code {1})" $name $r.rc); break }
        elseif ($r.rc -ge 8) { $st.errors++ }          # some files couldn't be copied (in use or no access)
    }
    if (-not $failed -and @($c.Files).Count) {
        # single files: under Files\ with their full path (two notes.txt don't collide), kept in step with the list
        $st.index++; $st.item = "Files"; $st.message = (N @($c.Files).Count "Backing up 1 file" "Backing up {0} files")
        Write-GhStatus $st
        $root = Join-Path $target "Files"
        $keep = @{}
        foreach ($p in $c.Files) {
            $rel = Get-GhFileTarget $p
            $keep[$rel.ToLowerInvariant()] = $true                 # a missing file keeps its copy too
            if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { $skipped += (Split-Path $p -Leaf); $st.errors++; continue }
            $dst = Join-Path $root $rel
            try {
                $s = Get-Item -LiteralPath $p
                $d = Get-Item -LiteralPath $dst -ErrorAction SilentlyContinue
                $changed = $d -and ($d.Length -ne $s.Length -or [Math]::Abs(($d.LastWriteTimeUtc - $s.LastWriteTimeUtc).TotalSeconds) -gt 2)
                if (-not $d -or ($changed -and $c.Mode -ne "keep")) {          # keep: the NAS's copy stays
                    New-Item -ItemType Directory -Force -Path (Split-Path $dst -Parent) | Out-Null
                    Copy-Item -LiteralPath $p -Destination $dst -Force       # keeps the file's time
                    $copied++; $bytes += $s.Length; $st.files++
                }
            } catch { $st.errors++; "Couldn't copy ${p}: $_" | Out-File $GhLogFile -Append -Encoding utf8 }
        }
        if ($c.Mode -eq "sync" -and (Test-Path -LiteralPath $root)) {   # files taken off the list: remove their copies
            foreach ($x in (Get-ChildItem -LiteralPath $root -Recurse -File -Force)) {
                $rel = $x.FullName.Substring($root.Length + 1).ToLowerInvariant()
                if (-not $keep.ContainsKey($rel)) { Remove-Item -LiteralPath $x.FullName -Force -ErrorAction SilentlyContinue }
            }
            Get-ChildItem -LiteralPath $root -Recurse -Directory -Force | Sort-Object { $_.FullName.Length } -Descending |
                Where-Object { -not (Get-ChildItem -LiteralPath $_.FullName -Force) } | Remove-Item -Force -ErrorAction SilentlyContinue
        }
    }
    $finished = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    # $message: English, for the NAS; $lmessage: in the chosen language, for the tray icon and the window
    if ($failed) { $result = "failed" }
    elseif ($st.errors -gt 0) {
        $result = "partial"; $message = "Some files weren't copied (in use or no access)"
        $lmessage = T "Some files weren't copied (in use or no access)"
        if ($skipped.Count) { $message += "; missing: $($skipped -join ', ')"; $lmessage += (T "; missing: {0}" ($skipped -join ', ')) }
    } else { $result = "ok"; $message = "Backed up $(Get-GhWhat $c -English)"; $lmessage = (T "Backup complete: {0}" (Get-GhWhat $c)) }
    Write-NasStatus $c $target $result $started $finished $copied $bytes $st.errors $message
    $st.state = "idle"; $st.result = $result; $st.finished = $finished; $st.message = $(if ($lmessage) { $lmessage } else { $message }); $st.files = $copied; $st.bytes = $bytes; $st.item = ""
    Write-GhStatus $st
    "$result : $message ($copied files, $bytes bytes copied)" | Out-File $GhLogFile -Append -Encoding utf8
    $parts = @($GhLogFile) + @(Get-ChildItem -LiteralPath $GhDir -Filter "robocopy-*.log" -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object { $_.FullName })
    Add-GhHistory $trigger $result $started $finished $copied $bytes $st.errors $st.message $slot (Save-GhRunLog $started $parts)
    if ($result -ne "failed") { Set-GhHandled $slot }   # it copied (even partly): it covers the times up to its start
    Write-Host "$result : $message ($copied files, $bytes bytes copied)"
    if ($failed) { exit 1 }
}

function Test-GhRunNow {
    # "Back up now" starts the scheduled task too, and leaves the time in run-now just before
    try {
        $t = [int64]((Get-Content -LiteralPath $GhRunNowFile -Raw -ErrorAction Stop).Trim())
        Remove-Item -LiteralPath $GhRunNowFile -Force -ErrorAction SilentlyContinue
        return (((Get-GhNow) - $t) -lt 300)
    } catch { return $false }
}

function Invoke-GhMissed($c, $prev) {
    # a scheduled time passed without a backup: catch it up, or only note it
    if ($c.CatchUp) { Do-Run "catch-up"; return }
    $at = [DateTimeOffset]::FromUnixTimeSeconds($prev).LocalDateTime.ToString("yyyy-MM-dd HH:mm")
    Add-GhHistory "missed" "skipped" $null (Get-GhNow) 0 0 0 (T "The backup due at {0} didn't run (this computer was off, asleep or offline). Automatically run missed backups is off." $at) $prev
    Set-GhHandled $prev
}

function Do-Scheduled {
    if (Test-GhRunNow) { Do-Run "manual"; return }
    $c = Get-GhConfig
    if (-not $c) { Fail "GeckoHarbor Backup isn't set up. Open GeckoHarbor Backup from the Start menu." }
    $now = Get-GhNow
    $prev = Get-GhPrevSlot $c $now
    if ($null -eq $prev) { Do-Run "manual"; return }  # no schedule: started by hand
    $handled = Get-GhHandled $c
    if (($now - $prev) -le $GhGrace) { Do-Run "scheduled"; return }   # on time (it covers missed ones too)
    if ($prev -le $handled) { return }                                 # already covered
    Invoke-GhMissed $c $prev
}

function Do-CatchUp {
    $c = Get-GhConfig
    if (-not $c -or -not $c.CatchUp) { return }
    if (-not (@($c.Folders).Count + @($c.Files).Count)) { return }
    $now = Get-GhNow
    $prev = Get-GhPrevSlot $c $now
    if ($null -eq $prev) { return }
    if ($prev -le (Get-GhHandled $c)) { return }       # nothing missed
    if (($now - $prev) -le $GhGrace) { return }        # the regular backup is due now: it covers the missed ones
    if (-not (Test-Path (Get-GhShare $c))) { return }  # not reachable yet: tried again in 10 minutes
    Do-Run "catch-up"
}

function Do-Status {
    $c = Get-GhConfig
    if (-not $c) { Fail "Not set up." }
    $sum = Get-GhSummary $c (Get-GhStatus) (Get-GhNextRun $c)
    Write-Host "GeckoHarbor Desktop Backup $GhVersion"
    Write-Host "NAS share: $(Get-GhShare $c) (as $($c.NasUser))"
    Write-Host "This PC:   $env:COMPUTERNAME"
    $c.Folders | ForEach-Object { Write-Host "Folder:    $_" }
    $c.Files | ForEach-Object { Write-Host "File:      $_" }
    Write-Host "When:      $(Get-GhScheduleText $c)"
    Write-Host "Missed:    $(if ($c.CatchUp) { 'run automatically' } else { 'not run (noted in the history)' })"
    Write-Host "$($sum.Head)"; $sum.Lines | Where-Object { $_ } | ForEach-Object { Write-Host "  $_" }
}

function Do-Uninstall {
    $c = Get-GhConfig
    Unregister-ScheduledTask -TaskName $GhTaskName -Confirm:$false -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $GhCatchUpTask -Confirm:$false -ErrorAction SilentlyContinue
    Set-GhTrayAutostart $false
    if ($c) { cmdkey /delete:$($c.Server) | Out-Null }
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like "*GeckoHarbor-Backup-App.ps1*" } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath (Join-Path ([Environment]::GetFolderPath("Programs")) "GeckoHarbor Backup.lnk") -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $GhDir -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "GeckoHarbor Backup is removed. Your backups and their versions stay on the NAS."
}

if ($Install) { Do-Install }
elseif ($Run -and $Scheduled) { Do-Scheduled }
elseif ($Run) { Do-Run "manual" }
elseif ($CatchUp) { Do-CatchUp }
elseif ($Status) { Do-Status }
elseif ($Uninstall) { Do-Uninstall }
else { Get-Content $PSCommandPath | Select-Object -Skip 1 -First 18 | ForEach-Object { $_ -replace '^# ?', '' } }
