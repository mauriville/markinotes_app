param(
  [string]$Release = "build/windows",
  [string]$Vault = (Join-Path $env:TEMP "opencode\bench-vault"),
  [int]$IdleSeconds = 60,
  [string]$Out = "build\vault-measurements.json"
)
$ErrorActionPreference = "Stop"
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes,System.Windows.Forms
Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class MeasureNative {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h,int msg,IntPtr w,IntPtr l);
}
"@
$releasePath = (Resolve-Path $Release).Path
$vaultPath = (Resolve-Path $Vault).Path
$app = Join-Path $releasePath "MarkiNotes.exe"
$data = Join-Path $env:TEMP ("opencode\measure-" + [guid]::NewGuid().ToString("N").Substring(0, 6))
$null = New-Item -ItemType Directory $data
New-Item -ItemType File (Join-Path $data "webview2-profile") | Out-Null
[IO.File]::WriteAllText((Join-Path $data "vaults.json"),
  (@{ Recents = @($vaultPath); OpenVault = $vaultPath } | ConvertTo-Json))
$env:MARKINOTES_DATA_DIR = $data
$env:WEBVIEW2_USER_DATA_FOLDER = Join-Path $data "WebView2"
$env:MARKINOTES_TRACE = "1"
$sub = [Windows.Automation.TreeScope]::Descendants
$all = [Windows.Automation.Condition]::TrueCondition
$p = $null
$result = [ordered]@{ vault = $vaultPath; notes = (Get-ChildItem $vaultPath -Recurse -Filter *.md).Count }

function Root { [Windows.Automation.AutomationElement]::FromHandle($p.MainWindowHandle) }
function Find-Ui([scriptblock]$Filter, [int]$Seconds = 30) {
  $until = (Get-Date).AddSeconds($Seconds)
  do {
    if ($p.HasExited) { throw "App exited: $($p.ExitCode)" }
    $p.Refresh()
    if ($p.MainWindowHandle -ne 0) {
      try { $found = (Root).FindAll($sub,$all) | Where-Object $Filter | Select-Object -First 1 } catch { $found = $null }
      if ($found) { return $found }
    }
    Start-Sleep -Milliseconds 100
  } while ((Get-Date) -lt $until)
  throw "Control not found: $Filter"
}
function NoteRows { @((Root).FindAll($sub,$all) | Where-Object { $_.Current.ControlType -eq [Windows.Automation.ControlType]::ListItem -and $_.Current.Name -like 'Note *' }).Count }
function Io([string]$property) { (Get-CimInstance Win32_Process -Filter "ProcessId=$($p.Id)").$property }

