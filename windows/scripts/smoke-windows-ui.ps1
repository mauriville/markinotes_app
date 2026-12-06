param([string]$Release = "build/windows", [string]$Screenshot = "build/windows-workspace.png", [switch]$VerifyConflict,
      [switch]$VerifyTitleBar, [string]$NormalScreenshot, [switch]$VerifyAttachment, [switch]$VerifySingleInstance,
      [switch]$VerifyStartupRetry, [switch]$VerifyTerminal, [switch]$VerifyEditor, [switch]$VerifyExternalEdit)
$ErrorActionPreference = "Stop"
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes,System.Drawing,System.Windows.Forms
Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class UiSmoke {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr SendMessage(IntPtr h,int msg,IntPtr w,string l);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h,int msg,IntPtr w,IntPtr l);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h,int cmd);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x,int y);
    [DllImport("user32.dll")] public static extern void mouse_event(int flags,int x,int y,int data,IntPtr extra);
}
"@
$releasePath = (Resolve-Path $Release).Path
$fixture = Join-Path $env:LOCALAPPDATA ("Temp\opencode\MarkiNotes UI " + [guid]::NewGuid().ToString("N").Substring(0, 6) + "\Field Notes")
$projects = New-Item -ItemType Directory (Join-Path $fixture "Projects\Archive") -Force
$null = New-Item -ItemType Directory (Join-Path $fixture "Journal")
$sample = Join-Path $fixture "Sprint plan.md"
[IO.File]::WriteAllText($sample, "# Sprint plan`n`nPlan the next iteration of the Windows workspace.`n`n## This week`n`n- [x] Organize the vault`n- [ ] Review the note viewer`n- [ ] Verify autosave`n`nSee [[Meeting notes]] for more context.")
[IO.File]::WriteAllText((Join-Path $fixture "Meeting notes.md"), "# Meeting notes`n`nCapture discussion, decisions, and next steps.")
[IO.File]::WriteAllText((Join-Path $fixture "Projects\Roadmap.md"), "# Roadmap`n`nMilestones for the shared editor and vault.")
$imageSource = Join-Path (Split-Path $fixture) "attachment sample.png"
if ($VerifyEditor) {
    if (!$env:MARKINOTES_SMOKE_CDP) { throw "Set MARKINOTES_SMOKE_CDP and WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS for editor verification." }
    if (!(Test-Path (Join-Path $releasePath "editor\mermaid.min.js") -PathType Leaf)) { throw "Published Mermaid runtime is missing." }
    [IO.File]::WriteAllText((Join-Path $fixture "Editor checks.md"), "# Editor checks`n`n[[Meeting notes]]`n`n[[Missing test note]]`n`n" + '```mermaid' + "`nflowchart TD`nA --> B`n" + '```' + "`n`n" +
        ("This line exercises the large note word count.`n" * 3000))
}
if ($VerifyAttachment) {
    $sampleBitmap = New-Object Drawing.Bitmap 180,90
    $sampleGraphics = [Drawing.Graphics]::FromImage($sampleBitmap)
    try {
        $sampleGraphics.Clear([Drawing.Color]::FromArgb(17,203,111))
        $sampleBitmap.Save($imageSource,[Drawing.Imaging.ImageFormat]::Png)
    } finally { $sampleGraphics.Dispose(); $sampleBitmap.Dispose() }
    $pdf = "%PDF-1.4`n"
    $offsets = @()
    $ink = '0 0 1 rg 20 20 140 60 re f'
    $objects = @(
        '<< /Type /Catalog /Pages 2 0 R >>',
        '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
        '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 180 100] /Contents 4 0 R >>',
        "<< /Length $($ink.Length) >>`nstream`n$ink`nendstream"
    )
    for ($i=0; $i -lt $objects.Count; $i++) {
        $offsets += $pdf.Length
        $pdf += "$($i+1) 0 obj`n$($objects[$i])`nendobj`n"
    }
    $xref = $pdf.Length
    $pdf += "xref`n0 5`n0000000000 65535 f `n"
    foreach ($offset in $offsets) { $pdf += ('{0:D10} 00000 n ' -f $offset) + "`n" }
    $pdf += "trailer`n<< /Size 5 /Root 1 0 R >>`nstartxref`n$xref`n%%EOF`n"
    [IO.File]::WriteAllText((Join-Path $fixture 'report.pdf'), $pdf, [Text.Encoding]::ASCII)
    $wave = [IO.BinaryWriter]::new([IO.File]::Create((Join-Path $fixture 'audio.wav')))
    try {
        $samples = 80000
        $ascii = [Text.Encoding]::ASCII
        $wave.Write($ascii.GetBytes('RIFF')); $wave.Write([int](36+$samples)); $wave.Write($ascii.GetBytes('WAVEfmt '))
        $wave.Write([int]16); $wave.Write([int16]1); $wave.Write([int16]1); $wave.Write([int]8000)
        $wave.Write([int]8000); $wave.Write([int16]1); $wave.Write([int16]8)
        $wave.Write($ascii.GetBytes('data')); $wave.Write([int]$samples); $wave.Write([byte[]]::new($samples))
    } finally { $wave.Dispose() }
    [IO.File]::AppendAllText($sample,"`n`n![[audio.wav]]`n`n![[report.pdf]]")
}
$originalData = $env:MARKINOTES_DATA_DIR
$originalWebViewData = $env:WEBVIEW2_USER_DATA_FOLDER
$env:MARKINOTES_DATA_DIR = Join-Path (Split-Path $fixture) "AppData"
$env:WEBVIEW2_USER_DATA_FOLDER = Join-Path $env:MARKINOTES_DATA_DIR "WebView2"
$app = Join-Path $releasePath "MarkiNotes.exe"
$p = $null
$appWindow = [IntPtr]::Zero
$terminalPids = @()
$forcedShutdown = $false
$sub = [Windows.Automation.TreeScope]::Descendants
$all = [Windows.Automation.Condition]::TrueCondition

