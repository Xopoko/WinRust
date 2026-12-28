# Run once as the desktop user after verifying the installed build.
[CmdletBinding()]
param([Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{40}$')][string]$Installed)

$ErrorActionPreference = 'Stop'
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
if ([Security.Principal.WindowsPrincipal]::new($identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Register the checker as a regular desktop user.'
}
. "$PSScriptRoot\Source.ps1"
. "$PSScriptRoot\Install.ps1"
$programs = [Environment]::GetFolderPath('ProgramFiles')
$Gh = Join-Path $programs 'GitHub CLI\gh.exe'
$pwsh = Join-Path $programs 'PowerShell\7\pwsh.exe'
if (!(Test-Path $pwsh) -or !(Test-Path $Gh)) { throw 'Install PowerShell 7 and GitHub CLI first.' }
if ((Get-GitHubData "commits/$Installed").sha -ne $Installed) { throw 'Invalid installed revision.' }

$Data = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'WinRust-Fork'
$null = New-Item -ItemType Directory -Force -Path $Data
if ((Get-Item $Data).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Unexpected folder link.' }
$StatePath = Join-Path $Data 'state.json'
$hostExe = Join-Path $Data 'WinRustUpdate.exe'
$taskName = 'WinRust Fork Update'
$existing = Get-ScheduledTask -TaskPath '\' -TaskName $taskName -ErrorAction SilentlyContinue
if ($existing -and ($existing.Actions.Execute -ne $hostExe -or $existing.State -eq 'Running')) {
    throw 'Task is busy or belongs to a different application.'
}
if (!(Test-Path -LiteralPath $StatePath)) {
    Write-LocalJson $StatePath @{ Installed=$Installed; Hashes=(Get-LiveHashes); RemindAfter=0; WarnAfter=0 }
}
$compiler = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$null = Invoke-QuietTool $compiler @('/nologo','/target:winexe','/optimize+',"/out:$hostExe","$PSScriptRoot\CheckHost.cs")
foreach ($name in 'Apply.ps1','Install.ps1','Source.ps1','Check.ps1','Prompt.ps1') {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination (Join-Path $Data $name) -Force
}

$action = New-ScheduledTaskAction -Execute $hostExe -WorkingDirectory $Data
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(60) -RepetitionInterval (New-TimeSpan -Hours 1)
$principal = New-ScheduledTaskPrincipal -UserId $identity.User.Value -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero)
$null = Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Description 'Check verified WinRust builds and offer installation to the signed-in user.' -Force
$shortcut = Join-Path ([Environment]::GetFolderPath('Programs')) 'Проверить обновления WinRust.lnk'
$link = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcut)
$link.TargetPath = $hostExe
$link.WorkingDirectory = $Data
$link.Arguments = '-Manual'
$link.IconLocation = "$programs\topbar\topbar.exe,0"
$link.Save()
Get-ScheduledTaskInfo -TaskName $taskName | Select-Object TaskName, NextRunTime
