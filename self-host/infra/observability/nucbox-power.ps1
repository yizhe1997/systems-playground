# Writes this PC's processor energy and busy time to a file that node-exporter reads (README.md#nucbox-power-meter).
# WSL can't see the power meter, so this part runs in Windows, once a minute as a scheduled task.
# Install or update, as administrator:  .\nucbox-power.ps1 -Install
param([switch]$Install, [string]$OutDir = 'C:\ProgramData\nucbox-power')
$ErrorActionPreference = 'Stop'

if ($Install) {
  # Program Files, because the task runs as SYSTEM: only an administrator can change the script there.
  $dir = 'C:\Program Files\nucbox-power'
  New-Item -ItemType Directory -Force $dir | Out-Null
  Copy-Item $PSCommandPath "$dir\nucbox-power.ps1" -Force
  $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$dir\nucbox-power.ps1`""
  $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 1)
  $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 1)
  Register-ScheduledTask -TaskName 'NucBox power' -Action $action -Trigger $trigger -Settings $settings -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
  Start-ScheduledTask 'NucBox power'
  for ($i = 0; $i -lt 20; $i++) {
    Start-Sleep 1
    $f = Get-Item "$OutDir\nucbox.prom" -ErrorAction SilentlyContinue
    if ($f -and $f.LastWriteTime -gt (Get-Date).AddSeconds(-25)) { 'Installed and working:'; Get-Content $f; exit }
  }
  throw "The task ran but wrote nothing. Its last result: $((Get-ScheduledTaskInfo 'NucBox power').LastTaskResult)"
}

$energy = (Get-CimInstance Win32_PerfRawData_PowerMeterCounter_EnergyMeter -Filter "Name='RAPL_Package0_PKG'").Energy
$cpu = Get-CimInstance Win32_PerfRawData_Counters_ProcessorInformation -Filter "Name='_Total'"
if (-not $energy -or -not $cpu) { throw 'No energy or processor counters on this PC' }
$inv = [Globalization.CultureInfo]::InvariantCulture
$joules = ([double]$energy * 3.6e-9).ToString('F3', $inv)  # from picowatt-hours
$busy = (([double]$cpu.PercentUserTime + $cpu.PercentPrivilegedTime) * 1e-7 * [Environment]::ProcessorCount).ToString('F3', $inv)  # _Total is the average of the threads, in 100 ns

New-Item -ItemType Directory -Force $OutDir | Out-Null
@"
# HELP nucbox_energy_joules_total Energy used by the processor package since Windows started.
# TYPE nucbox_energy_joules_total counter
nucbox_energy_joules_total $joules
# HELP nucbox_cpu_busy_seconds_total Processor time used by everything on the PC, WSL included, over all threads.
# TYPE nucbox_cpu_busy_seconds_total counter
nucbox_cpu_busy_seconds_total $busy

"@.Replace("`r`n", "`n") | Set-Content "$OutDir\nucbox.tmp" -Encoding ascii -NoNewline
Move-Item "$OutDir\nucbox.tmp" "$OutDir\nucbox.prom" -Force  # in one step, so a half-written file is never read