function Find-Ui([scriptblock]$Filter) {
    $until = (Get-Date).AddSeconds(12)
    do {
        if ($p.HasExited) { throw "App exited: $($p.ExitCode)" }
        $p.Refresh()
        if ($p.MainWindowHandle -ne 0) {
            try {
                $root = [Windows.Automation.AutomationElement]::FromHandle($p.MainWindowHandle)
                $found = $root.FindAll($sub,$all) | Where-Object $Filter | Select-Object -First 1
                if ($found) { return $found }
            } catch [Windows.Automation.ElementNotAvailableException] {}
        }
        Start-Sleep -Milliseconds 200
    } while ((Get-Date) -lt $until)
    $root.FindAll($sub,$all) | ForEach-Object { Write-Host ("{0} | {1} | {2}" -f $_.Current.Name,$_.Current.AutomationId,$_.Current.ControlType.ProgrammaticName) }
    throw "Control not found: $Filter"
}

function Click-Ui($element) {
    $rect = $element.Current.BoundingRectangle
    [void][UiSmoke]::SetCursorPos([int]($rect.X+$rect.Width/2),[int]($rect.Y+$rect.Height/2))
    [UiSmoke]::mouse_event(2,0,0,0,[IntPtr]::Zero)
    [UiSmoke]::mouse_event(4,0,0,0,[IntPtr]::Zero)
}

function Save-Screenshot([string]$name) {
    Start-Sleep -Milliseconds 650
    $root = [Windows.Automation.AutomationElement]::FromHandle($p.MainWindowHandle)
    $bounds = $root.Current.BoundingRectangle
    $bitmap = New-Object Drawing.Bitmap ([int]$bounds.Width),([int]$bounds.Height)
    $graphics = [Drawing.Graphics]::FromImage($bitmap)
    try {
        $graphics.CopyFromScreen([int]$bounds.X,[int]$bounds.Y,0,0,$bitmap.Size)
        $bitmap.Save($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($name))
    } finally { $graphics.Dispose(); $bitmap.Dispose() }
    "Screenshot saved: $name"
}

