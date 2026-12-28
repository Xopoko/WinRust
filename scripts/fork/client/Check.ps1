[CmdletBinding()]
param([switch]$Manual, [switch]$CheckOnly)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
. "$PSScriptRoot\Source.ps1"
. "$PSScriptRoot\Install.ps1"
. "$PSScriptRoot\Prompt.ps1"

$Data = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'WinRust-Fork'
$StatePath = Join-Path $Data 'state.json'
$Gh = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'GitHub CLI\gh.exe'
$log = Join-Path $Data 'updates.log'

function Write-UpdateLog([string]$Message) {
    $text = $Message -replace '[\r\n]+',' '
    if ((Test-Path $log) -and (Get-Item $log).Length -gt 256KB) {
        [IO.File]::Move($log, "$log.old", $true)
    }
    Add-Content -LiteralPath $log -Value ("{0:s}  {1}" -f (Get-Date), $text)
}

function Show-Notice([string]$Title, [string]$Description) {
    $null = Show-ForkPrompt -Title $Title -Description $Description -Action 'Закрыть' -Manual:$Manual
}

function Start-ConflictCheck($Result) {
    # Optional on-demand task registered separately by the desktop user.
    $task = Get-ScheduledTask -TaskPath '\' -TaskName 'WinRust Fork Conflict' -ErrorAction SilentlyContinue
    if (!$task -or $task.Principal.RunLevel -ne 'Limited' -or !$task.Settings.Enabled) { return $false }
    $eventInfo = Get-MergeConflict $Result.Failure $Result.Main
    if (!$eventInfo) { return $false }
    $request = Join-Path $Data 'merge-request.json'
    $key = "$($eventInfo.base)-$($eventInfo.source)"
    $reply = Join-Path $Data 'merge-result.json'
    if (Test-Path -LiteralPath $reply) {
        $last = Get-Content -Raw -LiteralPath $reply | ConvertFrom-Json
        if ($last.key -ceq $key -and $last.status -eq 'review') { return $false }
    }
    if ($task.State -ne 'Running') {
        Write-LocalJson $request $eventInfo
        Start-ScheduledTask -InputObject $task
        Write-UpdateLog "Sent conflict $key for review."
    }
    return $true
}

function Invoke-UpdateCheck {
    $state = Get-Content -LiteralPath $StatePath -Raw | ConvertFrom-Json -AsHashtable
    Restore-InterruptedUpdate $state
    $installed = $state.Installed
    $result = Find-Update $installed
    $update = $result.Update
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $state.Checked = $now
    $state.Main = $result.Main
    $state.Failure = $result.Failure
    $state.Available = $update.Sha
    Write-LocalJson $StatePath $state
    Write-UpdateLog "Checked $installed against $($result.Main). Candidate $($update.Sha). Failed run $($result.Failure)."
    if ($CheckOnly) { return }
    if ($result.Failure -and (Start-ConflictCheck $result)) {
        if ($Manual) { Show-Notice 'Проверяем конфликт' 'При объединении изменений возник конфликт. Текущая версия остаётся на месте.' }
        if (!$update) { return }
    }
    if (!$update) {
        if ($result.Failure) {
            if ($Manual -or $now -ge $state.WarnAfter) {
                $state.WarnAfter = $now + 86400
                Write-LocalJson $StatePath $state
                $choice = Show-ForkPrompt -Title 'Сборка остановлена' -Description 'GitHub не смог подготовить обновление. Текущая версия осталась на месте.' -Action 'Открыть отчёт' -Manual:$Manual
                if ($choice -eq 'accept') {
                    $url = "https://github.com/$Repo/actions/runs/$([long]$result.Failure)"
                    $browser = [Diagnostics.ProcessStartInfo]::new($url)
                    $browser.UseShellExecute = $true
                    $null = [Diagnostics.Process]::Start($browser)
                }
            }
        } elseif ($Manual) {
            Show-Notice 'Обновлений пока нет' "Установлена сборка $($installed.Substring(0,8)). Новых проверенных версий пока нет."
        }
        return
    }
    if (!$Manual -and $now -lt $state.RemindAfter) { return }
    $dir = Join-Path $Data ("download-" + [guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $dir
    try {
        $hashes = Get-VerifiedBuild $update $dir
        if (!(Test-SameFiles (Get-LiveHashes) $state.Hashes)) {
            throw 'Установленные файлы WinRust изменились. Сначала проверьте локальные изменения.'
        }
        $notes = @($update.Messages | ForEach-Object {
            $line = if ($_.Length -gt 90) { $_.Substring(0,89) + '…' } else { $_ }
            "• $line"
        }) -join [Environment]::NewLine
        $link = "https://github.com/$Repo/compare/$installed...$($update.Sha)"
        $message = "Сборка №$($update.Number) проверена. Панель и рабочий стол ненадолго перезапустятся. При выборе «Позже» напомним через день."
        $choice = Show-ForkPrompt -Title 'Доступно обновление' -Description $message -Action 'Установить' -Details $notes -Link $link -Manual:$Manual
        $state.RemindAfter = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + 86400
        Write-LocalJson $StatePath $state
        if ($choice -ne 'accept') {
            Write-UpdateLog "Deferred $($update.Sha)."
            return
        }
        if (Get-Process rust-settings,oxid-settings -ErrorAction SilentlyContinue) {
            Show-Notice 'Закройте настройки WinRust' 'Затем откройте «Проверить обновления WinRust» и повторите установку.'
            return
        }
        Install-VerifiedBuild $state $hashes $update $dir
        $state.RemindAfter = 0
        $state.Available = $null
        Write-LocalJson $StatePath $state
        Write-UpdateLog "Installed $($update.Sha)."
        Show-Notice 'WinRust обновлён' "Установлена сборка №$($update.Number). Фоновые программы обновятся при следующем входе в Windows."
    } finally {
        # Only remove the files we created, never traverse arbitrary subdirectories.
        if (!((Get-Item -LiteralPath $dir).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            foreach ($leaf in @('request.json','package.zip') + @($Names | ForEach-Object { "$_.exe" })) {
                [IO.File]::Delete((Join-Path $dir $leaf))
            }
            try { [IO.Directory]::Delete($dir, $false) } catch { Write-UpdateLog 'Could not remove temporary folder.' }
        }
    }
}

$mutex = [Threading.Mutex]::new($false,'Local\WinRust.ForkUpdate')
$acquired = $false
try {
    try { $acquired = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $acquired = $true }
    if (!$acquired) {
        if ($Manual) { Show-Notice 'Проверка уже запущена' 'Дождитесь завершения текущей проверки.' }
        return
    }
    $admin = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if ($admin.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Откройте проверку от обычного пользователя.'
    }
    Invoke-UpdateCheck
    [IO.File]::Delete((Join-Path $Data 'error.txt'))
} catch {
    $reason = $_.Exception.Message
    Write-UpdateLog "Error on line $($_.InvocationInfo.ScriptLineNumber) $reason"
    $flag = Join-Path $Data 'error.txt'
    $warn = !(Test-Path -LiteralPath $flag) -or ((Get-Date) - (Get-Item $flag).LastWriteTime).TotalHours -ge 24
    if ($Manual -or $warn) {
        Set-Content -LiteralPath $flag -Value $reason
        if (!$CheckOnly) { Show-Notice 'Не удалось обновить WinRust' $reason }
    }
    exit 1
} finally {
    if ($acquired) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
