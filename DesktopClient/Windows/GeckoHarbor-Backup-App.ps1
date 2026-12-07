# SPDX-License-Identifier: GPL-3.0-or-later
# GeckoHarbor Backup for Windows: the window and the tray icon (Windows PowerShell 5.1, Windows Forms).
#
#   GeckoHarbor-Backup-App.ps1          open the window (or show it, if the tray icon is already running)
#   GeckoHarbor-Backup-App.ps1 -Tray    only the tray icon (started at sign-in)
#
# The window chooses what to back up (folders and single files), what to skip, when to back up and the NAS
# connection. The tray icon's colour shows the state of the backup; hovering over it shows what's happening
# right now, the last result and the next backup. The backup itself is GeckoHarbor-Backup.ps1 -Run, started
# by the scheduled task; it writes status.json, which this reads.

param([switch]$Tray)

. (Join-Path $PSScriptRoot "GeckoHarbor-Backup-Common.ps1")
# a failing command in a click handler is reported, it doesn't end the program
$ErrorActionPreference = "Continue"
$script:Filling = $false
$script:ui = $null
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Namespace GeckoHarbor -Name Native -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
[DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr hIcon);
'@
[GeckoHarbor.Native]::ShowWindow([GeckoHarbor.Native]::GetConsoleWindow(), 0) | Out-Null   # no console window
[GeckoHarbor.Native]::SetProcessDPIAware() | Out-Null
[Windows.Forms.Application]::EnableVisualStyles()

# one instance per user: a second start asks the running one to show its window
$created = $false
$mutex = New-Object Threading.Mutex($true, "Local\GeckoHarbor-Backup-App", [ref]$created)
$showEvent = New-Object Threading.EventWaitHandle($false, [Threading.EventResetMode]::AutoReset, "Local\GeckoHarbor-Backup-Show")
if (-not $created) {
    if (-not $Tray) { $showEvent.Set() | Out-Null }
    exit 0
}

$Colors = @{ ok = "#2e9d5b"; running = "#2f7fd8"; warn = "#d99a16"; bad = "#d33c3c"; none = "#8a9599" }
$IconFile = Join-Path $PSScriptRoot "GeckoHarbor.ico"
$BaseIcon = if (Test-Path -LiteralPath $IconFile) { New-Object Drawing.Icon($IconFile, 32, 32) } else { [Drawing.SystemIcons]::Application }
$script:IconHandle = [IntPtr]::Zero

function New-BadgeIcon($level, $phase) {
    $bmp = New-Object Drawing.Bitmap(32, 32)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = "AntiAlias"
    $g.DrawIcon($BaseIcon, (New-Object Drawing.Rectangle(0, 0, 32, 32)))
    $r = if ($level -eq "running" -and ($phase % 2)) { 7 } else { 6 }
    $brush = New-Object Drawing.SolidBrush([Drawing.ColorTranslator]::FromHtml($Colors[$level]))
    $g.FillEllipse([Drawing.Brushes]::White, 31 - 2 * $r - 3, 31 - 2 * $r - 3, 2 * $r + 4, 2 * $r + 4)
    $g.FillEllipse($brush, 31 - 2 * $r - 1, 31 - 2 * $r - 1, 2 * $r, 2 * $r)
    $g.Dispose()
    $h = $bmp.GetHicon()
    $bmp.Dispose()
    $icon = [Drawing.Icon]::FromHandle($h)
    if ($script:IconHandle -ne [IntPtr]::Zero) { [GeckoHarbor.Native]::DestroyIcon($script:IconHandle) | Out-Null }
    $script:IconHandle = $h
    return $icon
}

function Set-TrayText($ni, $text) {
    # NotifyIcon.Text stops at 63 characters in .NET Framework; Windows itself allows 127
    $flags = [Reflection.BindingFlags]"NonPublic, Instance"
    $t = [Windows.Forms.NotifyIcon]
    $t.GetField("text", $flags).SetValue($ni, $text)
    if ($t.GetField("added", $flags).GetValue($ni)) { $t.GetMethod("UpdateIcon", $flags).Invoke($ni, @($true)) | Out-Null }
}

function Ask($title, $text, $yes = "OK") {
    $r = [Windows.Forms.MessageBox]::Show("$title`n`n$text", $GhApp, "OKCancel", "Question", "Button2")
    return $r -eq "OK"
}
function Say($text, $icon = "Information") { [Windows.Forms.MessageBox]::Show($text, $GhApp, "OK", $icon) | Out-Null }

function Get-UsualFolders {
    $o = [ordered]@{
        "Documents" = [Environment]::GetFolderPath("MyDocuments"); "Pictures" = [Environment]::GetFolderPath("MyPictures")
        "Music" = [Environment]::GetFolderPath("MyMusic"); "Videos" = [Environment]::GetFolderPath("MyVideos")
        "Desktop" = [Environment]::GetFolderPath("Desktop")
    }
    try { $dl = (New-Object -ComObject Shell.Application).NameSpace("shell:Downloads").Self.Path; if ($dl) { $o["Downloads"] = $dl } } catch { }
    return $o
}

function Start-Backup {
    $c = Get-GhConfig
    if (-not $c) { Show-Window; return }
    try {
        New-Item -ItemType Directory -Force -Path $GhDir | Out-Null
        [IO.File]::WriteAllText($GhRunNowFile, "$(Get-GhNow)", $GhUtf8)     # so the task knows it was started by hand
        Start-ScheduledTask -TaskName $GhTaskName
    } catch {
        Remove-Item -LiteralPath $GhRunNowFile -Force -ErrorAction SilentlyContinue
        $engine = Join-Path $PSScriptRoot "GeckoHarbor-Backup.ps1"
        Start-Process powershell.exe -ArgumentList "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$engine`" -Run" -WindowStyle Hidden
    }
    if ($script:Tray) { $script:Tray.ShowBalloonTip(4000, (T "Backing up"), (T "to {0}" (Get-GhShare $c)), "Info") }
}

function Open-Backups {
    $c = Get-GhConfig
    if ($c) { Start-Process explorer.exe (Get-GhTarget $c) }
}

