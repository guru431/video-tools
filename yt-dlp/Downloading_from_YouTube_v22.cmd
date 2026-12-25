@echo off
rem Кодовую страницу консоли ЗАПОМИНАЕМ и восстанавливаем при выходе: скрипт
rem запускают и из уже открытого окна cmd, где 65001 ломает вывод последующих
rem команд (кириллица в dir/type). Тот же принцип — для color.
rem `<nul` обязателен: дочерний процесс `for /f` наследует stdin скрипта, и без
rem него `chcp` съедал перенаправленный ввод — все последующие `set /p` читали
rem пустоту, то есть скрипт нельзя было прогнать не-интерактивно вовсе
rem (tests/yt-dlp/test_15_cmd_smoke.sh). То же правило — у остальных `for /f` ниже.
for /f "tokens=2 delims=:." %%c in ('chcp ^<nul') do set "_orig_cp=%%c"
chcp 65001 >nul 2>&1
rem %~dp0 снимаем ДО setlocal: под EnableDelayedExpansion путь скрипта с "!"
rem (C:\...\bang!dir\) терял эти символы — folder уезжал в несуществующий
rem каталог, а `if exist "%~dp0yt-dlp.exe"` становилось ложным, и бинарники
rem рядом со скриптом игнорировались молча.
set "SCRIPT_DIR=%~dp0"
setlocal EnableDelayedExpansion

:: ============================================================================
:: download.cmd — Интерактивный загрузчик YouTube видео (Windows)
:: Поддержка: выбор качества, cookies, прокси, AI-перевод аудиодорожки
:: ============================================================================

set "folder=!SCRIPT_DIR!_video_"
:: Бинарь yt-dlp: сначала рядом со скриптом (yt-dlp.exe), потом из PATH
set "dlp=yt-dlp"
if exist "!SCRIPT_DIR!yt-dlp.exe" set "dlp=!SCRIPT_DIR!yt-dlp.exe"
set "proxy="
set "cookie_arg="
set "translate_arg="

echo.
echo =========================================
echo    YouTube Downloader (Windows CLI)
echo =========================================
echo.

:: ── URL ──────────────────────────────────────────────────────────────────
set "url="
set /p "url=URL видео/плейлиста: "
rem if defined (а не "%url%"=="") — immediate-раскрытие %url% в кавычках условия
rem допускало инъекцию: кавычка в URL закрывала кавычки сравнения и открывала & команду.
if not defined url (
    color 04
    echo.
    echo ОШИБКА: URL обязателен^^!
    echo.
    pause
    call :restore_console
    exit /b 1
)
rem Валидация URL: только схемы http(s):// и без кавычек. Всё делается средствами
rem самого CMD через delayed expansion — ни temp-файла, ни внешнего процесса.
rem Прежняя версия писала URL в %temp% и звала findstr: лишний I/O, зависимость от
rem findstr и мусор в temp, если del не дошёл (падение между строками).
rem F14. Схемы сверяем ТОЧНО (срез фиксированной длины). Прежний regex ^https*://
rem принимал httpsss://, httpss:// и т.п. (s* = ноль-или-более 's').
set "_urlok="
if /i "!url:~0,7!"=="http://"  set "_urlok=1"
if /i "!url:~0,8!"=="https://" set "_urlok=1"
rem Кавычку ловим substring-заменой (findstr /c:"\"" ломает quote-tracking парсера).
set "_nq=!url:"=!"
if not "!url!"=="!_nq!" set "_urlok="
if not defined _urlok (
    color 04
    echo.
    echo ОШИБКА: URL должен начинаться с http:// или https:// и не содержать кавычек^^!
    echo.
    pause
    call :restore_console
    exit /b 1
)

:: ── Качество ─────────────────────────────────────────────────────────────
echo.
echo Качество (по умолчанию: 3):
echo   0  - Только аудио
echo   1  - Низкое (360p)
echo   2  - Среднее (480p)
echo   3  - Высокое (720p)
echo   4  - Очень высокое (1080p)
echo   5  - 2K (1440p)
echo   6  - 4K (2160p)
echo   91 - Только субтитры (RU)
echo   92 - Только субтитры (EN)
echo.
set "quality="
set /p "quality=Выберите номер: "
if not defined quality set "quality=3"
:: Whitelist допустимых номеров качества (защита от инъекции в if %quality%==N)
rem Сам whitelist — только через восклицательные знаки: процентное раскрытие идёт ДО
rem разбора строки, и ввод с кавычкой (x"=="x" echo X, затем амперсанд и rem)
rem закрывал кавычки сравнения и исполнял команду прямо здесь. То же у всех
rem whitelist ниже; после них значение — одна из цифр списка.
set "_ok="
for %%v in (0 1 2 3 4 5 6 91 92) do if "!quality!"=="%%v" set "_ok=1"
if not defined _ok set "quality=3"

:: ── Cookies ──────────────────────────────────────────────────────────────
echo.
echo Cookies (по умолчанию: 0):
echo   0 - Без cookies
echo   1 - Из браузера (Chrome)
echo   2 - Из браузера (Firefox)
echo   3 - Из браузера (Edge)
echo   4 - Из файла
echo.
set "cookie_choice="
set /p "cookie_choice=Выберите номер: "
if not defined cookie_choice set "cookie_choice=0"
:: Whitelist: отбрасываем всё, кроме допустимых номеров (защита от &|) в вводе)
set "_ok="
for %%v in (0 1 2 3 4) do if "!cookie_choice!"=="%%v" set "_ok=1"
if not defined _ok set "cookie_choice=0"

if "%cookie_choice%"=="1" set "cookie_arg=--cookies-from-browser chrome"
if "%cookie_choice%"=="2" set "cookie_arg=--cookies-from-browser firefox"
if "%cookie_choice%"=="3" set "cookie_arg=--cookies-from-browser edge"
if "%cookie_choice%"=="4" (
    set "cookie_path="
    set /p "cookie_path=Путь к файлу cookies: "
    rem «Копировать как путь» в проводнике даёт путь В КАВЫЧКАХ. Без снятия
    rem `if exist ""C:\dir with space\cookies.txt""` истинно, а argv yt-dlp получал
    rem `--cookies` + три отдельных токена: cookies не находились, а лишние «URL»
    rem ломали загрузку. Тот же приём, что и для url выше.
    if defined cookie_path set "cookie_path=!cookie_path:"=!"
    if not "!cookie_path!"=="" (
        if exist "!cookie_path!" (
            set "cookie_arg=--cookies "!cookie_path!""
        ) else (
            echo ПРЕДУПРЕЖДЕНИЕ: файл не найден, продолжаю без cookies
            set "cookie_arg="
        )
    )
)

:: ── Прокси ───────────────────────────────────────────────────────────────
echo.
set "proxy="
set /p "proxy=Прокси (Enter для пропуска): "

