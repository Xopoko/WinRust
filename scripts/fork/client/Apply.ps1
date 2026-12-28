# Windows x64 only. UAC is requested by the interactive client after approval.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Request,
    [Parameter(Mandatory)][ValidatePattern('^[0-9A-Fa-f]{64}$')][string]$Expected,
    [switch]$CheckOnly
)
$ErrorActionPreference = 'Stop'
if (!$CheckOnly -and !([Security.Principal.WindowsPrincipal]::new(
    [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))) {
    throw 'Administrator approval required.'
}
$bytes = [IO.File]::ReadAllBytes($Request)
if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) -ne $Expected) {
    throw 'Update request changed.'
}
$manifest = [Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json
$package = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($Request))
$session = (Get-Process -Id $PID).SessionId
$programs = [Environment]::GetFolderPath('ProgramFiles')
$bar = Join-Path $programs 'topbar\topbar.exe'
$desktop = Join-Path $programs 'rust-explorer\rust-explorer.exe'
$stamp = [guid]::NewGuid().ToString('N')

function Assert-Digest([string]$Path, [string]$Hash) {
    $file = Get-Item -LiteralPath $Path
    if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint -or $Hash -notmatch '^[0-9A-Fa-f]{64}$' -or
        (Get-FileHash -LiteralPath $Path).Hash -ne $Hash) { throw "File mismatch $Path" }
}

