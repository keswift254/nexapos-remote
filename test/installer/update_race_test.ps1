# Installs stand-in NexaPOS v1 with the given setup script, then updates it to
# v2 the way the in-app update does (silent Setup, NexaPOS exits) while
# "someone" keeps opening NexaPOS from its shortcut - what left a real till
# half updated on 2026-12-11. A round is healthy when Setup succeeds and every
# installed file is v2. Runs only on a throwaway CI machine: it installs into
# Program Files and ends every nexapos_mobile.exe.
param(
  [Parameter(Mandatory)] [string] $Iss,
  [Parameter(Mandatory)] [string] $Label,
  [int[]] $IntervalsMs = @(150, 700),
  [int] $Rounds = 2,
  # Control run with the old script: passes when at least one round breaks.
  [switch] $ExpectBroken
)
$ErrorActionPreference = 'Stop'
$compiler = 'C:\Program Files (x86)\Inno Setup 6\ISCC.exe'
$fakes = Join-Path $env:RUNNER_TEMP 'fake-nexapos'
$work = Join-Path $env:RUNNER_TEMP "update-race-$Label"
$app = Join-Path $env:ProgramFiles 'NexaPOS'
$program = Join-Path $app 'nexapos_mobile.exe'
New-Item -ItemType Directory -Force $work | Out-Null
$env:FAKE_NEXAPOS_LOG = Join-Path $work 'starts.log'

function Build-Setup([int] $v) {
  & $compiler '/Q' "/DAppVersion=9.0.$v" "/DRuntimeDir=$(Join-Path $fakes "rt$v")" "/DOutputBase=setup-v$v" "/O$work" $Iss
  if ($LASTEXITCODE -ne 0) { throw "Setup v$v did not compile ($LASTEXITCODE)." }
  Join-Path $work "setup-v$v.exe"
}
function Stop-NexaPOS {
  Get-Process nexapos_mobile -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep -Milliseconds 700
}
function Compare-Installed([int] $v) {
  $rt = Join-Path $fakes "rt$v"
  $bad = @()
  foreach ($f in Get-ChildItem $rt -Recurse -File) {
    $rel = $f.FullName.Substring($rt.Length + 1)
    $installed = Join-Path $app $rel
    if (!(Test-Path $installed)) { $bad += "missing $rel"; continue }
    if ((Get-FileHash $installed).Hash -ne (Get-FileHash $f.FullName).Hash) { $bad += "old $rel" }
  }
  ,$bad
}

$setup1 = Build-Setup 1
$setup2 = Build-Setup 2
$results = @()
foreach ($interval in $IntervalsMs) {
  foreach ($round in 1..$Rounds) {
    $name = "$Label every ${interval}ms round $round"
    Stop-NexaPOS
    $p = Start-Process $setup1 -ArgumentList "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /LOG=`"$work\v1-$interval-$round.log`"" -PassThru -Wait
    Stop-NexaPOS
    $notV1 = Compare-Installed 1
    if ($p.ExitCode -ne 0 -or $notV1.Count) { throw "$name - installing v1 failed: exit $($p.ExitCode) $($notV1 -join ', ')" }

    # The till is open; the in-app update starts Setup and the till exits.
    $till = Start-Process $program -PassThru
    Start-Sleep -Milliseconds 800
    $log = "$work\v2-$interval-$round.log"
    $setup = Start-Process $setup2 -ArgumentList "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /CLOSEAPPLICATIONS /LOG=`"$log`"" -PassThru
    $null = $setup.Handle
    Stop-Process -Id $till.Id -Force
    $launches = 0
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while (-not $setup.HasExited -and $clock.Elapsed.TotalMinutes -lt 4) {
      try { Start-Process $program -ErrorAction Stop; $launches++ } catch { }
      Start-Sleep -Milliseconds $interval
    }
    $setup.WaitForExit()
    $exit = $setup.ExitCode
    Start-Sleep -Seconds 2
    Stop-NexaPOS
    $notV2 = Compare-Installed 2
    $leftovers = @(Get-ChildItem $app -Recurse -File -Filter '*.nexapos-old*' -ErrorAction SilentlyContinue | ForEach-Object Name)
    $healthy = ($exit -eq 0) -and ($notV2.Count -eq 0)
    Write-Host ("{0}: {1} - setup exit {2}, {3:N1}s, {4} starts during the update, not updated: [{5}], old copies left: [{6}]" -f `
      $name, $(if ($healthy) { 'HEALTHY' } else { 'BROKEN' }), $exit, $clock.Elapsed.TotalSeconds, $launches, ($notV2 -join ', '), ($leftovers -join ', '))
    if (Test-Path $log) {
      Select-String -Path $log -Pattern 'Could not move|Closed a NexaPOS|Update files in place|Put back|still in use|Deleted an old|-- Run entry|Filename:|error|failed|Rolling back|Setup exit code' |
        ForEach-Object { '    ' + $_.Line }
    }
    $results += [pscustomobject]@{ Name = $name; Healthy = $healthy }
  }
}
if (Test-Path $env:FAKE_NEXAPOS_LOG) {
  $starts = Get-Content $env:FAKE_NEXAPOS_LOG
  Write-Host ("Stand-in starts: {0} ran, {1} quit because an update was running" -f `
    @($starts | Where-Object { $_ -match ' running' }).Count, @($starts | Where-Object { $_ -match 'quit-during-update' }).Count)
}
$broken = @($results | Where-Object { -not $_.Healthy })
if ($ExpectBroken) {
  if ($broken.Count -eq 0) { throw 'Control: the old setup survived every round, so this test cannot tell a fix from no fix.' }
  Write-Host "Control reproduced the bug in $($broken.Count) of $($results.Count) rounds."
} else {
  if ($broken.Count -gt 0) { throw "$($broken.Count) of $($results.Count) rounds left NexaPOS half updated." }
  if (-not ($starts -match 'quit-during-update')) { throw 'No NexaPOS started during an update saw the update signal.' }
  Write-Host "All $($results.Count) rounds fully updated."
}
