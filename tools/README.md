# tools/

## check_release.ps1

Команды выполняются из корня репозитория в Windows. Для проверки готового
выпуска без записи файлов запустите `powershell -File tools\check_release.ps1 -Verify`.
Нужна история Git, чтобы проверить происхождение EXE.

### Что входит в сборку

При смене входов сверяйте скрипты сборки со списками `$exeDeps` и `$commonDeps` в
[check_release.ps1](check_release.ps1). Включайте туда новые зависимости.

| Артефакт | Сборщик и входные файлы |
| --- | --- |
| `ffmpeg/_VideoConverter_v22.exe` | [ffmpeg/build_exe.ps1](../ffmpeg/build_exe.ps1) упаковывает [форму](../ffmpeg/FFmpeg_Converter_run_win_v22.ps1), [воркер](../ffmpeg/FFmpeg_Converter_script.ps1), [пути состояния](../ffmpeg/state_paths.ps1), [обрезку субтитров](../ffmpeg/subtitle_window.ps1), клиенты [конвертации](../ffmpeg/remote_client.ps1) и [ASR](../ffmpeg/asr_client.ps1), [значок](../ffmpeg/converter.ico) |
| `yt-dlp/_VideoDownloader_v22.exe` | [yt-dlp/build_exe.ps1](../yt-dlp/build_exe.ps1) упаковывает [загрузчик](../yt-dlp/Downloading_from_YouTube_v22.ps1) и [значок](../yt-dlp/downloader.ico) |
| Оба EXE | [_build_common.ps1](_build_common.ps1) задаёт версию и проверяет [локальную копию ps2exe](ps2exe.ps1). Исходники значков описаны [ниже](#make_iconsps1) |

У [конвертера](../ffmpeg/rust/README.md#сборка) и [загрузчика](../yt-dlp/rust/README.md#сборка) на Rust отдельные локальные манифесты. Для пересборки нужен клон репозитория.

## rust_build.py

Оба сценария `build.py` вызывают [общий сборщик](rust_build.py). Он берёт версию из
[_build_common.ps1](_build_common.ps1), запускает Cargo с закреплёнными зависимостями,
добавляет ресурсы Windows, пересчитывает контрольную сумму PE и записывает SHA-256.
Параметр `--out` позволяет проверить сборку во временном каталоге.

## Общие модули Rust

В крейте [video-common](rust/Cargo.toml) находятся [чтение INI](rust/ini.rs),
[управление процессами](rust/process.rs), [элементы Win32](rust/window.rs)
и [диалог выбора папки](rust/folder.rs). При изменении крейта проверяйте оба приложения.

## privacy-scan.sh

Из корня клона выполните `bash tools/privacy-scan.sh`. [Скрипт](privacy-scan.sh)
проверяет отслеживаемые текстовые файлы на частные IPv4-адреса и адреса почты.
Личный список исключённых из публикации строк применяется локальным хуком Git.

Сторонние программы пользователь обновляет отдельно.

### Порядок выпуска

1. Зафиксируйте изменения исходников, включая заново созданные значки, если они менялись.
   Проверьте `git status --porcelain`. Полная сборка требует чистого дерева.
2. Запустите `powershell -File tools\check_release.ps1`. Скрипт находит Bash из Git for Windows,
   выполняет [полный уровень](../tests/TESTING.md#как-устроен-прогон) с `STRICT_SKIP=1`,
   собирает оба EXE, сверяет версии и суммы и записывает [release-manifest.json](../release-manifest.json).
   Манифест связывает артефакты с коммитом исходников, версией сборки и проверенной копией ps2exe.
3. Проверьте результат с `-Verify`. После правок GUI проверьте запуск собранной
   программы [на машине с Kaspersky](../docs/knowledge-base.md). Отдельно
   зафиксируйте оба EXE, оба `.sha256` и манифест, например коммитом
   «v22: пересборка обоих EXE после обновления конвертера».

Отдельные команды `powershell -File ffmpeg\build_exe.ps1` и `powershell -File yt-dlp\build_exe.ps1`
полезны для пробной сборки в отдельном рабочем дереве. Каждая заменяет EXE и
его сумму, оставляя прежний манифест. В CI такие сборки идут после проверки
закоммиченных артефактов. ps2exe не гарантирует совпадение байтов повторных сборок.

`-SkipTests` пропускает тесты, сохраняя требование чистого дерева.
`-ManifestOnly` перезаписывает существующий манифест только после проверки
прежнего коммита, входов, версии, компилятора, EXE и их сумм. При устаревших
артефактах нужна полная пересборка. Перед выпуском выполните все шаги выше.

### Возврат к предыдущей версии

Версия в имени нужна для ярлыков и запуска двух выпусков рядом. Для возврата
возьмите проверенный коммит выпуска в отдельном рабочем дереве вместе с его
EXE, суммами и манифестом. Выполните там `-Verify`. Сохраните местные настройки
и результаты пользователя. Сборка и проверка ничего не публикуют.

## amsi_probe.ps1

Диагностика ложных срабатываний антивируса. Перед исполнением PowerShell отдаёт весь
текст скрипта антивирусу через AMSI; при отказе сообщение
«This script contains malicious content and has been blocked by your antivirus software»
указывает на `line:1`, то есть на начало скрипта, а не на место проблемы. Probe скармливает
антивирусу куски файла и печатает, какие именно получают вердикт.

```powershell
powershell -ExecutionPolicy Bypass -File tools\amsi_probe.ps1 yt-dlp\Downloading_from_YouTube_v22.ps1
```

Запускать на машине, где ошибка воспроизводится. Ни одна строка проверяемого файла
не выполняется ни в одном режиме.

Режимов два, и по умолчанию работает **Compile**:

- `Compile` (умолчание) — куски компилируются как КОД (`[ScriptBlock]::Create`).
  Разбор без исполнения. Ловит и сигнатуры в тексте, и правила, которые смотрят
  на структуру кода.
- `Comment` — куски оборачиваются в блочный комментарий `<# … #>`: текст доходит
  до антивируса дословно, но кодом не является. Ловит только текстовые сигнатуры.

Прежняя редакция этого раздела называла обёртку в комментарий единственным
поведением — то есть описывала НЕ тот режим, который запускается по умолчанию.

## make_icons.ps1

Рисует значки обоих EXE — `ffmpeg/converter.ico` и `yt-dlp/downloader.ico` — средствами
`System.Drawing`: без внешнего редактора и без чужих логотипов. Кадры 16–64 px хранятся
32-битным DIB, 256 px — PNG; кадры 16/24/32 px заданы по пиксельной сетке, а не масштабом
мастера. Оба файла коммитятся и числятся в `$exeDeps` у `check_release.ps1`, поэтому после
запуска пересобираются оба EXE.

```powershell
powershell -File tools\make_icons.ps1
```

## _build_common.ps1

Единый источник пинов сборки: `$script:Ps2ExeSha`, `$script:Ps2ExeCommit`,
`$script:BuildVersion`. Dot-source'ится из обоих `build_exe.ps1` и из `check_release.ps1`.

## ps2exe.ps1

Vendored copy of [MScholtes/PS2EXE](https://github.com/MScholtes/PS2EXE) (MIT License) —
used by `ffmpeg/build_exe.ps1` and `yt-dlp/build_exe.ps1` to compile the PS1 GUIs into EXEs.

- **Source:** `https://raw.githubusercontent.com/MScholtes/PS2EXE/<commit>/Module/ps2exe.ps1`
- **Upstream base commit:** `d32d5ce21c458696e860a7533943b1466d925be9` (2025-08-21)
- **SHA256 (vendored, patched artifact):** `D9EBC34E7AE83FDE75DE935175A333745B3D8DDD04900F47DD267036B5527F53`

The vendored file is the upstream base commit **plus local patches**, so its SHA256 does **not**
match the raw upstream file; the hash above is of the patched artifact actually shipped in this
repo, while the commit identifies the upstream base it was derived from. The patches:

- **Assembly metadata** — `\`, `"` and real CR/LF/TAB are escaped, so no value can break out of
  a C# string literal.
- **`-embedFiles`** — the target path sits inside a verbatim literal `@"…"`, where a quote is
  closed by doubling, not by a backslash; the resource name sits inside a regular literal and
  gets the metadata escaping. Without this a quote in the target path broke out of the literal.
- **`-conHost`** — STDERR is connected through `OpenStandardError` instead of
  `OpenStandardOutput`, which pushed error output down stdout.
- **Relaunch from PowerShell Core** — parameters are serialized into the `powershell.exe`
  command in single quotes with doubled apostrophes (strings and `-embedFiles` keys/values
  alike); a double quote is moved out of the literal by `[char]34` concatenation, so the command
  line contains no `"` at all; apostrophes in `$PSScriptRoot` and the command name are escaped too.

The build scripts verify this SHA256 before dot-sourcing the file. It is vendored (not
downloaded at build time) to avoid executing a moving remote `master` script — a supply-chain
risk for a public repo.

The single source of truth for the pinned SHA256/commit and `BuildVersion` is
[`tools/_build_common.ps1`](_build_common.ps1) (`$script:Ps2ExeSha` / `$script:Ps2ExeCommit` /
`$script:BuildVersion`); `ffmpeg/build_exe.ps1`, `yt-dlp/build_exe.ps1` and `check_release.ps1`
dot-source it. The values quoted here **mirror** that file for documentation;
`tests/common/test_guardrails.sh` fails when the mirror and the pin drift apart.

### Updating

1. Download the new version from a specific commit/tag (not `master`).
2. Review the diff; re-apply the local patches listed above that are still needed.
3. Update the pin in `tools/_build_common.ps1` (`$script:Ps2ExeSha` / `$script:Ps2ExeCommit`) —
   the canonical source — then refresh the mirrored values in this README.