# Never take privileged target names or commands from a downloaded manifest.
$groups = [ordered]@{
    'topbar' = @('topbar','oxid-settings','rusty-lyrics','reshell')
    'rust-explorer' = @('rust-explorer','rs-shell')
    'rust-settings' = @('rust-settings','rs-wallpaper')
}
$files = foreach ($group in $groups.Keys) {
    $parent = Join-Path $programs $group
    if ((Get-Item -LiteralPath $parent).Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw 'Unexpected installation directory'
    }
    foreach ($name in $groups[$group]) {
        $path = Join-Path $parent "$name.exe"
        $from = Join-Path $package "$name.exe"
        Assert-Digest $path $manifest.old.$name
        Assert-Digest $from $manifest.new.$name
        $prev = "$path.previous-update"
        if ((Test-Path -LiteralPath $prev) -and
            ((Get-Item -LiteralPath $prev).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Unexpected backup link'
        }
        [pscustomobject]@{
            Live=$path; Source=$from; Stage="$path.new-$stamp"; Backup="$path.old-$stamp"
            Prev=$prev; Old=$manifest.old.$name; New=$manifest.new.$name
        }
    }
}

function Get-DesktopProcess {
    $match = @(Get-CimInstance Win32_Process -Filter "Name='rust-explorer.exe' AND SessionId=$session" |
        Where-Object { $_.ExecutablePath -eq $desktop -and $_.CommandLine -match '(?:^|\s)--desktop(?:\s|$)' })
    if ($match.Count -gt 1) { throw 'Ambiguous desktop' }
    if ($match.Count) { Get-Process -Id $match[0].ProcessId -ErrorAction SilentlyContinue }
}

function Wait-ForShell([bool]$IsBar, [int]$PreviousId) {
    $until = (Get-Date).AddSeconds(30)
    do {
        if ($IsBar) {
            $p = Get-Process -Name topbar -ErrorAction SilentlyContinue |
                Where-Object { $_.SessionId -eq $session -and $_.Path -eq $bar } | Select-Object -First 1
            if (!$p -and (Get-ScheduledTask -TaskPath '\' -TaskName 'topbar').State -eq 'Ready') {
                Start-ScheduledTask -InputObject $task
            }
        } else {
            # The existing supervisor relaunches the desktop with the user's token.
            $p = Get-DesktopProcess
        }
        if ($p -and $p.Id -ne $PreviousId -and $p.MainWindowHandle -ne 0 -and $p.Responding) {
            Start-Sleep -Seconds 3
            $p.Refresh()
            if (!$p.HasExited -and $p.Responding) { return }
        }
        Start-Sleep -Milliseconds 600
    } while ((Get-Date) -lt $until)
    throw 'Shell startup timed out'
}

$task = Get-ScheduledTask -TaskPath '\' -TaskName 'topbar'
if ($task.Actions.Count -ne 1 -or $task.Actions.Execute -ne $bar -or !$task.Settings.Enabled) {
    throw 'Unexpected taskbar startup settings'
}
$oldBar = @(Get-Process -Name topbar)
if ($oldBar.Count -ne 1 -or $oldBar[0].SessionId -ne $session) { throw 'Ambiguous taskbar' }
$oldBar = $oldBar[0]
if (!$CheckOnly -and $oldBar.Path -ne $bar) { throw 'Unexpected bar path' }
$oldDesk = Get-DesktopProcess
if (!$oldDesk -or !$oldDesk.Responding) { throw 'No responsive desktop' }
if (!(Get-Process rs-shell | Where-Object {
    $_.SessionId -eq $session -and $_.Path -eq (Join-Path $programs 'rust-explorer\rs-shell.exe')
})) { throw 'Missing desktop supervisor' }
if (Get-Process rust-settings,oxid-settings -ErrorAction SilentlyContinue) { throw 'Close Settings first' }
if ($CheckOnly) { return }

$changed = @()
$barRestart = $deskRestart = $false
try {
    foreach ($file in $files) {
        [IO.File]::Copy($file.Source, $file.Stage, $false)
        Assert-Digest $file.Stage $file.New
    }
    foreach ($file in $files) {
        Assert-Digest $file.Live $file.Old
        [IO.File]::Move($file.Live, $file.Backup)
        $changed += $file
        [IO.File]::Move($file.Stage, $file.Live)
        Assert-Digest $file.Live $file.New
        Assert-Digest $file.Backup $file.Old
    }
    $barRestart = $true
    if (!$oldBar.HasExited) { $null = $oldBar.CloseMainWindow() }
    if (!$oldBar.WaitForExit(2500)) { $oldBar.Kill(); $null = $oldBar.WaitForExit(3000) }
    Wait-ForShell $true $oldBar.Id
    $deskRestart = $true
    # WM_CLOSE on the desktop opens the power dialog. Folder windows stay open.
    if (!$oldDesk.HasExited) { $oldDesk.Kill(); $null = $oldDesk.WaitForExit(4000) }
    Wait-ForShell $false $oldDesk.Id
    foreach ($file in $files) { Assert-Digest $file.Live $file.New }
} catch {
    $problem = $_
    $failedBar = $failedDesk = $null
    if ($barRestart) {
        $failedBar = Get-Process topbar -ErrorAction SilentlyContinue |
            Where-Object { $_.SessionId -eq $session -and $_.Id -ne $oldBar.Id -and $_.Path -eq $bar }
    }
    if ($deskRestart) { $failedDesk = Get-DesktopProcess }
    foreach ($file in $changed) {
        if (Test-Path -LiteralPath $file.Live) { [IO.File]::Move($file.Live, $file.Stage) }
        [IO.File]::Move($file.Backup, $file.Live)
        Assert-Digest $file.Live $file.Old
    }
    foreach ($p in @($failedBar) + @($failedDesk)) {
        if ($p -and !$p.HasExited) { $p.Kill(); $null = $p.WaitForExit(3000) }
    }
    if ($barRestart) { Wait-ForShell $true 0 }
    if ($deskRestart) { Wait-ForShell $false 0 }
    throw $problem
} finally {
    foreach ($file in $files) {
        if (Test-Path -LiteralPath $file.Stage) {
            Remove-Item -LiteralPath $file.Stage -ErrorAction SilentlyContinue
        }
    }
}
foreach ($file in $files) {
    # If a previous image is still mapped, keep the uniquely named backup instead.
    try { [IO.File]::Move($file.Backup, $file.Prev, $true) } catch { Write-Warning $_ }
}
