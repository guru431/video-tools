# check_release.ps1 — release hygiene helper для публичного репозитория.
#
#   .\tools\check_release.ps1              # тесты + сборка обоих EXE + манифест + сверка
#   .\tools\check_release.ps1 -SkipTests   # без прогона тестов
#   .\tools\check_release.ps1 -ManifestOnly # перезапись проверенного манифеста без пересборки
#   .\tools\check_release.ps1 -Verify       # только проверка, без записи
#
# Пишет release-manifest.json (провенанс: source commit, BuildVersion, ps2exe commit/SHA,
# SHA256 каждого артефакта) и сверяет .sha256 sidecar'ы с текущими EXE.
[CmdletBinding()]
param([switch]$ManifestOnly, [switch]$SkipTests, [switch]$Verify)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_build_common.ps1')
$root = Split-Path -Parent $PSScriptRoot

$exes = @(
    @{ Path = 'ffmpeg/_VideoConverter_v22.exe';  Source = 'ffmpeg/FFmpeg_Converter_run_win_v22.ps1' },
    @{ Path = 'yt-dlp/_VideoDownloader_v22.exe'; Source = 'yt-dlp/Downloading_from_YouTube_v22.ps1' }
)
function Get-Sha256([string]$p) { (Get-FileHash -Algorithm SHA256 -LiteralPath $p).Hash }

# Из каких файлов собирается каждый EXE. Совпадение SHA256 с sidecar'ом говорит
# лишь «EXE не подменён после сборки» — оно ничего не говорит о том, СОБРАН ли он
# из текущих исходников. Ровно так в репозиторий уже попадала пара «правка в
# script.ps1 + старый EXE»: тесты зелёные (они гоняют .ps1), манифест сходится,
# а пользователь EXE получает поведение прошлой версии. Сверяем провенанс:
# коммит сборки обязан быть НЕ СТАРШЕ последнего коммита, тронувшего исходник.
$commonDeps = @("tools/_build_common.ps1", "tools/ps2exe.ps1")
$exeDeps = @{
    'ffmpeg/_VideoConverter_v22.exe'  = @(
        'ffmpeg/FFmpeg_Converter_run_win_v22.ps1',
        'ffmpeg/FFmpeg_Converter_script.ps1',
        'ffmpeg/remote_client.ps1',
        'ffmpeg/asr_client.ps1',
        'ffmpeg/state_paths.ps1',
        'ffmpeg/subtitle_window.ps1',
        'ffmpeg/converter.ico', 'ffmpeg/build_exe.ps1')
    'yt-dlp/_VideoDownloader_v22.exe' = @(
        'yt-dlp/Downloading_from_YouTube_v22.ps1',
        'yt-dlp/downloader.ico', 'yt-dlp/build_exe.ps1')
}

function Get-StaleExeSources {
    param([string]$Commit)
    $stale = @()
    if (-not $Commit -or $Commit -eq 'unknown') { return $stale }
    foreach ($e in $exes) {
        foreach ($dep in ($exeDeps[$e.Path] + $commonDeps)) {
            $last = ''
            # try/catch, а не проверка кода: под $ErrorActionPreference = 'Stop'
            # любой stderr от git — терминирующая ошибка (см. ниже про dubious ownership).
            try { $last = (& git -C $root log -1 --format=%H -- $dep 2>$null | Out-String).Trim() } catch { $last = '' }
            # Пустой ответ — git не выполнился (dubious ownership, нет репозитория) либо
            # у исходника нет ни одного коммита: свежесть EXE в обоих случаях НЕ
            # проверена. Раньше зависимость здесь пропускалась, и проверка проходила
            # вхолостую — устаревший EXE уезжал в выпуск ровно в том случае, ради
            # которого она заведена.
            if (-not $last) {
                $stale += "$($e.Path): git не назвал последний коммит $dep (не выполнился либо файл не закоммичен) — свежесть EXE не проверена"
                continue
            }
            # Код 1 — «не предок» (исходник новее сборки); всё прочее, включая
            # исключение, — git не выполнился, и это тоже отказ, но с другой причиной.
            $rc = -1
            try {
                & git -C $root merge-base --is-ancestor $last $Commit 2>$null
                $rc = $LASTEXITCODE
            } catch { $rc = -1 }
            $short = $Commit.Substring(0, [Math]::Min(8, $Commit.Length))
            if ($rc -eq 1) {
                $stale += "$($e.Path): собран на $short, а $dep изменён позже (в $($last.Substring(0,8)))"
            } elseif ($rc -ne 0) {
                $stale += "$($e.Path): git не сравнил коммит сборки $short с $dep — свежесть EXE не проверена"
            }
        }
    }
    return $stale
}

