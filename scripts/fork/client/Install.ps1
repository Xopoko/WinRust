function Get-InstalledFiles {
    $win = [Environment]::GetFolderPath('ProgramFiles')
    $local = [Environment]::GetFolderPath('LocalApplicationData')
    $result = [ordered]@{}
    foreach ($name in $Names) {
        $base = switch ($name) {
            { $_ -in 'rust-explorer','rs-shell' } { Join-Path $win 'rust-explorer'; break }
            { $_ -in 'rust-settings','rs-wallpaper' } { Join-Path $win 'rust-settings'; break }
            'view-bar-spotify' { Join-Path $local 'WinRust\spotify-widget'; break }
            default { Join-Path $win 'topbar' }
        }
        $result[$name] = Join-Path $base "$name.exe"
    }
    return $result
}

function Get-LiveHashes {
    $paths = Get-InstalledFiles
    $result = [ordered]@{}
    foreach ($name in $Names) {
        $file = Get-Item -LiteralPath $paths[$name]
        if (($file.Attributes -bor $file.Directory.Attributes) -band [IO.FileAttributes]::ReparsePoint) {
            throw 'Папка или программа оказалась ссылкой.'
        }
        $result[$name] = (Get-FileHash -LiteralPath $file.FullName).Hash
    }
    return $result
}

function Test-SameFiles($First, $Second) {
    foreach ($name in $Names) {
        if (!$First[$name] -or $First[$name] -ne $Second[$name]) { return $false }
    }
    return $true
}

function Write-LocalJson([string]$Path, $Value) {
    $tmp = "$Path.$([guid]::NewGuid().ToString('N'))"
    [IO.File]::WriteAllText($tmp, ($Value | ConvertTo-Json -Depth 6))
    [IO.File]::Move($tmp,$Path,$true)
}

function Restore-InterruptedUpdate($State) {
    $journal = Join-Path $Data 'pending.json'
    if (!(Test-Path -LiteralPath $journal)) { return }
    $pending = Get-Content -Raw -LiteralPath $journal | ConvertFrom-Json -AsHashtable
    $live = Get-LiveHashes
    if (Test-SameFiles $live $pending.new) {
        $State.Installed = $pending.sha
        $State.Hashes = $pending.new
        Write-LocalJson $StatePath $State
    } elseif (!(Test-SameFiles $live $pending.old)) {
        throw 'Обновление прервалось. Проверьте файлы оболочки перед следующей попыткой.'
    }
    Remove-Item -LiteralPath $journal
}

function Install-VerifiedBuild($State, $Hashes, $Info, [string]$Directory) {
    $old = Get-LiveHashes
    if (!(Test-SameFiles $old $State.Hashes)) {
        throw 'После последней установки файлы WinRust изменились. Обновление остановлено.'
    }
    $record = @{ sha=$Info.Sha; old=$old; new=$Hashes }
    $request = Join-Path $Directory 'request.json'
    Write-LocalJson $request $record
    $expected = (Get-FileHash -LiteralPath $request).Hash
    $helper = Join-Path $PSScriptRoot 'Apply.ps1'
    & $helper -Request $request -Expected $expected -CheckOnly
    $journal = Join-Path $Data 'pending.json'
    Write-LocalJson $journal $record

    # Only the unelevated process touches the user profile. The replacement takes
    # effect at the next launch if the widget is already running.
    $widget = 'view-bar-spotify'
    $live = (Get-InstalledFiles)[$widget]
    $id = [guid]::NewGuid().ToString('N')
    $stage = "$live.new-$id"
    $backup = "$live.old-$id"
    $moved = $false
    $done = $false
    try {
        [IO.File]::Copy((Join-Path $Directory "$widget.exe"),$stage,$false)
        if ((Get-FileHash -LiteralPath $stage).Hash -ne $Hashes[$widget]) { throw 'Изменился виджет.' }
        [IO.File]::Move($live,$backup)
        $moved = $true
        [IO.File]::Move($stage,$live)
        $opts = '-NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -File "' + $helper +
            '" -Request "' + $request + '" -Expected ' + $expected
        $child = Start-Process -FilePath "$PSHOME\pwsh.exe" -Verb RunAs -WindowStyle Hidden -PassThru -Wait -ArgumentList $opts -WorkingDirectory $PSHOME
        if ($child.ExitCode -ne 0) { throw 'Не удалось обновить файлы в Program Files. Проверьте запуск панели.' }
        $done = $true
        if (!(Test-SameFiles (Get-LiveHashes) $Hashes)) { throw 'Не удалось подтвердить установку всех компонентов.' }
        $State.Installed = $Info.Sha
        $State.Hashes = $Hashes
        Write-LocalJson $StatePath $State
        try { [IO.File]::Move($backup,"$live.previous-update",$true) } catch { Write-Warning $_ }
        Remove-Item -LiteralPath $journal
    } finally {
        if (!$done -and $moved) {
            if (Test-Path -LiteralPath $live) { [IO.File]::Move($live,$stage) }
            [IO.File]::Move($backup,$live)
        }
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage }
    }
}