:: ── Фрагмент (начало + конец, каждое опционально) ────────────────────────
echo.
echo Скачать фрагмент ролика (формат: ЧЧ:ММ:СС, М:СС или секунды).
echo   Enter в обоих полях = весь ролик целиком
echo   только начало       = с TIME до конца ролика
echo   только конец        = с начала до TIME
echo   оба                 = вырезать фрагмент TIME1..TIME2
echo.
set "trim_start="
set "trim_end="
set "trim_start="
set /p "trim_start=Начало (Enter = с 0): "
set "trim_end="
set /p "trim_end=Конец  (Enter = до конца): "
rem Валидация формата времени: разрешены только цифры, ':' и '.'. Иначе значение
rem могло бы содержать '"' и сломать кавычки в --download-sections. Значение пишем
rem в файл редиректом (НЕ pipe: pipe порождает дочерний cmd, который ре-парсит '&').
rem Дискриминатор имени — !random!!random!, как fallback у манифеста и temp_dir:
rem одиночный %RANDOM% (0..32767) коллизию допускает, и два параллельных запуска
rem скармливали бы друг другу чужой ввод валидации. GUID через powershell здесь
rem НЕ берём, хотя у манифеста он основной: эта строка исполняется на КАЖДОМ
rem запуске (даже когда обрезка не нужна) и стоит в середине цепочки set /p, где
rem дочерний процесс на общем stdin — измеренная в этом проекте ловушка
rem (см. docs/constraints.md про `for /f` и stdin). Файл транзитный: создан, прочитан
rem findstr и удалён через несколько строк, поэтому 2^30 имён достаточно.
rem Грамматика формы — та же, что в .sh/.ps1: до трёх групп цифр через ':' и
rem необязательная дробная часть (N, N.F, N:N, N:N.F, N:N:N, N:N:N.F). findstr не
rem знает + ? {} — поэтому шесть шаблонов /c: (любой совпавший = годно), /x — вся
rem строка. Диапазоны (1:99:99) не проверяются: строгий разбор отложен.
set "_trimchk=%temp%\ytdlp_trimchk_!random!!random!.txt"
set "_tn=[0-9][0-9]*"
set "_tre=/c:"!_tn!" /c:"!_tn!\.!_tn!" /c:"!_tn!:!_tn!" /c:"!_tn!:!_tn!\.!_tn!" /c:"!_tn!:!_tn!:!_tn!" /c:"!_tn!:!_tn!:!_tn!\.!_tn!""
if not "!trim_start!"=="" (
    >"!_trimchk!" echo(!trim_start!
    findstr /r /x !_tre! "!_trimchk!" >nul || (echo [WARN] Некорректное время начала - игнорируется & set "trim_start=")
)
if not "!trim_end!"=="" (
    >"!_trimchk!" echo(!trim_end!
    findstr /r /x !_tre! "!_trimchk!" >nul || (echo [WARN] Некорректное время конца - игнорируется & set "trim_end=")
)
del "!_trimchk!" 2>nul
set "sections_arg="
if not "%trim_start%%trim_end%"=="" (
    set "kf="
    set "kf="
    set /p "kf=Точная обрезка (потребуется перекодирование)? [y/N]: "
    set "_from=0"
    set "_to=inf"
    if not "%trim_start%"=="" set "_from=%trim_start%"
    if not "%trim_end%"==""   set "_to=%trim_end%"
    set "sections_arg= --download-sections "*!_from!-!_to!""
    if /I "!kf!"=="y" set "sections_arg=!sections_arg! --force-keyframes-at-cuts"
)

:: ── AI-перевод ───────────────────────────────────────────────────────────
set "translate_choice=0"
if defined sections_arg goto :no_translation_prompt
if "%quality%"=="0" goto :no_translation_prompt
if "%quality%"=="91" goto :no_translation_prompt
if "%quality%"=="92" goto :no_translation_prompt
echo.
echo AI-перевод аудио (по умолчанию: 0):
echo   0 - Без перевода
echo   1 - Перевод RU (2 дорожки)
echo   2 - Перевод RU (смешанный)
echo   3 - Перевод RU (заменить оригинал)
echo   4 - Перевод EN (2 дорожки)
echo.
set "translate_choice="
set /p "translate_choice=Выберите номер: "
if not defined translate_choice set "translate_choice=0"
:: Whitelist допустимых номеров перевода
set "_ok="
for %%v in (0 1 2 3 4) do if "!translate_choice!"=="%%v" set "_ok=1"
if not defined _ok set "translate_choice=0"

:no_translation_prompt
set "translate_lang="
set "translate_mode="
if "%translate_choice%"=="1" (set "translate_lang=ru" & set "translate_mode=dual_track")
if "%translate_choice%"=="2" (set "translate_lang=ru" & set "translate_mode=mix")
if "%translate_choice%"=="3" (set "translate_lang=ru" & set "translate_mode=replace")
if "%translate_choice%"=="4" (set "translate_lang=en" & set "translate_mode=dual_track")
rem Громкости для режима mix (паритет с .sh/.ps1, где это original_volume/translation_volume).
rem CMD-вариант интерактивный (без config.ini), поэтому в режиме mix спрашиваем баланс
rem дорожек, как и остальные параметры — раньше значения были захардкожены и настроить
rem их из CLI было нельзя, в отличие от GUI. Enter = дефолт.
rem Валидация: только неотрицательное десятичное число (^[0-9]+(\.[0-9]+)?$). Иначе
rem ввод уходит в -filter_complex как есть и ffmpeg падает на каждом файле, а ввод с
rem кавычкой/^&^| ломал бы разбор всей команды.
set "translate_orig_vol=0.3"
set "translate_trans_vol=1.0"
if "%translate_mode%"=="mix" (
    set "_ov="
    set /p "_ov=Громкость оригинала [0.3]: "
    if defined _ov call :read_vol translate_orig_vol _ov
    set "_tv="
    set /p "_tv=Громкость перевода [1.0]: "
    if defined _tv call :read_vol translate_trans_vol _tv
    echo Баланс mix: оригинал=!translate_orig_vol!, перевод=!translate_trans_vol!
)
set "translate_orig_lang=en"

:: ── Определение платформы по URL ────────────────────────────────────────
set "platform=other"
rem F13. Платформу определяем по ХОСТУ, а не по всему URL: иначе
rem https://evil.tld/path/youtube.com/x ложно распознавался как YouTube (подстрока в
rem пути). URL уже прошёл валидацию схемы http(s):// выше, поэтому host — это 2-й
rem /-токен (scheme:// схлопывается). Затем отрезаем порт/креды (:, @) и query (?).
set "_host="
for /f "tokens=2 delims=/" %%h in ("!url!") do set "_host=%%h"
rem Сначала отбрасываем query/fragment, затем — user:pass ДО ПОСЛЕДНЕГО "@".
rem Прежний «первый токен по :?@ » ломался в обе стороны: у адреса с кредами
rem (схема, затем user:pass, затем собака и настоящий хост) хостом становился
rem "user" — платформа определялась как "other"; а адрес, где имя площадки стоит
rem В КРЕДАХ, а настоящий хост чужой, распознавался как YouTube. Ровно наоборот
rem тому, что обещает комментарий выше. Примеров с собакой здесь нет намеренно:
rem барьер приватности видит в них форму e-mail.
for /f "tokens=1 delims=?# " %%h in ("!_host!") do set "_host=%%h"
:_host_creds
if defined _host if not "!_host!"=="!_host:@=!" (
    set "_host=!_host:*@=!"
    goto :_host_creds
)
for /f "tokens=1 delims=: " %%h in ("!_host!") do set "_host=%%h"
rem Точное совпадение apex (youtube.com / youtu.be) либо суффикс поддомена
rem (.youtube.com / .youtu.be). Строковое сравнение, а не findstr: многопаттерновый
rem /R-regexp findstr здесь ненадёжен (ложно матчил notyoutube.com), а substring
rem (:~-N) надёжно якорит конец. notyoutube.com и youtube.com.evil.tld отсекаются.
if /I "!_host!"=="youtube.com"       set "platform=youtube"
if /I "!_host!"=="youtube-nocookie.com" set "platform=youtube"
if /I "!_host:~-21!"==".youtube-nocookie.com" set "platform=youtube"
if /I "!_host!"=="youtu.be"          set "platform=youtube"
if /I "!_host:~-12!"==".youtube.com" set "platform=youtube"
if /I "!_host:~-9!"==".youtu.be"     set "platform=youtube"

if "%quality%"=="91" goto :no_format_prompt
if "%quality%"=="92" goto :no_format_prompt
:: ── Пресет формата ───────────────────────────────────────────────────────
echo.
echo Формат (по умолчанию: 7):
echo   0  - avc1_best (авто лучший AVC1)
echo   1  - avc1_https (HTTPS, 30fps)
echo   2  - avc1_m3u8 (HLS, 30fps)
echo   3  - avc1_https_60fps (HTTPS, 60fps)
echo   4  - avc1_m3u8_60fps (HLS, 60fps)
echo   5  - avc1_https_60fps_hdr (HTTPS, 60fps, HDR)
echo   6  - old_combo (классические ID)
echo   7  - auto (YouTube=avc1_best, прочие=простой best)
echo.
set "fmt="
set /p "fmt=Выберите номер: "
if not defined fmt set "fmt=7"
:: Whitelist допустимых пресетов формата (далее значение идёт в if %fmt%==N)
set "_ok="
for %%v in (0 1 2 3 4 5 6 7) do if "!fmt!"=="%%v" set "_ok=1"
if not defined _ok set "fmt=7"

:: auto для YouTube = avc1_best
if "%fmt%"=="7" if "%platform%"=="youtube" set "fmt=0"

:no_format_prompt
:: ── Формат + Качество ───────────────────────────────────────────────────
set "save_settings="

:: Субтитры — не зависят от пресета
if "%quality%"=="91" (
rem F31. --write-subs запрашивает авторские субтитры, --write-auto-subs оставляет
rem автоматические как fallback. Раньше слался только auto-флаг — авторские
rem (обычно точнее) молча пропадали. Формат vtt здесь захардкожен по дизайну:
rem этот CLI интерактивный и config.ini не читает (санкционированное исключение).
    set "save_settings=--write-subs --write-auto-subs --sub-langs ru --sub-format vtt --skip-download"
    goto :format_done
)
if "%quality%"=="92" (
    set "save_settings=--write-subs --write-auto-subs --sub-langs en --sub-format vtt --skip-download"
    goto :format_done
)

:: avc1_best (по умолчанию)
:: Примечание: избегаем ext!=webm — символ ! съедается delayed expansion.
:: Используем ext=m4a с fallback на bestaudio (эквивалентно для YouTube).
:: CMD не умеет хранить < в значении SET без срабатывания редиректа при
:: %save_settings%-расширении — используем плейсхолдеры (LE для <=, Q для ")
:: и подменяем через string substitution после блока IF.
if %fmt%==0 (
    if %quality%==0 set "save_settings=-f bestaudio[ext=m4a]/bestaudio/best"
    if %quality%==1 set "save_settings=-f Qbestaudio[ext=m4a]+bestvideo[heightLE360][vcodec^=avc1]/bestaudio+bestvideo[heightLE360]Q"
    if %quality%==2 set "save_settings=-f Qbestaudio[ext=m4a]+bestvideo[heightLE480][vcodec^=avc1]/bestaudio+bestvideo[heightLE480]Q"
    if %quality%==3 set "save_settings=-f Qbestaudio[ext=m4a]+bestvideo[heightLE720][vcodec^=avc1]/bestaudio+bestvideo[heightLE720]Q"
    if %quality%==4 set "save_settings=-f Qbestaudio[ext=m4a]+bestvideo[heightLE1080][vcodec^=avc1]/bestaudio+bestvideo[heightLE1080]Q"
    if %quality%==5 set "save_settings=-f Qbestaudio[ext=m4a]+bestvideo[heightLE1440][vcodec^=avc1]/bestaudio+bestvideo[heightLE1440]Q"
    if %quality%==6 set "save_settings=-f Qbestaudio[ext=m4a]+bestvideo[heightLE2160][vcodec^=avc1]/bestaudio+bestvideo[heightLE2160]Q"
)
:: avc1_https
if %fmt%==1 (
    if %quality%==0 set "save_settings=-f 140"
    if %quality%==1 set "save_settings=-f 140+134"
    if %quality%==2 set "save_settings=-f 140+135/140+134"
    if %quality%==3 set "save_settings=-f 140+136/140+135/140+134"
    if %quality%==4 set "save_settings=-f 140+137/140+136/140+135/140+134"
    if %quality%==5 set "save_settings=-f Q140+264/bestvideo[heightLE1440][vcodec^=avc1]+bestaudio[ext=m4a]/best[heightLE1440]Q"
    if %quality%==6 set "save_settings=-f Q140+266/bestvideo[heightLE2160][vcodec^=avc1]+bestaudio[ext=m4a]/best[heightLE2160]Q"
)
:: avc1_m3u8
if %fmt%==2 (
    if %quality%==0 set "save_settings=-f 234"
    if %quality%==1 set "save_settings=-f 234+230"
    if %quality%==2 set "save_settings=-f 234+231/234+230"
    if %quality%==3 set "save_settings=-f 234+232/234+231/234+230"
    if %quality%==4 set "save_settings=-f Q270+234/bestvideo[protocol*=m3u8][heightLE1080]+bestaudio[protocol*=m3u8]/best[heightLE1080]Q"
    if %quality%==5 set "save_settings=-f Qbestvideo[protocol*=m3u8][heightLE1440]+bestaudio[protocol*=m3u8]/best[heightLE1440]Q"
    if %quality%==6 set "save_settings=-f Qbestvideo[protocol*=m3u8][heightLE2160]+bestaudio[protocol*=m3u8]/best[heightLE2160]Q"
)
:: avc1_https_60fps
if %fmt%==3 (
    if %quality%==0 set "save_settings=-f 140"
    if %quality%==1 set "save_settings=-f Q140+134/best[heightLE360]Q"
    if %quality%==2 set "save_settings=-f Q140+135/best[heightLE480]Q"
    if %quality%==3 set "save_settings=-f Q140+298/best[heightLE720]Q"
    if %quality%==4 set "save_settings=-f Q140+299/140+298/best[heightLE1080]Q"
    if %quality%==5 set "save_settings=-f Qbestvideo[heightLE1440][fpsGE50]+bestaudio[ext=m4a]/140+299/best[heightLE1440]Q"
    if %quality%==6 set "save_settings=-f Qbestvideo[heightLE2160][fpsGE50]+bestaudio[ext=m4a]/140+299/best[heightLE2160]Q"
)
:: avc1_m3u8_60fps
if %fmt%==4 (
    if %quality%==0 set "save_settings=-f 234"
    if %quality%==1 set "save_settings=-f Q234+309/bestvideo[heightLE360][fpsGE50]+bestaudio/best[heightLE360]Q"
    if %quality%==2 set "save_settings=-f Q234+310/234+309/bestvideo[heightLE480][fpsGE50]+bestaudio/best[heightLE480]Q"
    if %quality%==3 set "save_settings=-f Q234+311/234+310/234+309/bestvideo[heightLE720][fpsGE50]+bestaudio/best[heightLE720]Q"
    if %quality%==4 set "save_settings=-f Q234+312/234+311/234+310/234+309/bestvideo[heightLE1080][fpsGE50]+bestaudio/best[heightLE1080]Q"
    if %quality%==5 set "save_settings=-f Q234+313/234+312/234+311/234+310/234+309/bestvideo[heightLE1440][fpsGE50]+bestaudio/best[heightLE1440]Q"
    if %quality%==6 set "save_settings=-f Q234+314/234+313/234+312/234+311/234+310/234+309/bestvideo[heightLE2160][fpsGE50]+bestaudio/best[heightLE2160]Q"
)
:: avc1_https_60fps_hdr
if %fmt%==5 (
    if %quality%==0 set "save_settings=-f 234"
    if %quality%==1 set "save_settings=-f Q234+696/bestvideo[heightLE360][fpsGE50]+bestaudio/best[heightLE360]Q"
    if %quality%==2 set "save_settings=-f Q234+697/234+696/bestvideo[heightLE480][fpsGE50]+bestaudio/best[heightLE480]Q"
    if %quality%==3 set "save_settings=-f Q234+698/234+697/234+696/bestvideo[heightLE720][fpsGE50]+bestaudio/best[heightLE720]Q"
    if %quality%==4 set "save_settings=-f Q234+699/234+698/234+697/234+696/bestvideo[heightLE1080][fpsGE50]+bestaudio/best[heightLE1080]Q"
    if %quality%==5 set "save_settings=-f Q234+700/234+699/234+698/234+697/234+696/bestvideo[heightLE1440][fpsGE50]+bestaudio/best[heightLE1440]Q"
    if %quality%==6 set "save_settings=-f Q234+701/234+700/234+699/234+698/234+697/234+696/bestvideo[heightLE2160][fpsGE50]+bestaudio/best[heightLE2160]Q"
)
:: old_combo
if %fmt%==6 (
    if %quality%==0 set "save_settings=-f 140"
    if %quality%==1 set "save_settings=-f 18"
    if %quality%==2 set "save_settings=-f 59/22/18"
    if %quality%==3 set "save_settings=-f 22/18"
    if %quality%==4 set "save_settings=-f 37/22/18"
    if %quality%==5 set "save_settings=-f 38/37/22/18"
    if %quality%==6 set "save_settings=-f 38/37/22/18"
)
:: auto для не-YouTube — простой best (один поток, быстро для VK/RuTube/...)
if %fmt%==7 (
    if %quality%==0 set "save_settings=-f bestaudio/best"
    if %quality%==1 set "save_settings=-f Qbest[heightLE360]/bestQ"
    if %quality%==2 set "save_settings=-f Qbest[heightLE480]/bestQ"
    if %quality%==3 set "save_settings=-f Qbest[heightLE720]/bestQ"
    if %quality%==4 set "save_settings=-f Qbest[heightLE1080]/bestQ"
    if %quality%==5 set "save_settings=-f Qbest[heightLE1440]/bestQ"
    if %quality%==6 set "save_settings=-f Qbest[heightLE2160]/bestQ"
)
:format_done
:: Подмена плейсхолдеров (см. примечание в блоке fmt=0)
if defined save_settings (
    set "save_settings=!save_settings:LE=<=!"
    set "save_settings=!save_settings:GE=>=!"
    set "save_settings=!save_settings:Q="!"
)

:: ── Доп. опции (только для реальной загрузки, не для субтитров 91/92) ─────
:: Эти переменные ДОЛЖНЫ остаться пустыми при quality 91/92 (там --skip-download).
set "audiofmt_arg="
set "sb_arg="
set "subsvid_arg="
set "archive_arg="
set "embed_arg="
if "%quality%"=="91" goto :extra_done
if "%quality%"=="92" goto :extra_done
:: Архив + встраивание метаданных/глав — только для реальной загрузки (не субтитры 91/92).
set "archive_path=!folder!\download_archive.txt"
set "archive_arg=--download-archive "!archive_path!""
set "embed_arg=--embed-metadata --embed-chapters"

:: ── Аудио-формат (актуально только для качества 0) ───────────────────────
if not "%quality%"=="0" goto :skip_audio_format
echo.
echo Аудио-формат ^(по умолчанию: 0; актуально только для качества 0^):
echo   0 - best (как есть)
echo   1 - mp3
echo   2 - m4a
echo   3 - opus
echo.
set "audiofmt_choice="
set /p "audiofmt_choice=Выберите номер: "
if not defined audiofmt_choice set "audiofmt_choice=0"
:: Whitelist допустимых номеров аудио-формата
set "_ok="
for %%v in (0 1 2 3) do if "!audiofmt_choice!"=="%%v" set "_ok=1"
if not defined _ok set "audiofmt_choice=0"

if "%quality%"=="0" (
    set "audiofmt_arg=--extract-audio --audio-quality 0"
    if "%audiofmt_choice%"=="1" set "audiofmt_arg=--extract-audio --audio-format mp3 --audio-quality 0"
    if "%audiofmt_choice%"=="2" set "audiofmt_arg=--extract-audio --audio-format m4a --audio-quality 0"
    if "%audiofmt_choice%"=="3" set "audiofmt_arg=--extract-audio --audio-format opus --audio-quality 0"
)

:skip_audio_format
echo.
echo SponsorBlock ^(по умолчанию: 0^):
echo   0 - off (не трогать)
echo   1 - mark (только метки глав)
echo   2 - remove (вырезать сегменты)
echo.
set "sb_choice="
set /p "sb_choice=Выберите номер: "
if not defined sb_choice set "sb_choice=0"
:: Whitelist допустимых номеров SponsorBlock
set "_ok="
for %%v in (0 1 2) do if "!sb_choice!"=="%%v" set "_ok=1"
if not defined _ok set "sb_choice=0"

if "%sb_choice%"=="1" set "sb_arg=--sponsorblock-mark all"
if "%sb_choice%"=="2" set "sb_arg=--sponsorblock-remove all"

:: ── Субтитры с видео ─────────────────────────────────────────────────────
echo.
echo Субтитры с видео ^(по умолчанию: 0^):
echo   0 - off (без субтитров)
echo   1 - sidecar (отдельным файлом)
echo   2 - embed (вшить в контейнер)
echo.
set "subsvid_choice="
set /p "subsvid_choice=Выберите номер: "
if not defined subsvid_choice set "subsvid_choice=0"
:: Whitelist допустимых номеров субтитров с видео
set "_ok="
for %%v in (0 1 2) do if "!subsvid_choice!"=="%%v" set "_ok=1"
if not defined _ok set "subsvid_choice=0"

if "%subsvid_choice%"=="1" set "subsvid_arg=--write-subs --write-auto-subs --sub-langs ru"
if "%subsvid_choice%"=="2" set "subsvid_arg=--write-subs --write-auto-subs --sub-langs ru --embed-subs"
:extra_done

:: ── Шаблон пути ──────────────────────────────────────────────────────────
:: Лимиты длины проставляются программно (:limit_template), а не записаны в шаблон
:: константами: Windows обрывает путь на 259 символах (MAX_PATH без NUL), длина
:: %(title)s/%(playlist)s заранее неизвестна, а к имени во время закачки ещё
:: дописываются .fNNN/.m4a/.part/-FragNNN. Без этого yt-dlp падает на .part-файле
:: с обманчивым «No such file or directory». Контракт тот же, что в .sh/.ps1.
call :limit_template
set "is_playlist="
echo "!url!" | findstr /R /C:"[?&]list=" >nul && (
    set "is_playlist=1"
    set "file_tpl=%playlist_tpl%"
) || (
    set "file_tpl=%output_tpl%"
)
set "variant="
if "%quality%"=="0" (
    set "fmt_name=best"
    if "!audiofmt_choice!"=="1" set "fmt_name=mp3"
    if "!audiofmt_choice!"=="2" set "fmt_name=m4a"
    if "!audiofmt_choice!"=="3" set "fmt_name=opus"
    set "variant=-audio-!fmt_name!"
)
if defined sections_arg (
    set "variant=!variant!-!_from::=_!-!_to::=_!"
    if defined subsvid_arg (
        echo [WARN] Субтитры относятся к полной записи. Сохраняю их отдельно без встраивания в фрагмент.
        set "subsvid_arg=--write-subs --write-auto-subs --sub-langs ru"
    )
    if not defined archive_arg echo [WARN] Субтитры относятся к полной записи, без обрезки.
)
if defined variant (
    set "file_tpl=!file_tpl:~0,-8!!variant!.%%(ext)s"
    if defined archive_arg (
        set "archive_path=!archive_path!!variant!"
        set "archive_arg=--download-archive "!archive_path!""
    )
)


:: ── Прокси через переменные окружения (пароль не виден в tasklist /v) ────
rem if defined (а не "%proxy%"=="") — immediate-раскрытие %proxy% в кавычках условия
rem допускало инъекцию через кавычку в значении; присвоение !proxy! ниже безопасно.
if defined proxy (
    set "HTTP_PROXY=!proxy!"
    set "HTTPS_PROXY=!proxy!"
    set "ALL_PROXY=!proxy!"
)

:: ── F1/F2: AI-перевод несовместим с рядом режимов — отключаем с явным сообщением ──
:: vot переводит по URL: для плейлиста нет URL на каждое видео; для audio нет видеофайла
:: для мержа; при обрезке/SponsorBlock remove дорожка перевода рассинхронизируется.
if not "%translate_lang%"=="" (
    set "_tr_block="
    if "%quality%"=="0" set "_tr_block=не поддерживается для загрузки только аудио (качество 0)"
    if "%quality%"=="91" set "_tr_block=неприменим к режиму «только субтитры»"
    if "%quality%"=="92" set "_tr_block=неприменим к режиму «только субтитры»"
    if defined is_playlist set "_tr_block=недоступен для плейлистов (vot переводит по одному URL)"
    if not "!sections_arg!"=="" set "_tr_block=рассинхронизируется с обрезкой ролика (--download-sections)"
    if "%sb_choice%"=="2" set "_tr_block=рассинхронизируется со SponsorBlock remove"
    if defined _tr_block (
        echo.
        echo [ПРЕДУПРЕЖДЕНИЕ] AI-перевод отключён: !_tr_block!.
        echo.
        set "translate_lang="
        set "translate_mode="
    )
)

:: ── Получение названия видео ─────────────────────────────────────────────
echo.
echo ─────────────────────────────────────────
echo Получение информации о видео...
rem deno_arg определяется ниже, у самой загрузки, — здесь его ещё нет, поэтому
rem считаем его прямо тут: без JS-рантайма запрос названия у YouTube деградирует
rem так же, как сама загрузка. --socket-timeout не даёт шагу висеть бессрочно,
rem а --flat-playlist убирает полную экстракцию КАЖДОГО элемента плейлиста
rem (без него шаг «получить название» стоил дороже самой загрузки).
set "deno_title_arg="
if exist "!SCRIPT_DIR!deno.exe" set "deno_title_arg=--js-runtimes "deno:!SCRIPT_DIR!deno.exe""
"!dlp!" !cookie_arg! !deno_title_arg! --flat-playlist --socket-timeout 30 --get-title "!url!" 2>nul
echo ─────────────────────────────────────────
echo.

:: ── Запуск загрузки ──────────────────────────────────────────────────────
echo Начало загрузки...
echo.

set "deno_arg="
if exist "!SCRIPT_DIR!deno.exe" set "deno_arg=--js-runtimes "deno:!SCRIPT_DIR!deno.exe""

rem F13. Точный handshake вместо поиска по mtime: yt-dlp сам сообщает финальный путь
rem каждого готового файла (after_move — уже после post-processor'ов и move).
rem --print-to-file пишет в наш per-process файл, не смешиваясь с прогрессом в консоли.
rem Без этого перевод искал «самый свежий файл в дереве» и мог утащить чужую загрузку.
set "_dl_manifest="
set "manifest_arg="
if not "%translate_lang%"=="" (
    rem F11. Имя манифеста — тот же GUID-механизм, что и temp_dir ниже: пространство
    rem %RANDOM% (0..32767) допускало коллизию имён у параллельных запусков, из-за чего
    rem они могли смешать пути и удалить файл друг друга. !random!!random! — fallback,
    rem если powershell недоступен.
    set "_dl_manifest=%TEMP%\ytdlp_manifest_!random!!random!.txt"
    for /f "delims=" %%g in ('powershell -NoProfile -Command "[guid]::NewGuid().ToString('N')" ^<nul 2^>nul') do set "_dl_manifest=%TEMP%\ytdlp_manifest_%%g.txt"
    break>"!_dl_manifest!"
    set "manifest_arg=--print-to-file "after_move:filepath" "!_dl_manifest!""
    set "staged_archive=!_dl_manifest!.archive"
    set "keep_original=0"
    set /p "keep_original=Сохранить оригинал рядом с переводом? [1 - да, 0 - нет]: "
    if exist "!archive_path!" (
        copy /y "!archive_path!" "!staged_archive!" >nul || goto :archive_stage_failed
    )
    set "archive_arg=--download-archive "!staged_archive!""
)
if not defined archive_arg (
    set "_dl_manifest=%TEMP%\ytdlp_sub_!random!!random!.txt"
    type nul >"!_dl_manifest!"
    set "manifest_arg=--print-to-file before_dl:%%(requested_subtitles.:.filepath)#l "!_dl_manifest!""
)
"!dlp!" !cookie_arg! !deno_arg! !manifest_arg! !audiofmt_arg! !sb_arg! !subsvid_arg! !archive_arg! !embed_arg! --retries 10 --fragment-retries 10 --file-access-retries 5 --socket-timeout 30 --concurrent-fragments 4 -c --no-abort-on-error -w --windows-filenames --compat-options filename-sanitization --parse-metadata "id:%%(file_identity)s" --replace-in-metadata file_identity "_" "__" --replace-in-metadata file_identity "([A-Z])" "_\1" --replace-in-metadata file_identity "\A" "v" -o "!folder!\%file_tpl%" !save_settings!!sections_arg! "!url!"

set "dl_errorlevel=%errorlevel%"
rem Код 101 - штатная остановка yt-dlp (DownloadCancelled: --max-downloads,
rem --break-on-existing, --break-on-reject из внешнего конфига yt-dlp), а не провал.
rem Паритет с .sh/.ps1: дальше всё как при 0, включая «пустой манифест = архив».
if "%dl_errorlevel%"=="101" (
    echo yt-dlp остановил загрузку штатно ^(код 101: --max-downloads/--break-on-*^).
    set "dl_errorlevel=0"
)
if not defined archive_arg if "!dl_errorlevel!"=="0" (
    set "_has_sub="
    for /f "usebackq delims=" %%S in ("!_dl_manifest!") do if exist "%%S" if %%~zS gtr 0 set "_has_sub=1"
    if not defined _has_sub (
        echo Нет субтитров для выбранного языка.
        set "dl_errorlevel=1"
    )
)
if %dl_errorlevel%==0 (
    set "final_message=Загрузка завершена успешно^!"
    set "col=02"
) else (
    set "final_message=Ошибка при загрузке^!"
    set "col=04"
)

:: ── AI-перевод (если выбран) ─────────────────────────────────────────────
if not "%translate_lang%"=="" (
    if %dl_errorlevel%==0 (
        rem F14 (паритет с .sh/.ps1). Перевод запрошен и применим → обязан либо дать
        rem переведённый файл (translate_ok=1), либо быть засчитан как ошибка в итоге ниже.
        rem Иначе провал (нет зависимостей, vot без результата, пустой манифест, ошибка
        rem мержа) тонет: загрузка «успешна», а перевода нет.
        set "translate_ok="
        rem Пустой манифест = архив: yt-dlp отработал успешно, но НИЧЕГО не
        rem переместил, потому что видео уже было скачано. Переводить нечего, и
        rem проверять это надо ДО сетевого вызова vot: раньше перевод честно
        rem скачивался (минуты и трафик), а следом печаталось «yt-dlp не сообщил
        rem ни одного медиафайла» и скрипт выходил с кодом 1. В .sh это `return 2`.
        set "_manifest_empty="
        if defined _dl_manifest (
            set "_manifest_empty=1"
            for %%Z in ("!_dl_manifest!") do if %%~zZ GTR 0 set "_manifest_empty="
        )
        if defined _manifest_empty (
            echo.
            echo AI-перевод пропущен: видео уже было в архиве, новых файлов нет.
            set "translate_ok=1"
            goto :skip_translate
        )
        echo.
        echo ─────────────────────────────────────────
        echo Получение AI-перевода ^(%translate_lang%^)...
        echo ─────────────────────────────────────────

        rem Проверка зависимостей — ищем vot-cli-live рядом со скриптом, потом в PATH
        set "vot_cmd=vot-cli-live"
        if exist "!SCRIPT_DIR!vot-cli-live.exe" (
            set "vot_cmd=!SCRIPT_DIR!vot-cli-live.exe"
        ) else (
            where vot-cli-live >nul 2>&1
            if errorlevel 1 (
                echo ОШИБКА: vot-cli-live не найден
                echo Положите vot-cli-live.exe рядом со скриптом или установите: npm install -g vot-cli-live
                goto :skip_translate
            )
        )
        rem ffprobe: тот же local-first порядок, что и у ffmpeg. Нужен для подсчёта
        rem оригинальных аудиодорожек в dual_track; отсутствие не фатально (fallback=1).
        set "probe_cmd=ffprobe"
        if exist "!SCRIPT_DIR!ffprobe.exe" set "probe_cmd=!SCRIPT_DIR!ffprobe.exe"
        rem ffmpeg: сначала рядом со скриптом (ffmpeg.exe), потом PATH — паритет с yt-dlp/.sh/.ps1.
        set "ff_cmd=ffmpeg"
        if exist "!SCRIPT_DIR!ffmpeg.exe" (
            set "ff_cmd=!SCRIPT_DIR!ffmpeg.exe"
        ) else (
            where ffmpeg >nul 2>&1
            if errorlevel 1 (
                echo ОШИБКА: ffmpeg не найден
                echo Положите ffmpeg.exe рядом со скриптом или установите: https://ffmpeg.org/download.html
                goto :skip_translate
            )
        )
        rem F9. dual_track определяет индекс дорожки перевода через ffprobe (число
        rem оригинальных дорожек). Без него индекс молча стал бы 1 — на файле с 2+
        rem дорожками перевод сел бы на неверный индекс/кодек. Для dual_track ffprobe
        rem обязателен: честно завершаем перевод ошибкой, а не угадываем.
        if "%translate_mode%"=="dual_track" (
            "!probe_cmd!" -version >nul 2>&1
            if errorlevel 1 (
                echo ОШИБКА: режим dual_track требует ffprobe, но он не найден
                echo Положите ffprobe.exe рядом со скриптом или установите ffmpeg с ffprobe
                goto :skip_translate
            )
        )

        rem Скачать перевод. temp_dir уникален на запуск. GUID (не !random!): пространство
        rem %RANDOM% мало (0..32767), и rmdir /s /q мог снести temp-директорию параллельного
        rem запуска при коллизии. GUID через .NET убирает гонку — предварительный rmdir не нужен.
        rem !random!!random! — fallback, если powershell недоступен.
        set "temp_dir=%TEMP%\yt-dlp-translate-!random!!random!"
        for /f "delims=" %%g in ('powershell -NoProfile -Command "[guid]::NewGuid().ToString('N')" ^<nul 2^>nul') do set "temp_dir=%TEMP%\yt-dlp-translate-%%g"
        mkdir "!temp_dir!" 2>nul
        echo [WARN] TLS-проверка отключена для AI-перевода vot-cli-live - риск MITM во враждебной сети.
        set "NODE_TLS_REJECT_UNAUTHORIZED=0"
        "!vot_cmd!" --output="!temp_dir!" --voice-style=live --reslang=%translate_lang% "!url!"
        set "vot_rc=!errorlevel!"
        set "NODE_TLS_REJECT_UNAUTHORIZED="

        rem Не "geq 1": краш Node даёт отрицательный код (например -1073741819),
        rem и он проходил как успех — обрезанный mp3 тихо вмерживался в результат.
        if not "!vot_rc!"=="0" (
            echo ПРЕДУПРЕЖДЕНИЕ: не удалось получить перевод
            rmdir /s /q "!temp_dir!" 2>nul
            goto :skip_translate
        )

        rem F13. Источник пути — манифест самого yt-dlp (--print-to-file after_move:filepath),
        rem а не «самый свежий файл в дереве»: тот мог принадлежать параллельному процессу.
        rem Берём первую строку-медиаконтейнер; манифест может содержать и sidecar-субтитры.
        rem Результат vot переименовываем в ФИКСИРОВАННОЕ имя: исходное строится из
        rem названия ролика, а `for %%f in (...)` подставляет его в фазе 4, после чего
        rem фаза 5 (delayed expansion) съедает "!" — обычный на YouTube символ.
        set "trans_file="
        rem Считаем имена, не подставляя их в команды: %%f со знаком ! иначе исказится.
        set /a _trans_count=0
        for /f "eol=| delims=" %%f in ('dir /b /a-d "!temp_dir!\*.mp3" ^<nul 2^>nul') do set /a _trans_count+=1
        if !_trans_count! GTR 1 (
            echo ОШИБКА: AI-перевод: найдено несколько mp3 ^(!_trans_count!^) — перевод пропущен.
            rmdir /s /q "!temp_dir!" 2>nul
            goto :skip_translate
        )
        ren "!temp_dir!\*.mp3" "translated.mp3" >nul 2>&1
        if exist "!temp_dir!\translated.mp3" set "trans_file=!temp_dir!\translated.mp3"
        set "video_file="
        rem `set /p` читает ПЕРВУЮ строку файла СЫРОЙ: "!", кириллица и "%" доезжают
        rem целыми. Через `for /f %%f` значение проходило подстановку и теряло "!":
        rem «Wow! Title.mp4» превращалось в «Wow Title.mp4», `if not exist` сбрасывал
        rem переменную, и перевод падал с «yt-dlp не сообщил ни одного медиафайла» при
        rem полностью исправном yt-dlp. Идиома `endlocal & set` здесь не работает.
        rem
        rem Но первая строка манифеста — не обязательно медиафайл: yt-dlp печатает
        rem туда и sidecar-субтитры, и тогда «первая строка» = *.vtt, расширение не
        rem опознаётся, video_file сбрасывается — и перевод падал с тем же самым
        rem «не сообщил ни одного медиафайла», хотя медиафайл в манифесте есть, просто
        rem второй строкой. Отбор медиастрок отдаём findstr (/e = совпадение в КОНЦЕ
        rem строки, /c: — литерал, никакой регулярки): он читает файл сам, поэтому "!"
        rem и "%" в именах не проходят ни одной фазы раскрытия cmd. `set /p` дальше
        rem читает первую строку уже отфильтрованного списка. Набор расширений тот же,
        rem что в .sh/.ps1 (mp4/mkv/webm).
        if defined _dl_manifest (
            set "_dl_media=%TEMP%\ytdlp_media_!random!!random!.txt"
            findstr /i /e /c:".mp4" /c:".mkv" /c:".webm" "!_dl_manifest!" >"!_dl_media!" 2>nul
            <"!_dl_media!" set /p "video_file=" || set "video_file="
            del "!_dl_media!" 2>nul
        )
        rem Расширение — срезом с конца: вложенный `for %%E in (...)` вернул бы нас
        rem в ту же подстановку с потерей "!".
        set "_vf_ext="
        if defined video_file (
            if /i "!video_file:~-4!"==".mp4" set "_vf_ext=.mp4"
            if /i "!video_file:~-4!"==".mkv" set "_vf_ext=.mkv"
            if /i "!video_file:~-5!"==".webm" set "_vf_ext=.webm"
        )
        if not defined _vf_ext set "video_file="
        if defined video_file if not exist "!video_file!" set "video_file="

        if defined trans_file if defined video_file (
            echo Объединение аудиодорожек ^(режим: %translate_mode%^)...
            rem %%~xE сохраняет исходное расширение (.mp4/.mkv/.webm) — иначе -c:v copy
            rem VP9/AV1 в mp4-контейнер может упасть; move ниже целит в оригинальное имя.
            set "a_codec=aac"
            if /i "!_vf_ext!"==".webm" set "a_codec=libopus"
            set "merge_dir="
            set "YTDLP_VIDEO_FILE=!video_file!"
            set "merge_dir_file=!temp_dir!\merge-dir.txt"
            set "YTDLP_MERGE_DIR_FILE=!merge_dir_file!"
            powershell -NoProfile -Command "try { $dir = Join-Path ([IO.Path]::GetDirectoryName($env:YTDLP_VIDEO_FILE)) ('.yt-' + [Guid]::NewGuid().ToString('N').Substring(0,16)); $null=[IO.Directory]::CreateDirectory($dir); [IO.File]::WriteAllText($env:YTDLP_MERGE_DIR_FILE,$dir + [Environment]::NewLine,[Text.UTF8Encoding]::new($false)) } catch {exit 1}" <nul
            set "merge_dir="
            if exist "!merge_dir_file!" <"!merge_dir_file!" set /p "merge_dir="
            if not defined merge_dir (
                echo ОШИБКА: не удалось создать каталог мержа
                rmdir /s /q "!temp_dir!" 2>nul
                goto :skip_translate
            )
            set "output_file=!merge_dir!\result!_vf_ext!"

            rem `-map 0:a` переносит ВСЕ оригинальные дорожки, поэтому индекс перевода равен
            rem их числу, а не единице: при двух оригиналах metadata для a:1 села бы на второй
            rem оригинал, а сам перевод (a:2) остался бы без языка и названия. Счётчик целый —
            rem set /a справляется (в отличие от float-арифметики, которой в CMD нет).
            "!probe_cmd!" -v error -select_streams a -show_entries stream=index -of csv=p=0 "!video_file!" <nul >"!temp_dir!\audio-streams.txt" 2>nul
            set "probe_rc=!errorlevel!"
            set /a orig_a_count=1
            if "!probe_rc!"=="0" (
                set /a orig_a_count=0
                for /f "usebackq delims=" %%A in ("!temp_dir!\audio-streams.txt") do set /a orig_a_count+=1
            )

            rem F4: -map 0:s? -map 0:t? + -c:s copy сохраняют субтитры/вложения исходника
            rem (иначе встроенные субтитры исчезают после мержа перевода). ? — необязательный map.
            rem Трёхбуквенные коды считаем ДО веток: ветки replace и mix тоже их используют.
            call :iso6392 "%translate_orig_lang%" _lang_orig3
            call :iso6392 "%translate_lang%" _lang_trans3
            if "%translate_mode%"=="dual_track" (
                "!ff_cmd!" -nostdin -xerror -y -i "!video_file!" -i "!trans_file!" -map 0:v -map 0:a? -map 1:a -map 0:s? -map 0:t? -c:v copy -c:a copy -c:a:!orig_a_count! !a_codec! -b:a:!orig_a_count! 192k -c:s copy -metadata:s:a:0 language=!_lang_orig3! -metadata:s:a:0 title="Original" -metadata:s:a:0 handler_name="Original" -metadata:s:a:!orig_a_count! language=!_lang_trans3! -metadata:s:a:!orig_a_count! title="AI Translation" -metadata:s:a:!orig_a_count! handler_name="AI Translation" -disposition:a:0 default "!output_file!"
            )
            if "%translate_mode%"=="replace" (
                "!ff_cmd!" -nostdin -xerror -y -i "!video_file!" -i "!trans_file!" -map 0:v -map 1:a -map 0:s? -map 0:t? -c:v copy -c:a !a_codec! -b:a 192k -c:s copy -metadata:s:a:0 language=!_lang_trans3! -metadata:s:a:0 title="AI Translation" -metadata:s:a:0 handler_name="AI Translation" "!output_file!"
            )
            if "%translate_mode%"=="mix" (
	set "_mix=[0:a]volume=!translate_orig_vol![a0];[1:a]volume=!translate_trans_vol![a1];[a0][a1]amix=inputs=2:duration=longest:normalize=0[aout]"
	if "!orig_a_count!"=="0" (
		echo [WARN] В видео нет звука. Использую только перевод.
		set "_mix=[1:a]volume=!translate_trans_vol![aout]"
	)
                "!ff_cmd!" -nostdin -xerror -y -i "!video_file!" -i "!trans_file!" -filter_complex "!_mix!" -map 0:v -map "[aout]" -map 0:s? -map 0:t? -c:v copy -c:a !a_codec! -b:a 192k -c:s copy -metadata:s:a:0 language=!_lang_trans3! -metadata:s:a:0 title="AI Translation" -metadata:s:a:0 handler_name="AI Translation" "!output_file!"
            )

            set "ff_rc=!errorlevel!"
if exist "!output_file!" for %%Z in ("!output_file!") do if "%%~zZ"=="0" set "ff_rc=1"
            if "!ff_rc!"=="0" (
                if exist "!output_file!" (
                    set "translation_target=!video_file!"
                    if "!keep_original!"=="1" (
                        if /i "!_vf_ext!"==".webm" (set "translation_target=!video_file:~0,-5!_translated.webm") else set "translation_target=!video_file:~0,-4!_translated!_vf_ext!"
                    )
                    if "!keep_original!"=="1" if exist "!translation_target!" (
                        echo ОШИБКА: отдельный перевод уже существует: !translation_target!
                        rmdir /s /q "!merge_dir!" 2>nul
                        rmdir /s /q "!temp_dir!" 2>nul
                        goto :skip_translate
                    )
                    move /y "!output_file!" "!translation_target!" >nul
                    rem F4: rename не считаем успехом вслепую — проверяем errorlevel move.
                    rem При отказе (файл занят/нет прав) оригинал остаётся, перевод не
                    rem выдаётся за успешный (translate_ok не выставляется).
                    set "mv_rc=!errorlevel!"
                    if "!mv_rc!"=="0" (
                        echo Перевод добавлен: !translation_target!
                        if "!keep_original!"=="1" echo Оригинал: !video_file!
                        set "translate_ok=1"
                    ) else (
                        echo ОШИБКА: не удалось заменить оригинал переведённым файлом
                        if exist "!output_file!" del /q "!output_file!"
                    )
                ) else (
                    echo ОШИБКА: не удалось объединить аудиодорожки — оригинал сохранён
                )
            ) else (
                if exist "!output_file!" del /q "!output_file!"
                echo ОШИБКА: мерж завершился с ошибкой — оригинал сохранён
            )
        )
        rem Диагностика молчаливого случая: vot вернул 0, но нет mp3, либо yt-dlp не
        rem сообщил медиафайл — мерж не выполнялся, translate_ok остался пуст.
        if not defined trans_file echo ОШИБКА: vot не создал файл перевода — переводить нечего
        if not defined video_file echo ОШИБКА: yt-dlp не сообщил ни одного медиафайла — переводить нечего

        rem Очистка
        if defined merge_dir rmdir "!merge_dir!" 2>nul
        rmdir /s /q "!temp_dir!" 2>nul
    )
)
:skip_translate
if defined translate_ok if exist "!staged_archive!" (
    set "archive_has_entries="
    for %%Z in ("!archive_path!") do if %%~zZ GTR 0 set "archive_has_entries=1"
    if defined archive_has_entries (
        findstr /v /l /x /g:"!archive_path!" "!staged_archive!" > "!staged_archive!.delta"
        type "!staged_archive!.delta" >> "!archive_path!" || set "translate_ok="
        del "!staged_archive!.delta" 2>nul
    ) else (
        type "!staged_archive!" >> "!archive_path!" || set "translate_ok="
    )
)
if defined staged_archive del "!staged_archive!" 2>nul
if defined _dl_manifest del "!_dl_manifest!" 2>nul

:: F14: перевод был запрошен, загрузка удалась, но переведённого файла нет → это НЕ
:: полный успех. Итог и цвет отражают ошибку, а CLI-код становится ненулевым (cron/CI).
if not "%translate_lang%"=="" if %dl_errorlevel%==0 if not defined translate_ok (
    set "final_message=Загрузка успешна, но AI-перевод не выполнен^!"
    set "col=06"
    set "translate_failed=1"
)

:: ── Результат ────────────────────────────────────────────────────────────
echo.
echo =========================================
color %col%
rem !var!, а не %var%: иначе фаза отложенного раскрытия снимет "^!" в тексте.
echo   !final_message!
echo =========================================
echo.
pause
rem Кодовую страницу и цвет возвращаем как было: при запуске из уже открытого окна
rem cmd они оставались 65001/цветными и портили вывод последующих команд.
call :restore_console
if not "%dl_errorlevel%"=="0" exit /b 1
if defined translate_failed exit /b 1
exit /b 0

:archive_stage_failed
echo [ОШИБКА] Не удалось подготовить копию архива загрузок.
del "!_dl_manifest!" "!staged_archive!" 2>nul
call :restore_console
exit /b 1

:restore_console
color
if defined _orig_cp chcp !_orig_cp! >nul 2>&1
exit /b 0

rem ── Чтение громкости для режима mix ──────────────────────────────────────
rem %1 = имя целевой переменной, %2 = имя переменной с сырым вводом.
rem Принимаем только неотрицательное десятичное число: цифры и максимум одна точка.
rem Проверка — средствами самого CMD, без pipe/findstr: pipe порождает дочерний cmd,
rem который ре-парсит & ^| ^< ^> из пользовательского ввода (та же причина, по которой
rem без них обходится валидация URL выше). Невалидный ввод оставляет дефолт.
:iso6392
rem mp4 упаковывает ровно 3 символа языка (ISO 639-2): двухбуквенный код теряется
rem целиком. %1 = код, %2 = имя переменной результата.
set "_i3=%~1"
if /i "%~1"=="ru" set "_i3=rus"
if /i "%~1"=="en" set "_i3=eng"
if /i "%~1"=="kk" set "_i3=kaz"
if /i "%~1"=="de" set "_i3=deu"
if /i "%~1"=="fr" set "_i3=fra"
if /i "%~1"=="es" set "_i3=spa"
if /i "%~1"=="it" set "_i3=ita"
if /i "%~1"=="pt" set "_i3=por"
if /i "%~1"=="pl" set "_i3=pol"
if /i "%~1"=="uk" set "_i3=ukr"
if /i "%~1"=="tr" set "_i3=tur"
if /i "%~1"=="ja" set "_i3=jpn"
if /i "%~1"=="ko" set "_i3=kor"
if /i "%~1"=="zh" set "_i3=zho"
if /i "%~1"=="ar" set "_i3=ara"
if /i "%~1"=="be" set "_i3=bel"
if /i "%~1"=="uz" set "_i3=uzb"
if /i "%~1"=="az" set "_i3=aze"
set "%~2=!_i3!"
exit /b 0

:read_vol
setlocal enabledelayedexpansion
set "_rv=!%~2!"
set "_probe=!_rv!"
for %%d in (0 1 2 3 4 5 6 7 8 9 .) do if defined _probe set "_probe=!_probe:%%d=!"
if defined _probe goto :read_vol_bad
if "!_rv!"=="." goto :read_vol_bad
rem Две точки подряд: `for /f delims=.` схлопывает разделители, поэтому "1..2"
rem проходил проверку «не больше одной точки» и уезжал в ffmpeg как громкость.
if not "!_rv:..=!"=="!_rv!" goto :read_vol_bad
for /f "tokens=1,2* delims=." %%a in ("!_rv!") do if not "%%c"=="" goto :read_vol_bad
endlocal & set "%~1=%_rv%"
exit /b 0
:read_vol_bad
echo [WARN] Неверное значение громкости "!_rv!" - оставляю значение по умолчанию.
endlocal
exit /b 0

rem ── Лимит длины пути (MAX_PATH) ──────────────────────────────────────────
rem Считает бюджет от длины !folder! и собирает шаблоны с ужатыми лимитами.
rem Без setlocal намеренно: значения нужны вызывающему, а вынести их через
rem `endlocal & set "x=%tpl%"` нельзя — immediate-раскрытие сожрало бы %(uploader)s
rem как имя переменной. Локальные имена с префиксом _lt_ вместо изоляции.
:limit_template
call :strlen folder _lt_flen
set /a _lt_budget=259 - _lt_flen - 1 - 32
rem Плейлист: литералы 6 + %(playlist_index)03d 4 + %(ext)s 5 = 15
call :limit_calc 48 1
set "playlist_tpl=%%(uploader).!_lt_u!s\%%(playlist).!_lt_p!s\%%(playlist_index)03d - %%(title).!_lt_t!U [%%(file_identity)s].%%(ext)s"
rem Одиночное видео: литералы 5 + %(upload_date)s 8 + %(ext)s 5 = 18, плейлиста нет
call :limit_calc 51 0
set "output_tpl=%%(uploader).!_lt_u!s\%%(upload_date)s - %%(title).!_lt_t!U [%%(file_identity)s].%%(ext)s"
exit /b 0

rem %1 = размер фиксированной части шаблона, %2 = 1 если в шаблоне есть %(playlist)s.
rem Ужимаем по приоритету title → playlist → uploader: обрезанное имя файла терпимо,
rem потерянная структура папок хуже.
:limit_calc
set /a _lt_t=100, _lt_u=30, _lt_p=0
if "%~2"=="1" set /a _lt_p=45
set /a _lt_def=%~1 + _lt_t + _lt_p + _lt_u - _lt_budget
if !_lt_def! gtr 0 (
    set /a _lt_cut=75
    if !_lt_def! lss 75 set /a _lt_cut=_lt_def
    set /a _lt_t-=_lt_cut, _lt_def-=_lt_cut
)
if !_lt_def! gtr 0 if !_lt_p! gtr 0 (
    set /a _lt_cut=30
    if !_lt_def! lss 30 set /a _lt_cut=_lt_def
    set /a _lt_p-=_lt_cut, _lt_def-=_lt_cut
)
if !_lt_def! gtr 0 (
    set /a _lt_cut=20
    if !_lt_def! lss 20 set /a _lt_cut=_lt_def
    set /a _lt_u-=_lt_cut, _lt_def-=_lt_cut
)
if !_lt_def! gtr 0 echo [WARN] Папка назначения слишком длинная - путь может превысить лимит Windows. Выберите папку короче.
exit /b 0

rem Длина строки без внешних утилит: %1 = имя переменной, %2 = имя выходной.
rem Значение читается через !%~1! (delayed): immediate-раскрытие %folder% съело бы
rem восклицательные знаки в пути вроде C:\000\!_git\.
:strlen
set "_sl_s=!%~1!#"
set "_sl_n=0"
for %%A in (2048 1024 512 256 128 64 32 16 8 4 2 1) do (
    set "_sl_t=!_sl_s:~%%A!"
    if not "!_sl_t!"=="" (
        set /a _sl_n+=%%A
        set "_sl_s=!_sl_t!"
    )
)
set "%~2=!_sl_n!"
exit /b 0