try {
    if ($VerifyStartupRetry) {
        $null = New-Item -ItemType Directory $env:MARKINOTES_DATA_DIR
        [IO.File]::WriteAllText($env:WEBVIEW2_USER_DATA_FOLDER, "Block WebView2 profile creation")
    }
    $p = Start-Process $app -WorkingDirectory $releasePath -PassThru
    if ($VerifyStartupRetry) {
        $null = Find-Ui { $_.Current.AutomationId -eq "RetryEditorButton" -and $_.Current.IsEnabled }
    }
    $initialControl = Find-Ui { $_.Current.IsEnabled -and !$_.Current.IsOffscreen -and $_.Current.AutomationId -in @("WelcomeOpen","VaultButton") }
    if ($initialControl.Current.AutomationId -eq "VaultButton") {
        $initialControl.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
        $close = Find-Ui { $_.Current.Name -eq "Close vault" -and $_.Current.ControlType -eq [Windows.Automation.ControlType]::MenuItem }
        $close.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
    }
    $welcome = Find-Ui { $_.Current.AutomationId -eq "WelcomeOpen" -and $_.Current.IsEnabled }
    $appWindow = $p.MainWindowHandle
    if ($VerifySingleInstance) {
        [void][UiSmoke]::ShowWindow($p.MainWindowHandle,6)
        $second = Start-Process $app -WorkingDirectory $releasePath -PassThru
        try {
            if (!$second.WaitForExit(5000) -or $second.ExitCode -ne 0) { throw "Duplicate launch did not exit cleanly." }
            $null = Find-Ui { $_.Current.AutomationId -eq "WelcomeOpen" -and !$_.Current.IsOffscreen }
            "Duplicate launch restored the existing window."
        } finally { if (!$second.HasExited) { taskkill.exe /PID $second.Id /T /F | Out-Null } }
    }
    $welcome.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
    $dialog = Find-Ui { $_.Current.Name -eq "Select Folder" -and $_.Current.ControlType -eq [Windows.Automation.ControlType]::Window }
    $dialogHandle = [IntPtr]$dialog.Current.NativeWindowHandle
    [void][UiSmoke]::SetForegroundWindow($dialogHandle)
    [Windows.Forms.SendKeys]::SendWait("%d")
    [Windows.Forms.SendKeys]::SendWait($fixture)
    [Windows.Forms.SendKeys]::SendWait("{ENTER}")
    $address = Find-Ui { $_.Current.Name -like "Address:*MarkiNotes UI*" }
    $select = Find-Ui { $_.Current.AutomationId -eq "1" -and $_.Current.Name -eq "Select Folder" }
    [void][UiSmoke]::SendMessage([IntPtr]$select.Current.NativeWindowHandle,0xf5,[IntPtr]::Zero,$null)
    $row = Find-Ui { $_.Current.Name -eq "Sprint plan" -and $_.Current.ControlType -eq [Windows.Automation.ControlType]::ListItem }
    $row.GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
    if ($VerifyStartupRetry) {
        "Opened a vault and selected a note with WebView2 unavailable."
        $retry = Find-Ui { $_.Current.AutomationId -eq "RetryInVaultButton" -and $_.Current.IsEnabled }
        Remove-Item -LiteralPath $env:WEBVIEW2_USER_DATA_FOLDER
        $retry.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
        $null = Find-Ui { $_.Current.AutomationId -eq "ChecklistButton" -and $_.Current.IsEnabled }
        "Retry opened the selected note without restarting."
    }
    [void][UiSmoke]::SetForegroundWindow($p.MainWindowHandle)
    if ($VerifyTitleBar) {
        $toggle = Find-Ui { $_.Current.AutomationId -eq "SidebarToggle" }
        Click-Ui $toggle
        Start-Sleep -Milliseconds 300
        $root = [Windows.Automation.AutomationElement]::FromHandle($p.MainWindowHandle)
        if ($root.FindAll($sub,$all) | Where-Object { $_.Current.AutomationId -eq "FolderNavigation" -and !$_.Current.IsOffscreen }) {
            throw 'Sidebar toggle did not hide folders'
        }
        Click-Ui $toggle
        $folder = Find-Ui { $_.Current.AutomationId -eq "FolderNavigation" -and !$_.Current.IsOffscreen }
        $search = Find-Ui { $_.Current.Name -eq "Search notes" -and $_.Current.ControlType -eq [Windows.Automation.ControlType]::Edit }
        Click-Ui $search
        $focus = Find-Ui { $_.Current.Name -eq "Search notes" -and $_.Current.HasKeyboardFocus }
        "Mouse clicks reached the title-bar toggle and search field."
    }
    if ($NormalScreenshot) { [void][UiSmoke]::ShowWindow($p.MainWindowHandle,9); Save-Screenshot $NormalScreenshot }
    [void][UiSmoke]::ShowWindow($p.MainWindowHandle,3)
    [void][UiSmoke]::SetForegroundWindow($p.MainWindowHandle)
    Save-Screenshot $Screenshot
    $checklist = Find-Ui { $_.Current.Name -eq "Checklist" -and $_.Current.IsEnabled }
    $checklist.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
    $deadline = (Get-Date).AddSeconds(5)
    do {
        Start-Sleep -Milliseconds 150
        $saved = ([string](Get-Content -LiteralPath $sample -Raw -ErrorAction SilentlyContinue)).StartsWith("- [ ] Sprint plan")
    } while (!$saved -and (Get-Date) -lt $deadline)
    if (!$saved) { throw "Formatting was not autosaved: $([IO.File]::ReadAllText($sample))" }
    "Opened a vault, loaded a note, applied checklist formatting, and verified autosave."
    if ($VerifyTerminal) {
        if (!$env:MARKINOTES_SMOKE_CDP) { throw "Set MARKINOTES_SMOKE_CDP and WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS for terminal verification." }
        $terminalResult = Join-Path $env:MARKINOTES_DATA_DIR "terminal-pids.json"
        node (Join-Path $PSScriptRoot "verify-windows-terminal.mjs") $env:MARKINOTES_SMOKE_CDP $terminalResult
        if ($LASTEXITCODE -ne 0) { throw "Terminal verification failed." }
        $terminalPids = @(Get-Content $terminalResult -Raw | ConvertFrom-Json)
        Save-Screenshot $Screenshot
    }
    if ($VerifyAttachment) {
        $attach = Find-Ui { $_.Current.AutomationId -eq "AttachButton" -and $_.Current.IsEnabled }
        $attach.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
        $picker = Find-Ui { $_.Current.Name -eq "Open" -and $_.Current.ControlType -eq [Windows.Automation.ControlType]::Window }
        [void][UiSmoke]::SetForegroundWindow([IntPtr]$picker.Current.NativeWindowHandle)
        [Windows.Forms.SendKeys]::SendWait("%n")
        [Windows.Forms.SendKeys]::SendWait('"' + $imageSource + '"')
        [Windows.Forms.SendKeys]::SendWait("{ENTER}")
        $deadline = (Get-Date).AddSeconds(8)
        do {
            Start-Sleep -Milliseconds 150
            $saved = (Get-Content -LiteralPath $sample -Raw -ErrorAction SilentlyContinue) -like "*attachments/attachment%20sample.png*"
        } while (!$saved -and (Get-Date) -lt $deadline)
        if (!$saved) { throw "Attachment was not inserted: $([IO.File]::ReadAllText($sample))" }
        $copy = Join-Path $fixture "attachments\attachment sample.png"
        if (!(Test-Path $copy)) { throw "Attachment was not copied into the vault" }
        $root = [Windows.Automation.AutomationElement]::FromHandle($p.MainWindowHandle)
        $bounds = $root.Current.BoundingRectangle
        [void][UiSmoke]::SetForegroundWindow($p.MainWindowHandle)
        [void][UiSmoke]::SetCursorPos([int]($bounds.Left + $bounds.Width * 0.55),[int]($bounds.Top + $bounds.Height * 0.30))
        [UiSmoke]::mouse_event(2,0,0,0,[IntPtr]::Zero)
        [UiSmoke]::mouse_event(4,0,0,0,[IntPtr]::Zero)
        [Windows.Forms.SendKeys]::SendWait("^e")
        Save-Screenshot $Screenshot
        $shot = [Drawing.Bitmap]::FromFile((Resolve-Path $Screenshot).Path)
        $rendered = $false
        try {
            for ($y = 100; !$rendered -and $y -lt $shot.Height-40; $y += 8) {
                for ($x = 0; $x -lt $shot.Width; $x += 8) {
                    $color = $shot.GetPixel($x,$y)
                    if ($color.G -gt 145 -and $color.G -gt $color.R + 55 -and $color.G -gt $color.B + 40) { $rendered = $true; break }
                }
            }
        } finally { $shot.Dispose() }
        if (!$rendered) { throw "Attached image did not render in Reading mode" }
        "Picked an image, copied it into the vault, autosaved the embed, and rendered it in WebView2."
        if ($env:MARKINOTES_SMOKE_CDP) {
            node (Join-Path $PSScriptRoot "verify-windows-media.mjs") $env:MARKINOTES_SMOKE_CDP
            if ($LASTEXITCODE -ne 0) { throw "PDF or media verification failed" }
        }
    }
    if ($VerifyConflict) {
        $checklist.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
        [IO.File]::WriteAllText($sample, "External edit")
        $conflict = Find-Ui { $_.Current.Name -eq "This note changed on disk" }
        if ([IO.File]::ReadAllText($sample) -ne "External edit") { throw "Autosave overwrote the external edit" }
        $keep = Find-Ui { $_.Current.Name -eq "Save edits as a copy" -and $_.Current.IsEnabled }
        $keep.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
        $copy = Find-Ui { $_.Current.Name -eq "Sprint plan (Recovered)" -and $_.Current.ControlType -eq [Windows.Automation.ControlType]::ListItem }
        "Disk conflict opened automatically and preserved both versions."
    }
    if ($VerifyEditor) {
        $editorRow = Find-Ui { $_.Current.Name -eq "Editor checks" -and $_.Current.ControlType -eq [Windows.Automation.ControlType]::ListItem }
        $editorRow.GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
        node (Join-Path $PSScriptRoot "verify-windows-editor.mjs") $env:MARKINOTES_SMOKE_CDP
        if ($LASTEXITCODE -ne 0) { throw "Shared editor verification failed." }
    }
    if ($VerifyExternalEdit) {
        if (!$env:MARKINOTES_SMOKE_CDP) { throw "Set MARKINOTES_SMOKE_CDP and WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS for external-edit verification." }
        $externalRow = Find-Ui { $_.Current.Name -eq "Sprint plan" -and $_.Current.ControlType -eq [Windows.Automation.ControlType]::ListItem }
        $externalRow.GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
        Start-Sleep -Milliseconds 400
        node (Join-Path $PSScriptRoot "verify-windows-external-edit.mjs") $env:MARKINOTES_SMOKE_CDP $sample
        if ($LASTEXITCODE -ne 0) { throw "External edit verification failed." }
        $deadline = (Get-Date).AddSeconds(10)
        do {
            Start-Sleep -Milliseconds 150
            $saved = ([string](Get-Content -LiteralPath $sample -Raw -ErrorAction SilentlyContinue)).Contains("typed-in-app")
        } while (!$saved -and (Get-Date) -lt $deadline)
        if (!$saved) { throw "The merged note was not saved." }
        "Outside edits merged without reloading the note, and the merged text was saved."
    }
} finally {
    if ($null -ne $p -and !$p.HasExited) {
        if ($appWindow -eq [IntPtr]::Zero) { $null = $p.CloseMainWindow() }
        else { [void][UiSmoke]::PostMessage($appWindow, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) } # WM_CLOSE
        $closeTimeout = if ($env:MARKINOTES_SMOKE_CLOSE_TIMEOUT) { [int]$env:MARKINOTES_SMOKE_CLOSE_TIMEOUT } else { 3500 }
        if (!$p.WaitForExit($closeTimeout)) {
            $forcedShutdown = $true
            taskkill.exe /PID $p.Id /T /F | Out-Null
            $null = $p.WaitForExit(3500)
        }
    }
    # WebView2 may outlive the app. Match only the unique profile created for this run.
    $profile = Join-Path $env:WEBVIEW2_USER_DATA_FOLDER "EBWebView"
    Get-CimInstance Win32_Process -Filter "Name='msedgewebview2.exe'" |
        Where-Object { $_.CommandLine -like "*$profile*" -and $_.CommandLine -notlike "*--type=*" } |
        ForEach-Object { taskkill.exe /PID $_.ProcessId /T /F | Out-Null }
    $env:MARKINOTES_DATA_DIR = $originalData
    $env:WEBVIEW2_USER_DATA_FOLDER = $originalWebViewData
}
if ($forcedShutdown) { throw "MarkiNotes did not close normally after the smoke test." }
if ($p.ExitCode -ne 0) { throw "MarkiNotes exited with code $($p.ExitCode)." }
if ($terminalPids.Count -ne 0) {
    foreach ($pidToCheck in $terminalPids) {
        $process = Get-Process -Id $pidToCheck -ErrorAction SilentlyContinue
        if ($process -and !$process.WaitForExit(3000)) { throw "Terminal process $pidToCheck survived app shutdown." }
    }
    "Closing MarkiNotes ended PowerShell and its child process."
}