# Явно находит bash из Git for Windows. Голый `& bash` на Windows с установленным WSL
# резолвится в System32\bash.exe (WSL) — другое окружение: пути не транслируются, а
# STRICT_SKIP не отрабатывает как в CI, и release-проверка молча зеленеет с пропущенными
# CMD/PS1 suite'ами. Ищем msys-bash по расположению git.exe и стандартным путям установки.
function Resolve-GitBash {
    $cands = @()
    $git = Get-Command git -ErrorAction SilentlyContinue
    if ($git) {
        $d = Split-Path -Parent $git.Source   # <root>\cmd или <root>\bin
        $r = Split-Path -Parent $d            # <root>
        $cands += (Join-Path $r 'bin\bash.exe')
        $cands += (Join-Path $r 'usr\bin\bash.exe')
    }
    $cands += 'C:\Program Files\Git\bin\bash.exe'
    $cands += 'C:\Program Files (x86)\Git\bin\bash.exe'
    foreach ($c in $cands) { if ($c -and (Test-Path -LiteralPath $c)) { return $c } }
    return $null
}

Push-Location $root
try {
    # Провенанс считаем по состоянию ДО сборки: сборка меняет tracked EXE/манифест, и
    # `status` после неё ВСЕГДА грязный — вычисленный там dirty бессмыслен. Грязный ВХОД
    # (незакоммиченные правки исходников) делает провенанс недостоверным → отказ.
    $commit = ''
    try { $commit = (& git -C $root rev-parse HEAD 2>$null).Trim() } catch { $commit = 'unknown' }
    # try/catch обязателен: под $ErrorActionPreference = 'Stop' ЛЮБОЙ stderr от git
    # (например «detected dubious ownership in repository») превращается в
    # терминирующую ошибку и роняет скрипт целиком — даже при -ManifestOnly, где
    # значение $dirty вообще не используется.
    $dirty = $false
    try { $dirty = [bool](& git -C $root status --porcelain 2>$null) } catch { $dirty = $true }

    if ($ManifestOnly -or $Verify) {
    Assert-Ps2Exe (Join-Path $PSScriptRoot "ps2exe.ps1")
        $manifestOld = Join-Path $root 'release-manifest.json'
        $old = Get-Content -LiteralPath $manifestOld -Raw | ConvertFrom-Json
        $builtAt = $old.source_commit
        if ($builtAt -notmatch '^[0-9a-f]{40,64}$' -or $old.source_tree_dirty) {
            throw 'Провенанс EXE отсутствует. Требуется пересборка.'
        }
        if ($old.build_version -ne $script:BuildVersion -or
            $old.ps2exe.commit -ne $script:Ps2ExeCommit -or $old.ps2exe.sha256 -ne $script:Ps2ExeSha) {
            throw 'Изменились версия или компилятор EXE. Требуется пересборка.'
        }
        $stale = Get-StaleExeSources $builtAt
        $sourcePaths = @($commonDeps + $exeDeps['ffmpeg/_VideoConverter_v22.exe'] + $exeDeps['yt-dlp/_VideoDownloader_v22.exe'])
        $changes = & git -C $root status --porcelain -- @sourcePaths
        if ($LASTEXITCODE -ne 0 -or $changes) { throw 'Изменились незакоммиченные входы сборки EXE.' }
        if ($stale.Count -gt 0) { throw ("EXE устарели: " + ($stale -join "; ")) }
        $commit = $builtAt
        $dirty = $false
    } else {
        if ($dirty) { throw "рабочее дерево не чистое ДО сборки — зафиксируйте/уберите правки, иначе провенанс манифеста недостоверен" }
        if (-not $SkipTests) {
            Write-Host "== Тесты =="
            $bash = Resolve-GitBash
            if (-not $bash) {
                throw "Git-for-Windows bash не найден (голый bash резолвится в WSL — иное окружение, STRICT_SKIP не отработает). Установите Git for Windows."
            }
            # Как в Windows CI, каждый skip_required даёт провал, даже при
            # частичном пропуске набора. Обычные skip остаются в отчёте.
            # Переменная живёт только на время прогона: $env: — это окружение ПРОЦЕССА,
            # и без восстановления она доставалась бы обеим сборкам ниже, а при запуске
            # из открытой консоли (.\tools\check_release.ps1) — и всей сессии после.
            $prevStrict = $env:STRICT_SKIP
            $env:STRICT_SKIP = '1'
            try {
                & $bash tests/run_tests.sh
                $testsRc = $LASTEXITCODE
            } finally {
                if ($null -eq $prevStrict) { Remove-Item -LiteralPath Env:STRICT_SKIP -ErrorAction SilentlyContinue }
                else { $env:STRICT_SKIP = $prevStrict }
            }
            if ($testsRc -ne 0) { throw "тесты провалены (rc=$testsRc)" }
        }
        Write-Host "== Сборка EXE =="
        # После КАЖДОЙ сборки сразу проверяем $LASTEXITCODE: последовательные native-вызовы
        # иначе маскируют провал первой сборки успехом второй (rc второй перетирает rc первой).
        & powershell -ExecutionPolicy Bypass -File (Join-Path $root 'ffmpeg/build_exe.ps1')
        if ($LASTEXITCODE -ne 0) { throw "сборка ffmpeg EXE провалена (rc=$LASTEXITCODE)" }
        & powershell -ExecutionPolicy Bypass -File (Join-Path $root 'yt-dlp/build_exe.ps1')
        if ($LASTEXITCODE -ne 0) { throw "сборка yt-dlp EXE провалена (rc=$LASTEXITCODE)" }
    }

    $artifacts = @()
    foreach ($e in $exes) {
        $full = Join-Path $root $e.Path
        if (-not (Test-Path -LiteralPath $full)) { throw "не найден артефакт: $($e.Path)" }
        $version = [Diagnostics.FileVersionInfo]::GetVersionInfo($full).FileVersion
        if ($version -ne $script:BuildVersion) { throw "Неверная FileVersion у $($e.Path): $version" }
        $sha = Get-Sha256 $full
        if ($ManifestOnly -or $Verify) {
            $saved = @($old.artifacts | Where-Object { $_.path -ceq $e.Path })
            if ($saved.Count -ne 1 -or $saved[0].sha256 -ne $sha) {
                throw "EXE не совпадает с артефактом манифеста: $($e.Path)"
            }
        }
        $sc = "$full.sha256"
        if (Test-Path -LiteralPath $sc) {
            $want = ((Get-Content -LiteralPath $sc -Raw) -split '\s+')[0]
            if ($want.ToUpper() -ne $sha.ToUpper()) {
                throw "sidecar не совпадает для $($e.Path): sidecar=$want факт=$sha"
            }
        } else {
            throw "нет sidecar $($e.Path).sha256"
        }
        $artifacts += [ordered]@{ path = $e.Path; source = $e.Source; sha256 = $sha }
    }

    $manifest = [ordered]@{
        build_version = $script:BuildVersion
        source_commit = $commit
        source_tree_dirty = $dirty
        ps2exe = [ordered]@{ commit = $script:Ps2ExeCommit; sha256 = $script:Ps2ExeSha }
        artifacts = $artifacts
    }
    # Последний барьер: даже после сборки провенанс должен сходиться. Не сойдётся он
    # ровно в одном случае — сборка шла не из HEAD (например, EXE собран в другой ветке).
    $stale = Get-StaleExeSources $commit
    if ($stale.Count -gt 0) {
        throw ("провенанс не сходится — EXE не соответствует исходникам:`n  " + ($stale -join "`n  "))
    }

    if ($Verify) {
        Write-Host "Провенанс и контрольные суммы EXE проверены."
        return
    }

    $manifestPath = Join-Path $root 'release-manifest.json'
    # Без BOM: Set-Content -Encoding UTF8 в PS 5.1 пишет EF BB BF, и внешние читатели
    # манифеста (jq и т. п.) спотыкаются на первом байте. Перевод строки в конце — как
    # был у Set-Content.
    [System.IO.File]::WriteAllText($manifestPath, (($manifest | ConvertTo-Json -Depth 6) + "`r`n"), (New-Object System.Text.UTF8Encoding $false))

    Write-Host ""
    Write-Host "release-manifest.json обновлён:"
    Write-Host "  BuildVersion : $($script:BuildVersion)"
    Write-Host "  ps2exe       : $($script:Ps2ExeCommit) ($($script:Ps2ExeSha.Substring(0,16))...)"
    Write-Host "  source commit: $commit"
    Write-Host "  tree dirty   : $dirty"
    foreach ($a in $artifacts) { Write-Host "  $($a.path) : $($a.sha256)" }
    if ($dirty) { Write-Host "ПРИМЕЧАНИЕ: рабочее дерево не чистое (ManifestOnly: провенанс отражает ГРЯЗНЫЙ вход)." }
}
finally {
    Pop-Location
}