try {
  $clock = [Diagnostics.Stopwatch]::StartNew()
  $p = Start-Process $app -WorkingDirectory $releasePath -PassThru
  $null = Find-Ui { $_.Current.Name -eq "All notes" -and $_.Current.ControlType -eq [Windows.Automation.ControlType]::ListItem } 30
  while ((NoteRows) -lt 1) { Start-Sleep -Milliseconds 100; if ($clock.Elapsed.TotalSeconds -gt 60) { throw "Notes list never filled" } }
  $result.firstNoteSeconds = [math]::Round($clock.Elapsed.TotalSeconds, 2)
  $log = Join-Path $data "session.log"
  $until = (Get-Date).AddSeconds(120)
  if (!(Test-Path $log)) { while (!(Test-Path $log) -and (Get-Date) -lt $until) { Start-Sleep -Milliseconds 200 } }
  function Wait-Trace([string]$Pattern, [int]$Seconds = 30, [int]$AfterLine = 0) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $deadline) {
      $match = Select-String -Path $log -Pattern $Pattern |
        Where-Object LineNumber -gt $AfterLine | Select-Object -Last 1
      if ($match) { return $match }
      Start-Sleep -Milliseconds 50
    }
    throw "Trace line not found: $Pattern"
  }
  $scan = (Wait-Trace "refresh query='' notes=(\d+) matches=(\d+) in (\d+)ms" 120).Matches[0]
  $result.vaultOpenSeconds = [math]::Round($clock.Elapsed.TotalSeconds, 2)
  $result.scanMilliseconds = [int]$scan.Groups[3].Value
  $result.scannedNotes = [int]$scan.Groups[1].Value
  [void][MeasureNative]::SetForegroundWindow($p.MainWindowHandle)

  # Idle cost: CPU time and disk reads while the app sits untouched.
  $cpuStart = $p.TotalProcessorTime.TotalMilliseconds
  $readsStart = [int64](Io "ReadTransferCount")
  Start-Sleep -Seconds $IdleSeconds
  $p.Refresh()
  $result.idleSeconds = $IdleSeconds
  $result.idleCpuMilliseconds = [math]::Round($p.TotalProcessorTime.TotalMilliseconds - $cpuStart, 0)
  $result.idleDiskReadBytes = [int64](Io "ReadTransferCount") - $readsStart

  # Search latency: time from typing until the list narrows.
  $search = Find-Ui { $_.Current.AutomationId -eq "SearchBox" }
  $field = Find-Ui { $_.Current.Name -eq "Search notes" -and $_.Current.ControlType -eq [Windows.Automation.ControlType]::Edit }
  $clock.Restart()
  $field.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).SetValue("Benchmark 4999")
  $result.searchAutomationSeconds = [math]::Round($clock.Elapsed.TotalSeconds, 2)
  $null = Wait-Trace "filter query='Benchmark 4999' matches=[1-9]" 30
  $result.searchSeconds = [math]::Round($clock.Elapsed.TotalSeconds, 2)
  $filtered = (Select-String -Path $log -Pattern "filter query='Benchmark 4999' matches=(\d+) in (\d+)ms" | Select -Last 1).Matches[0]
  $result.searchMatches = [int]$filtered.Groups[1].Value
  $result.searchFilterMilliseconds = [int]$filtered.Groups[2].Value

  # A second query reuses the cached contents, so it should be far faster.
  $clock.Restart()
  $field.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).SetValue("Note 4998")
  $repeat = Wait-Trace "filter query='Note 4998' matches=[1-9]" 30
  $result.repeatSearchSeconds = [math]::Round($clock.Elapsed.TotalSeconds, 2)
  $field.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).SetValue("")
  $null = Wait-Trace "filter query='' matches=$($result.notes) " 30 $repeat.LineNumber

  # Note open latency: click the first note row and wait for it to load.
  $until = (Get-Date).AddSeconds(30)
  $row = $null
  while (!$row -and (Get-Date) -lt $until) {
    $row = (Root).FindAll($sub,$all) | Where-Object { $_.Current.ControlType -eq [Windows.Automation.ControlType]::ListItem -and $_.Current.Name -like 'Note *' } | Select -First 1
    if (!$row) { Start-Sleep -Milliseconds 100 }
  }
  if (!$row) { throw "No note rows appeared" }
  $clock.Restart()
  $row.GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select()
  $result.openNoteAutomationSeconds = [math]::Round($clock.Elapsed.TotalSeconds, 2)
  $null = Wait-Trace "note loaded" 30
  $result.openNoteSeconds = [math]::Round($clock.Elapsed.TotalSeconds, 2)
} finally {
  if ($p -and !$p.HasExited) {
    [void][MeasureNative]::PostMessage($p.MainWindowHandle, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
    $null = $p.WaitForExit(10000)
    if (!$p.HasExited) { taskkill.exe /PID $p.Id /T /F | Out-Null }
  }
  Get-CimInstance Win32_Process -Filter "Name='msedgewebview2.exe'" |
    Where-Object { $_.CommandLine -like "*$env:WEBVIEW2_USER_DATA_FOLDER*" } |
    ForEach-Object { taskkill.exe /PID $_.ProcessId /T /F | Out-Null }
  $env:MARKINOTES_DATA_DIR = $null
  $env:WEBVIEW2_USER_DATA_FOLDER = $null
  $result | ConvertTo-Json | Tee-Object -FilePath $Out
}