# Earlier versions: the NAS shares them read-only (\\NAS\Backup-<user>-versions, one folder per version);
# File Explorer opens it with the saved credentials. Right-click > Previous Versions on the backup share works too.
function Open-Versions {
    $c = Get-GhConfig
    if (-not $c) { return }
    $v = (Get-GhShare $c) + "-versions"
    if (Test-Path -LiteralPath $v) {
        Start-Process explorer.exe $v
    } else {
        [void][Windows.Forms.MessageBox]::Show((T "The NAS has no share of earlier versions yet. Update the NAS to GeckoHarbor 0.5.14 or newer; the versions appear after the next backup."), $GhApp, "OK", "Information")
    }
}

# ------------------------------------------------------------------ the window

$script:Form = $null

function New-Window {
    $f = New-Object Windows.Forms.Form
    $f.Text = $GhApp
    $f.Icon = $BaseIcon
    $f.Size = New-Object Drawing.Size(820, 660)
    $f.MinimumSize = New-Object Drawing.Size(600, 520)
    $f.StartPosition = "CenterScreen"
    $f.Font = New-Object Drawing.Font((Get-GhFontName), 9)
    $f.AutoScaleMode = "Dpi"
    # event handlers run after this function has returned, so everything they use lives in script scope
    $script:ui = @{}
    $ui = $script:ui

    $root = New-Object Windows.Forms.TableLayoutPanel
    $root.Dock = "Fill"; $root.Padding = New-Object Windows.Forms.Padding(14); $root.RowCount = 3; $root.ColumnCount = 1
    [void]$root.RowStyles.Add((New-Object Windows.Forms.RowStyle("AutoSize")))
    [void]$root.RowStyles.Add((New-Object Windows.Forms.RowStyle("Percent", 100)))
    [void]$root.RowStyles.Add((New-Object Windows.Forms.RowStyle("AutoSize")))
    $f.Controls.Add($root)

    # status card
    $card = New-Object Windows.Forms.TableLayoutPanel
    $card.Dock = "Fill"; $card.AutoSize = $true; $card.ColumnCount = 3; $card.RowCount = 3
    $card.BackColor = [Drawing.Color]::White; $card.Padding = New-Object Windows.Forms.Padding(10); $card.Margin = New-Object Windows.Forms.Padding(0, 0, 0, 10)
    [void]$card.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle("AutoSize")))
    [void]$card.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle("Percent", 100)))
    [void]$card.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle("AutoSize")))
    $ui.icon = New-Object Windows.Forms.PictureBox; $ui.icon.Size = New-Object Drawing.Size(40, 40); $ui.icon.SizeMode = "Zoom"
    $ui.head = New-Object Windows.Forms.Label; $ui.head.AutoSize = $true; $ui.head.Font = New-Object Drawing.Font((Get-GhFontName), 12, [Drawing.FontStyle]::Bold)
    $ui.detail = New-Object Windows.Forms.Label; $ui.detail.AutoSize = $true; $ui.detail.MaximumSize = New-Object Drawing.Size(520, 0)
    $ui.bar = New-Object Windows.Forms.ProgressBar; $ui.bar.Dock = "Fill"; $ui.bar.Height = 18; $ui.bar.Visible = $false
    $btns = New-Object Windows.Forms.FlowLayoutPanel; $btns.FlowDirection = "TopDown"; $btns.AutoSize = $true
    $ui.now = New-Object Windows.Forms.Button; $ui.now.Text = (T "Back up now"); $ui.now.AutoSize = $true; $ui.now.MinimumSize = New-Object Drawing.Size(150, 0); $ui.now.Add_Click({ Start-Backup })
    $ui.open = New-Object Windows.Forms.Button; $ui.open.Text = (T "Open my backups"); $ui.open.AutoSize = $true; $ui.open.MinimumSize = New-Object Drawing.Size(150, 0); $ui.open.Add_Click({ Open-Backups })
    $ui.restore = New-Object Windows.Forms.Button; $ui.restore.Text = (T "Restore files..."); $ui.restore.AutoSize = $true; $ui.restore.MinimumSize = New-Object Drawing.Size(150, 0); $ui.restore.Add_Click({ Open-Versions })
    $btns.Controls.AddRange(@($ui.now, $ui.open, $ui.restore))
    $card.Controls.Add($ui.icon, 0, 0); $card.SetRowSpan($ui.icon, 2)
    $card.Controls.Add($ui.head, 1, 0); $card.Controls.Add($ui.detail, 1, 1); $card.Controls.Add($ui.bar, 1, 2)
    $card.Controls.Add($btns, 2, 0); $card.SetRowSpan($btns, 3)
    $root.Controls.Add($card, 0, 0)

    $tabs = New-Object Windows.Forms.TabControl; $tabs.Dock = "Fill"; $ui.tabs = $tabs
    $root.Controls.Add($tabs, 0, 1)

    # --- what to back up
    $tWhat = New-Object Windows.Forms.TabPage; $tWhat.Text = (T "What to back up"); $tWhat.Padding = New-Object Windows.Forms.Padding(8)
    $wl = New-Object Windows.Forms.TableLayoutPanel; $wl.Dock = "Fill"; $wl.ColumnCount = 1; $wl.RowCount = 5
    [void]$wl.RowStyles.Add((New-Object Windows.Forms.RowStyle("AutoSize")))
    [void]$wl.RowStyles.Add((New-Object Windows.Forms.RowStyle("Percent", 100)))
    1..3 | ForEach-Object { [void]$wl.RowStyles.Add((New-Object Windows.Forms.RowStyle("AutoSize"))) }
    $intro = New-Object Windows.Forms.Label; $intro.AutoSize = $true; $intro.MaximumSize = New-Object Drawing.Size(740, 0)
    $intro.Text = T "These folders and files are copied to your NAS, as chosen under How to copy (When tab). The NAS keeps older versions after every backup."
    $ui.list = New-Object Windows.Forms.ListView; $ui.list.Dock = "Fill"; $ui.list.View = "Details"; $ui.list.FullRowSelect = $true
    [void]$ui.list.Columns.Add((T "Folder or file"), 360); [void]$ui.list.Columns.Add((T "Where on the NAS"), 340)
    $ui.list.Add_SelectedIndexChanged({ $script:ui.remove.Enabled = $script:ui.list.SelectedItems.Count -gt 0 })
    $row = New-Object Windows.Forms.FlowLayoutPanel; $row.AutoSize = $true; $row.Dock = "Fill"
    $bF = New-Object Windows.Forms.Button; $bF.Text = (T "Add folder..."); $bF.AutoSize = $true
    $bF.Add_Click({
        $d = New-Object Windows.Forms.FolderBrowserDialog; $d.Description = (T "Choose a folder to back up")
        if ($d.ShowDialog() -eq "OK") { Add-Paths @($d.SelectedPath) $true }
    })
    $bFi = New-Object Windows.Forms.Button; $bFi.Text = (T "Add files..."); $bFi.AutoSize = $true
    $bFi.Add_Click({
        $d = New-Object Windows.Forms.OpenFileDialog; $d.Multiselect = $true; $d.Title = (T "Choose files to back up")
        if ($d.ShowDialog() -eq "OK") { Add-Paths $d.FileNames $false }
    })
    $bU = New-Object Windows.Forms.Button; $bU.Text = (T "Add a usual folder..."); $bU.AutoSize = $true
    $menu = New-Object Windows.Forms.ContextMenuStrip
    $usual = Get-UsualFolders
    foreach ($k in $usual.Keys) {
        $p = $usual[$k]
        if ($p -and (Test-Path -LiteralPath $p)) {
            $it = $menu.Items.Add("$(T $k)  ($p)"); $it.Tag = $p
            $it.Add_Click({ param($s, $e) Add-Paths @($s.Tag) $true })
        }
    }
    $bU.Tag = $menu
    $bU.Add_Click({ param($s, $e) $s.Tag.Show($s, 0, $s.Height) })
    $ui.remove = New-Object Windows.Forms.Button; $ui.remove.Text = (T "Remove"); $ui.remove.AutoSize = $true; $ui.remove.Enabled = $false
    $ui.remove.Add_Click({ foreach ($i in @($script:ui.list.SelectedItems)) { $script:ui.list.Items.Remove($i) }; Update-Dirty })
    $row.Controls.AddRange(@($bF, $bFi, $bU, $ui.remove))
    $skipRow = New-Object Windows.Forms.TableLayoutPanel; $skipRow.Dock = "Fill"; $skipRow.AutoSize = $true; $skipRow.ColumnCount = 2
    [void]$skipRow.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle("AutoSize")))
    [void]$skipRow.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle("Percent", 100)))
    $sl = New-Object Windows.Forms.Label; $sl.Text = (T "Skip files matching:"); $sl.AutoSize = $true; $sl.Anchor = "Left"
    $ui.skip = New-Object Windows.Forms.TextBox; $ui.skip.Dock = "Fill"; $ui.skip.Add_TextChanged({ Update-Dirty })
    $skipRow.Controls.Add($sl, 0, 0); $skipRow.Controls.Add($ui.skip, 1, 0)
    $note = New-Object Windows.Forms.Label; $note.AutoSize = $true; $note.ForeColor = [Drawing.Color]::Gray; $note.MaximumSize = New-Object Drawing.Size(740, 0)
    $note.Text = T "Separate patterns with commas, for example {0}; end a folder name with /. Always skipped: {1}" "*.iso, *.vhdx" ($GhDefaultSkip -join ', ')
    $wl.Controls.Add($intro, 0, 0); $wl.Controls.Add($ui.list, 0, 1); $wl.Controls.Add($row, 0, 2); $wl.Controls.Add($skipRow, 0, 3); $wl.Controls.Add($note, 0, 4)
    $tWhat.Controls.Add($wl)

    # --- when
    $tWhen = New-Object Windows.Forms.TabPage; $tWhen.Text = (T "When"); $tWhen.Padding = New-Object Windows.Forms.Padding(12)
    $ui.daily = New-Object Windows.Forms.RadioButton; $ui.daily.Text = (T "Every day at"); $ui.daily.Location = New-Object Drawing.Point(12, 16); $ui.daily.AutoSize = $true
    $ui.time = New-Object Windows.Forms.DateTimePicker; $ui.time.Format = "Custom"; $ui.time.CustomFormat = "HH:mm"; $ui.time.ShowUpDown = $true
    $ui.time.Location = New-Object Drawing.Point(190, 13); $ui.time.Width = 80
    $ui.hourly = New-Object Windows.Forms.RadioButton; $ui.hourly.Text = (T "Every"); $ui.hourly.Location = New-Object Drawing.Point(12, 50); $ui.hourly.AutoSize = $true
    $ui.hours = New-Object Windows.Forms.ComboBox; $ui.hours.DropDownStyle = "DropDownList"; $ui.hours.Location = New-Object Drawing.Point(190, 47); $ui.hours.Width = 130
    foreach ($h in 1, 2, 3, 4, 6, 8, 12) { [void]$ui.hours.Items.Add((N $h "1 hour" "{0} hours")) }
    $ui.manual = New-Object Windows.Forms.RadioButton; $ui.manual.Text = (T "Only when I click Back up now"); $ui.manual.Location = New-Object Drawing.Point(12, 84); $ui.manual.AutoSize = $true
    $ui.catchup = New-Object Windows.Forms.CheckBox; $ui.catchup.Text = (T "Automatically run missed backups")
    $ui.catchup.Location = New-Object Drawing.Point(12, 118); $ui.catchup.AutoSize = $true; $ui.catchup.Add_CheckedChanged({ Update-Dirty })
    $wn = New-Object Windows.Forms.Label; $wn.ForeColor = [Drawing.Color]::Gray
    $wn.Text = (T "When this computer was off, asleep or offline at a scheduled time, one backup runs as soon as it is back and the NAS can be reached. Otherwise the missed backup is only noted under Logs.")
    $wn.Location = New-Object Drawing.Point(32, 142); $wn.Size = New-Object Drawing.Size(720, 34)
    $ui.trayAuto = New-Object Windows.Forms.CheckBox; $ui.trayAuto.Text = (T "Show the GeckoHarbor Backup icon in the notification area when I sign in")
    $ui.trayAuto.Location = New-Object Drawing.Point(12, 186); $ui.trayAuto.AutoSize = $true
    # how to copy: the same three choices as on the other clients
    $mg = New-Object Windows.Forms.GroupBox; $mg.Text = (T "How to copy"); $mg.Location = New-Object Drawing.Point(12, 220); $mg.Size = New-Object Drawing.Size(740, 210)
    $my = 22
    $ui.mode = @{}
    foreach ($pair in @(
            @("keep", (T "Copies only files that aren't on the NAS yet. A file already there is never replaced or deleted, even when it changed here.")),
            @("add", (T "Copies new and changed files. Files you delete here stay on the NAS.")),
            @("sync", (T "Keeps the NAS copy the same as here: files you delete here are deleted there too (the NAS still keeps earlier versions).")))) {
        $r = New-Object Windows.Forms.RadioButton; $r.Text = (Get-GhModeName $pair[0]); $r.Location = New-Object Drawing.Point(12, $my); $r.AutoSize = $true
        $r.Add_CheckedChanged({ Update-Dirty })
        $d = New-Object Windows.Forms.Label; $d.Text = $pair[1]; $d.ForeColor = [Drawing.Color]::Gray
        $d.Location = New-Object Drawing.Point(32, ($my + 24)); $d.Size = New-Object Drawing.Size(690, 34)
        $mg.Controls.AddRange(@($r, $d)); $ui.mode[$pair[0]] = $r; $my += 62
    }
    foreach ($x in @($ui.daily, $ui.hourly, $ui.manual)) { $x.Add_CheckedChanged({ Update-Dirty }) }
    $ui.time.Add_ValueChanged({ Update-Dirty }); $ui.hours.Add_SelectedIndexChanged({ Update-Dirty }); $ui.trayAuto.Add_CheckedChanged({ Update-Dirty })
    $tWhen.Controls.AddRange(@($ui.daily, $ui.time, $ui.hourly, $ui.hours, $ui.manual, $ui.catchup, $wn, $ui.trayAuto, $mg))
    $tWhen.AutoScroll = $true

    # --- NAS connection
    $tNas = New-Object Windows.Forms.TabPage; $tNas.Text = (T "NAS connection"); $tNas.Padding = New-Object Windows.Forms.Padding(12)
    $ui.welcome = New-Object Windows.Forms.Label; $ui.welcome.Location = New-Object Drawing.Point(12, 12); $ui.welcome.Size = New-Object Drawing.Size(740, 48)
    $ui.welcome.Text = T "Welcome. Connect to your GeckoHarbor NAS first. You need your NAS user and password, and the NAS owner must have allowed backups for that user (Desktop Backup on the NAS)."
    $y = 70
    foreach ($pair in @(@("server", (T "NAS name or address:")), @("user", (T "NAS user:")), @("pw", (T "NAS password:")))) {
        $l = New-Object Windows.Forms.Label; $l.Text = $pair[1]; $l.Location = New-Object Drawing.Point(12, ($y + 3)); $l.AutoSize = $true
        $tb = New-Object Windows.Forms.TextBox; $tb.Location = New-Object Drawing.Point(220, $y); $tb.Width = 260
        if ($pair[0] -eq "pw") { $tb.UseSystemPasswordChar = $true }
        $ui[$pair[0]] = $tb
        $tNas.Controls.AddRange(@($l, $tb)); $y += 34
    }
    $ui.shareLbl = New-Object Windows.Forms.Label; $ui.shareLbl.Location = New-Object Drawing.Point(12, ($y + 6)); $ui.shareLbl.Size = New-Object Drawing.Size(740, 40)
    $ui.connect = New-Object Windows.Forms.Button; $ui.connect.Text = (T "Connect..."); $ui.connect.Location = New-Object Drawing.Point(12, ($y + 52)); $ui.connect.AutoSize = $true
    $ui.connect.Add_Click({ Connect-Nas })
    $ui.forget = New-Object Windows.Forms.Button; $ui.forget.Text = (T "Remove from this computer..."); $ui.forget.Location = New-Object Drawing.Point(220, ($y + 52)); $ui.forget.AutoSize = $true
    $ui.forget.Add_Click({ Remove-Setup })
    $tNas.Controls.AddRange(@($ui.welcome, $ui.shareLbl, $ui.connect, $ui.forget))

    # --- logs: this computer's backups, newest first
    $tLogs = New-Object Windows.Forms.TabPage; $tLogs.Text = (T "Logs"); $tLogs.Padding = New-Object Windows.Forms.Padding(8)
    $ll = New-Object Windows.Forms.TableLayoutPanel; $ll.Dock = "Fill"; $ll.ColumnCount = 1; $ll.RowCount = 4
    [void]$ll.RowStyles.Add((New-Object Windows.Forms.RowStyle("AutoSize")))
    [void]$ll.RowStyles.Add((New-Object Windows.Forms.RowStyle("AutoSize")))
    [void]$ll.RowStyles.Add((New-Object Windows.Forms.RowStyle("Percent", 100)))
    [void]$ll.RowStyles.Add((New-Object Windows.Forms.RowStyle("AutoSize")))
    $ui.logHead = New-Object Windows.Forms.Label; $ui.logHead.AutoSize = $true; $ui.logHead.MaximumSize = New-Object Drawing.Size(740, 0)
    $lr = New-Object Windows.Forms.FlowLayoutPanel; $lr.AutoSize = $true; $lr.Dock = "Fill"
    $ui.showLog = New-Object Windows.Forms.Button; $ui.showLog.Text = (T "Show log"); $ui.showLog.AutoSize = $true; $ui.showLog.Add_Click({ Show-Log })
    $ui.refreshLog = New-Object Windows.Forms.Button; $ui.refreshLog.Text = (T "Refresh"); $ui.refreshLog.AutoSize = $true; $ui.refreshLog.Enabled = $false
    $ui.refreshLog.Add_Click({ Show-Log })
    $lr.Controls.AddRange(@($ui.showLog, $ui.refreshLog))
    $ui.logList = New-Object Windows.Forms.ListView; $ui.logList.Dock = "Fill"; $ui.logList.View = "Details"; $ui.logList.FullRowSelect = $true
    $ui.logList.ShowItemToolTips = $true; $ui.logList.MultiSelect = $false; $ui.logList.HideSelection = $false
    foreach ($col in @(@((T "When"), 150), @((T "Backup"), 150), @((T "Result"), 110), @((T "Copied"), 130), @((T "Details"), 400))) { [void]$ui.logList.Columns.Add($col[0], $col[1]) }
    $ui.logList.Add_SelectedIndexChanged({ Show-EntryLog })
    # the selected backup's full log, under the list
    $ui.logTitle = New-Object Windows.Forms.Label; $ui.logTitle.Dock = "Top"; $ui.logTitle.Height = 22
    $ui.logTitle.Font = New-Object Drawing.Font((Get-GhFontName), 9, [Drawing.FontStyle]::Bold)
    $ui.logText = New-Object Windows.Forms.TextBox; $ui.logText.Multiline = $true; $ui.logText.ReadOnly = $true; $ui.logText.WordWrap = $false
    $ui.logText.ScrollBars = "Both"; $ui.logText.Dock = "Fill"; $ui.logText.Font = New-Object Drawing.Font("Consolas", 9)
    $ui.logSplit = New-Object Windows.Forms.SplitContainer; $ui.logSplit.Dock = "Fill"; $ui.logSplit.Orientation = "Horizontal"
    $ui.logSplit.Panel1.Controls.Add($ui.logList)
    $ui.logSplit.Panel2.Controls.Add($ui.logText); $ui.logSplit.Panel2.Controls.Add($ui.logTitle)
    $ui.logSplit.Visible = $false
    $ui.logMsg = New-Object Windows.Forms.Label; $ui.logMsg.AutoSize = $true; $ui.logMsg.MaximumSize = New-Object Drawing.Size(740, 0)
    $ll.Controls.Add($ui.logHead, 0, 0); $ll.Controls.Add($lr, 0, 1); $ll.Controls.Add($ui.logSplit, 0, 2); $ll.Controls.Add($ui.logMsg, 0, 3)
    $tLogs.Controls.Add($ll)

    $tabs.TabPages.AddRange(@($tWhat, $tWhen, $tNas, $tLogs))

    # bottom bar
    $bottom = New-Object Windows.Forms.TableLayoutPanel; $bottom.Dock = "Fill"; $bottom.AutoSize = $true; $bottom.ColumnCount = 4
    [void]$bottom.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle("AutoSize")))
    [void]$bottom.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle("Percent", 100)))
    [void]$bottom.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle("AutoSize")))
    [void]$bottom.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle("AutoSize")))
    # the language: changing it applies at once (the window is rebuilt in the new language)
    $ui.langs = Get-GhLanguages
    $ui.lang = New-Object Windows.Forms.ComboBox; $ui.lang.DropDownStyle = "DropDownList"; $ui.lang.Width = 150; $ui.lang.Anchor = "Left"
    $ui.lang.Font = New-Object Drawing.Font("Nirmala UI", 9)
    foreach ($l in $ui.langs) { [void]$ui.lang.Items.Add($l.Name) }
    $ui.lang.SelectedIndex = [Math]::Max([Array]::IndexOf(@($ui.langs | ForEach-Object { $_.Code }), $script:GhLang), 0)
    $ui.lang.Add_SelectionChangeCommitted({ Set-Language })
    $ui.dirty = New-Object Windows.Forms.Label; $ui.dirty.AutoSize = $true; $ui.dirty.Anchor = "Left"; $ui.dirty.ForeColor = [Drawing.Color]::FromArgb(183, 121, 31)
    $ui.undo = New-Object Windows.Forms.Button; $ui.undo.Text = (T "Undo changes"); $ui.undo.AutoSize = $true; $ui.undo.Add_Click({ Fill-Form })
    $ui.save = New-Object Windows.Forms.Button; $ui.save.Text = (T "Save changes..."); $ui.save.AutoSize = $true; $ui.save.Add_Click({ Save-Form })
    $bottom.Controls.Add($ui.lang, 0, 0); $bottom.Controls.Add($ui.dirty, 1, 0); $bottom.Controls.Add($ui.undo, 2, 0); $bottom.Controls.Add($ui.save, 3, 0)
    $root.Controls.Add($bottom, 0, 2)

    $f.Add_FormClosing({
        param($s, $e)
        if ($script:ui.save.Enabled -and -not $script:Relaunching -and -not (Ask (T "Close without saving?") (T "You have changes that aren't saved."))) { $e.Cancel = $true; return }
        if ($script:Relaunching) { return }
        $script:Form = $null
        if (-not $script:Tray) { [Windows.Forms.Application]::Exit() }
    })
    $script:Form = $f
    Fill-Form
    Update-Status
    return $f
}

function Add-Row($path, [bool]$folder) {
    $where = if ($folder) { (Split-Path $path -Leaf) + "\" } else { "Files\" + (Get-GhFileTarget $path) }
    $it = New-Object Windows.Forms.ListViewItem($path)
    [void]$it.SubItems.Add($where)
    $it.Tag = if ($folder) { "folder" } else { "file" }
    if (-not (Test-Path -LiteralPath $path)) { $it.ForeColor = [Drawing.ColorTranslator]::FromHtml($Colors.warn); $it.ToolTipText = (T "Missing: skipped (its copy on the NAS stays)") }
    [void]$script:ui.list.Items.Add($it)
}

function Add-Paths($paths, [bool]$folder) {
    $have = @($script:ui.list.Items | ForEach-Object { $_.Text })
    $names = @($script:ui.list.Items | Where-Object { $_.Tag -eq "folder" } | ForEach-Object { Split-Path $_.Text -Leaf })
    foreach ($p in $paths) {
        if ($have -contains $p) { continue }
        if ($folder -and ($names -contains (Split-Path $p -Leaf))) {
            Say (T "You already back up a folder called `"{0}`". Two folders with the same name would land in the same place on the NAS; rename one, or choose its parent folder." (Split-Path $p -Leaf)) "Warning"
            continue
        }
        if ($folder -and $p.TrimEnd("\") -eq $env:USERPROFILE.TrimEnd("\")) {
            if (-not (Ask (T "Back up your whole user folder?") (T "This includes AppData and can be very large. Choosing Documents, Pictures and so on is usually better."))) { continue }
        }
        Add-Row $p $folder
        if ($folder) { $names += (Split-Path $p -Leaf) }
    }
    Update-Dirty
}

function Get-FormConfig {
    $c = Get-GhConfig
    if (-not $c) { return $null }
    $ui = $script:ui
    $c.Folders = @($ui.list.Items | Where-Object { $_.Tag -eq "folder" } | ForEach-Object { $_.Text })
    $c.Files = @($ui.list.Items | Where-Object { $_.Tag -eq "file" } | ForEach-Object { $_.Text })
    $c.Excludes = @($ui.skip.Text -split "," | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $c.Schedule = if ($ui.hourly.Checked) { "hourly" } elseif ($ui.manual.Checked) { "manual" } else { "daily" }
    $c.Time = $ui.time.Value.ToString("HH:mm")
    $c.EveryHours = @(1, 2, 3, 4, 6, 8, 12)[[Math]::Max($ui.hours.SelectedIndex, 0)]
    $c.Mode = "sync"
    foreach ($m in "keep", "add") { if ($ui.mode[$m].Checked) { $c.Mode = $m } }
    $c.CatchUp = [bool]$ui.catchup.Checked
    return $c
}

function Get-Changes {
    $old = Get-GhConfig; $c = Get-FormConfig
    $out = @()
    if (-not $c) { return ,$out }
    foreach ($p in $c.Folders) { if ($old.Folders -notcontains $p) { $out += "+ " + (T "Back up the folder {0}" $p) } }
    foreach ($p in $c.Files) { if ($old.Files -notcontains $p) { $out += "+ " + (T "Back up the file {0}" $p) } }
    foreach ($p in $old.Folders) { if ($c.Folders -notcontains $p) { $out += "- " + (T "Stop backing up the folder {0}" $p) } }
    foreach ($p in $old.Files) { if ($c.Files -notcontains $p) { $out += "- " + (T "Stop backing up the file {0}" $p) } }
    if (($c.Excludes -join "|") -ne ($old.Excludes -join "|")) { $out += (T "Skip: {0}" $(if ($c.Excludes.Count) { $c.Excludes -join ', ' } else { T "only the usual files" })) }
    if ("$($c.Schedule)|$($c.Time)|$($c.EveryHours)" -ne "$($old.Schedule)|$($old.Time)|$($old.EveryHours)") { $out += (T "When: {0}" (Get-GhScheduleText $c)) }
    if ([bool]$c.CatchUp -ne [bool]$old.CatchUp) { $out += $(if ($c.CatchUp) { T "Missed backups: run automatically" } else { T "Missed backups: not run" }) }
    if ($c.Mode -ne $old.Mode) { $out += (T "How to copy: {0}" (Get-GhModeName $c.Mode)) }
    if ($script:ui.trayAuto.Checked -ne (Test-GhTrayAutostart)) { $out += $(if ($script:ui.trayAuto.Checked) { T "Tray icon at sign-in: on" } else { T "Tray icon at sign-in: off" }) }
    return ,$out
}

function Get-GhTriggerName($t) {
    switch ($t) { "scheduled" { return (T "Scheduled") } "manual" { return (T "Back up now") } "catch-up" { return (T "Missed backup, run later") } "missed" { return (T "Missed backup") } default { return "$t" } }
}

function Get-GhResultName($r) {
    switch ($r) { "ok" { return (T "OK") } "partial" { return (T "Partly") } "failed" { return (T "Failed") } "unreachable" { return (T "NAS not reachable") } "skipped" { return (T "Not run") } default { return "$r" } }
}

function Format-GhSize($b) {
    $b = [double]$b
    foreach ($u in "B", "KB", "MB", "GB") { if ($b -lt 1000) { return "{0:N1} {1}" -f $b, $u }; $b = $b / 1000 }
    return "{0:N1} TB" -f $b
}

function Show-Log {
    # this computer's log: each client backs up only the computer it runs on
    $ui = $script:ui
    $dev = $env:COMPUTERNAME
    $ui.logHead.Text = T "Backups of this computer, {0}, newest first." $dev
    $ui.refreshLog.Enabled = $true
    $ui.logList.Items.Clear()
    $script:LogEntries = @()
    try { $entries = Read-GhHistory $dev }
    catch {
        $ui.logSplit.Visible = $false; $ui.logMsg.ForeColor = [Drawing.Color]::Firebrick
        $ui.logMsg.Text = T "The log couldn't be loaded: {0}" $_.Exception.Message
        return
    }
    $ui.logMsg.ForeColor = [Drawing.SystemColors]::ControlText
    if (-not $entries.Count) {
        $ui.logSplit.Visible = $false
        $ui.logMsg.Text = T "No backups of {0} are recorded yet. They appear here after the first backup." $dev
        return
    }
    $script:LogEntries = $entries
    $culture = Get-GhCulture
    foreach ($e in $entries) {
        $t = if ($e.finished) { [int64]$e.finished } else { [int64]$e.started }
        $when = if ($t) { [DateTimeOffset]::FromUnixTimeSeconds($t).LocalDateTime.ToString("ddd d MMM yyyy HH:mm", $culture) } else { "" }
        $copied = if ($e.result -in @("skipped", "unreachable")) { "" } else { "$(N ([int]$e.files) '1 file' '{0} files'), $(Format-GhSize $e.bytes)" }
        $it = New-Object Windows.Forms.ListViewItem($when)
        [void]$it.SubItems.Add((Get-GhTriggerName $e.trigger)); [void]$it.SubItems.Add((Get-GhResultName $e.result))
        [void]$it.SubItems.Add($copied); [void]$it.SubItems.Add("$($e.message)")
        $it.ToolTipText = "$($e.message)"
        if ($e.result -in @("failed", "unreachable")) { $it.ForeColor = [Drawing.Color]::Firebrick }
        elseif ($e.result -in @("partial", "skipped")) { $it.ForeColor = [Drawing.Color]::DarkGoldenrod }
        [void]$ui.logList.Items.Add($it)
    }
    $ui.logSplit.Visible = $true
    $ui.logMsg.Text = N $entries.Count "1 entry" "{0} entries"
    $ui.logList.Items[0].Selected = $true                 # the newest backup's log
    Show-EntryLog
}

function Show-EntryLog {
    # the full log of the backup selected in the list (kept by the engine in logs\<started>.log)
    $ui = $script:ui
    if (-not $ui.logList.SelectedIndices.Count) { return }
    $i = $ui.logList.SelectedIndices[0]
    if ($i -ge @($script:LogEntries).Count) { return }
    $e = @($script:LogEntries)[$i]
    $t = if ($e.finished) { [int64]$e.finished } else { [int64]$e.started }
    $when = if ($t) { [DateTimeOffset]::FromUnixTimeSeconds($t).LocalDateTime.ToString("ddd d MMM yyyy HH:mm", (Get-GhCulture)) } else { "" }
    $ui.logTitle.Text = T "Log of the backup on {0}" $when
    if ($e.trigger -eq "missed") { $ui.logText.Text = "$($e.message)"; return }
    $path = $null
    if ("$($e.log)" -match '^\d+\.log$') { $path = Join-Path $GhLogsDir "$($e.log)" }
    elseif ($i -eq 0) { $path = $GhLogFile }             # the newest backup from before logs were kept: the last log
    if (-not $path -or -not (Test-Path -LiteralPath $path)) { $ui.logText.Text = T "No full log was kept for this backup (only the newest 30 are kept)."; return }
    try { $ui.logText.Text = ((Get-Content -LiteralPath $path -Raw -ErrorAction Stop) -replace "(?<!`r)`n", "`r`n") }
    catch { $ui.logText.Text = T "The log of this backup couldn't be read: {0}" $_.Exception.Message }
}

function Update-Dirty {
    $ui = $script:ui
    if (-not $ui -or $script:Filling) { return }
    $ch = Get-Changes
    $ui.save.Enabled = $ch.Count -gt 0; $ui.undo.Enabled = $ch.Count -gt 0
    $ui.dirty.Text = if ($ch.Count) { N $ch.Count "1 unsaved change" "{0} unsaved changes" } else { "" }
    $ui.time.Enabled = $ui.daily.Checked; $ui.hours.Enabled = $ui.hourly.Checked
}

function Fill-Form {
    $script:Filling = $true
    $ui = $script:ui; $c = Get-GhConfig
    $ui.welcome.Visible = -not $c
    $ui.list.Items.Clear()
    if ($c) {
        foreach ($p in $c.Folders) { Add-Row $p $true }
        foreach ($p in $c.Files) { Add-Row $p $false }
        $ui.skip.Text = ($c.Excludes -join ", ")
        switch ($c.Schedule) { "hourly" { $ui.hourly.Checked = $true } "manual" { $ui.manual.Checked = $true } default { $ui.daily.Checked = $true } }
        $ui.mode[$c.Mode].Checked = $true
        $ui.catchup.Checked = [bool]$c.CatchUp
        $ui.time.Value = [datetime]::ParseExact($c.Time, "HH:mm", $null)
        $idx = [Array]::IndexOf(@(1, 2, 3, 4, 6, 8, 12), [int]$c.EveryHours); $ui.hours.SelectedIndex = if ($idx -ge 0) { $idx } else { 3 }
        $ui.server.Text = $c.Server; $ui.user.Text = $c.NasUser
        $ui.shareLbl.Text = T "Your backups go to {0}" (Get-GhTarget $c)
        $ui.connect.Text = T "Reconnect..."
        foreach ($i in 0, 1, 3) { $ui.tabs.TabPages[$i].Enabled = $true }
    } else {
        $ui.daily.Checked = $true; $ui.mode["sync"].Checked = $true; $ui.catchup.Checked = $false; $ui.time.Value = [datetime]::ParseExact("12:30", "HH:mm", $null); $ui.hours.SelectedIndex = 3
        $ui.server.Text = "geckoharbor"; $ui.user.Text = $env:USERNAME.ToLower(); $ui.shareLbl.Text = ""
        foreach ($i in 0, 1, 3) { $ui.tabs.TabPages[$i].Enabled = $false }
        $ui.tabs.SelectedIndex = 2
    }
    $ui.trayAuto.Checked = Test-GhTrayAutostart
    $ui.forget.Enabled = [bool]$c; $ui.open.Enabled = [bool]$c; $ui.restore.Enabled = [bool]$c
    $script:Filling = $false
    Update-Dirty
}

function Save-Form {
    $ch = Get-Changes
    if (-not $ch.Count) { return }
    $c = Get-FormConfig
    if (-not (@($c.Folders).Count + @($c.Files).Count)) { Say (T "Choose at least one folder or file to back up.") "Warning"; return }
    $text = ($ch | ForEach-Object { "  $_" }) -join "`n"
    if ($ch | Where-Object { $_.StartsWith("- ") }) {
        $text += "`n`n" + (T "Copies of what you stop backing up are removed from the NAS at the next backup. They stay in the NAS's older versions until those are rotated out.")
    }
    if (-not (Ask (T "Save these changes?") $text)) { return }
    try {
        Save-GhConfig $c
        Set-GhSchedule $c
        Set-GhTrayAutostart $script:ui.trayAuto.Checked
    } catch { Say (T "The settings couldn't be saved: {0}" $_) "Error"; return }
    Fill-Form
    if ($script:Tray) { $script:Tray.ShowBalloonTip(4000, (T "Settings saved"), "$(N $ch.Count '1 change' '{0} changes'); $(Get-GhScheduleText $c)", "Info") }
    Update-Status
}

function Connect-Nas {
    $ui = $script:ui
    $server = $ui.server.Text.Trim(); $user = $ui.user.Text.Trim(); $pw = $ui.pw.Text
    if ($server -notmatch '^[A-Za-z0-9.:-]+$') { Say (T "That doesn't look like a NAS name or address.") "Warning"; return }
    if ($user -notmatch '^[a-z][a-z0-9_-]{0,23}$') { Say (T "NAS user names are lowercase letters, digits, - and _.") "Warning"; return }
    if (-not $pw) { Say (T "Enter the NAS password of {0}." $user) "Warning"; return }
    if (-not (Ask (T "Connect to {0}?" "\\$server\Backup-$user") (T "Your NAS password is saved in Windows Credential Manager, for your Windows account only."))) { return }
    $ui.connect.Enabled = $false; $script:Form.Cursor = "WaitCursor"
    try {
        cmdkey /add:$server /user:$user /pass:$pw | Out-Null
        $share = "\\$server\Backup-$user"
        $ok = Test-Path $share
    } finally { $script:Form.Cursor = "Default"; $ui.connect.Enabled = $true; $ui.pw.Text = "" }
    if (-not $ok) {
        cmdkey /delete:$server | Out-Null
        Say ((T "The NAS share {0} couldn't be opened." "\\$server\Backup-$user") + "`n`n" + (T "Check the NAS name, your NAS user and password, and that the NAS owner allowed backups for {0}." $user) + " " + (T "If Windows is already connected to {0} as another user (for example to DesktopClient), sign out or restart first: Windows allows one user per NAS." $server)) "Error"
        return
    }
    $first = -not (Get-GhConfig)
    $c = Get-GhConfig
    if (-not $c) {
        $u = Get-UsualFolders
        $c = @{ Folders = @("Documents", "Pictures", "Music", "Videos", "Desktop" | ForEach-Object { $u[$_] } | Where-Object { $_ -and (Test-Path -LiteralPath $_) })
                Files = @(); Excludes = @(); Schedule = "daily"; Time = "12:30"; EveryHours = 4; Mode = "sync"; CatchUp = $false }
    }
    $c.Server = $server; $c.NasUser = $user
    Save-GhConfig $c
    Set-GhSchedule $c
    Fill-Form
    if ($first) {
        $ui.tabs.SelectedIndex = 0
        Say (T "Connected. Your usual folders are chosen; add or remove folders and files, choose when to back up, then click Back up now.")
    }
    Update-Status
}

function Remove-Setup {
    if (-not (Ask (T "Remove GeckoHarbor Backup from this computer?") (T "Backups stop and the saved NAS password is removed. Your backups and their versions stay on the NAS."))) { return }
    $c = Get-GhConfig
    Unregister-ScheduledTask -TaskName $GhTaskName -Confirm:$false -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $GhCatchUpTask -Confirm:$false -ErrorAction SilentlyContinue
    if ($c) { cmdkey /delete:$($c.Server) | Out-Null }
    Remove-Item -LiteralPath $GhConfigFile -Force -ErrorAction SilentlyContinue
    Fill-Form; Update-Status
    Say (T "Removed. Your backups stay on the NAS. Uninstall.cmd removes the program too.")
}

function Set-Language {
    $ui = $script:ui
    $code = $ui.langs[[Math]::Max($ui.lang.SelectedIndex, 0)].Code
    if ($code -eq $script:GhLang) { return }
    if ($ui.save.Enabled -and -not (Ask (T "Change the language?") (T "Your changes that aren't saved are lost."))) {
        $ui.lang.SelectedIndex = [Math]::Max([Array]::IndexOf(@($ui.langs | ForEach-Object { $_.Code }), $script:GhLang), 0)
        return
    }
    try { Save-GhLanguage $code } catch { Say (T "The settings couldn't be saved: {0}" $_) "Error"; return }
    # the same window again, built in the new language, where it was
    $old = $script:Form; $bounds = $old.Bounds; $tab = $ui.tabs.SelectedIndex
    $script:Relaunching = $true
    $old.Close(); $old.Dispose()
    $script:Relaunching = $false
    $script:Form = $null
    Build-TrayMenu
    [void](New-Window)
    $script:Form.StartPosition = "Manual"; $script:Form.Bounds = $bounds
    if ($script:ui.tabs.TabPages[$tab].Enabled) { $script:ui.tabs.SelectedIndex = $tab }
    Show-Window
    Update-Status
}

function Show-Window {
    if (-not $script:Form) { [void](New-Window) }
    $script:Form.Show()
    if ($script:Form.WindowState -eq "Minimized") { $script:Form.WindowState = "Normal" }
    $script:Form.Activate()
}

# ------------------------------------------------------------------ status: window and tray

$script:Phase = 0
$script:Last = $null

function Update-Status {
    $c = Get-GhConfig
    $s = Get-GhStatus
    $sum = Get-GhSummary $c $s (Get-GhNextRun $c)
    $script:Phase++
    $icon = New-BadgeIcon $sum.Level $script:Phase
    if ($script:Tray) {
        $script:Tray.Icon = $icon
        Set-TrayText $script:Tray (Get-GhTooltip $sum)
        $script:TrayNow.Enabled = [bool]$c -and $sum.Level -ne "running"
        $key = "$($s.result)|$($s.finished)"
        if ($null -ne $script:Last -and $key -ne $script:Last -and $s.state -eq "idle" -and $s.result -eq "ok") {
            $script:Tray.ShowBalloonTip(4000, (T "Backup finished"), $sum.Lines[0], "Info")
        }
        $script:Last = $key
    }
    if ($script:Form) {
        $ui = $script:ui
        $ui.icon.Image = $icon.ToBitmap()
        $ui.head.Text = $sum.Head
        $ui.detail.Text = (@($sum.Lines | Where-Object { $_ }) -join "`n")
        $running = $s.state -eq "running" -or $s.state -eq "connecting"
        $ui.bar.Visible = $running
        if ($running) {
            $t = [Math]::Max([int]$s.total, 1); $ui.bar.Maximum = $t; $ui.bar.Value = [Math]::Min([Math]::Max([int]$s.index - 1, 0), $t)
        }
        $ui.now.Enabled = [bool]$c -and -not $running
        $ui.now.Text = if ($running) { T "Backing up..." } else { T "Back up now" }
    }
}

# ------------------------------------------------------------------ start

function Build-TrayMenu {
    if (-not $script:Tray) { return }
    $cm = New-Object Windows.Forms.ContextMenuStrip
    $cm.Font = New-Object Drawing.Font((Get-GhFontName), 9)
    $script:TrayNow = $cm.Items.Add((T "Back up now")); $script:TrayNow.Add_Click({ Start-Backup })
    [void]$cm.Items.Add((T "Open my backups")).Add_Click({ Open-Backups })
    [void]$cm.Items.Add((T "Restore files...")).Add_Click({ Open-Versions })
    $openItem = $cm.Items.Add((T "Open GeckoHarbor Backup")); $openItem.Font = New-Object Drawing.Font($cm.Font, [Drawing.FontStyle]::Bold); $openItem.Add_Click({ Show-Window })
    [void]$cm.Items.Add("-")
    [void]$cm.Items.Add((T "Hide the tray icon")).Add_Click({
        $script:Tray.Visible = $false; $script:Tray.Dispose(); $script:Tray = $null
        if (-not $script:Form) { [Windows.Forms.Application]::Exit() }
    })
    $old = $script:Tray.ContextMenuStrip
    $script:Tray.ContextMenuStrip = $cm
    if ($old) { $old.Dispose() }
}

$script:Relaunching = $false
$script:Tray = New-Object Windows.Forms.NotifyIcon
$script:Tray.Icon = $BaseIcon
Build-TrayMenu
$script:Tray.Add_MouseClick({ param($s, $e) if ($e.Button -eq "Left") { Show-Window } })
$script:Tray.Visible = $true

$timer = New-Object Windows.Forms.Timer
$timer.Interval = 1500
$timer.Add_Tick({
    if ($showEvent.WaitOne(0)) { Show-Window }        # another start asked for the window
    Update-Status
})
$timer.Start()
Update-Status
if (-not $Tray) { Show-Window }

[Windows.Forms.Application]::Run()
if ($script:Tray) { $script:Tray.Visible = $false; $script:Tray.Dispose() }
$mutex.ReleaseMutex()
