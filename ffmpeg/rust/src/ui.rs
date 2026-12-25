mod native;
use crate::{
    config::*,
    media::{self, Info, string},
    run::{Event, Work},
    state, wide,
};
use anyhow::{Context, Result, ensure};
use native::*;
use std::{
    env, fs,
    path::{Path, PathBuf},
    ptr::null_mut,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
        mpsc::{self, Sender},
    },
    thread,
};
use windows_sys::Win32::{
    Foundation::*,
    UI::{Controls::*, Input::KeyboardAndMouse::*, WindowsAndMessaging::*},
};

const TITLE: &str = "Video Converter (ffmpeg) v22";
const SOURCE_CAPTION: &str = "Источник — вся папка с подпапками";
const PROFILE_TITLE: &str = "Набор параметров кодирования";
const BATCH_TITLE: &str = "Состав пакета";
const PANEL: i32 = 100;
const VERSION: i32 = 101;
const UPDATE: i32 = 102;
const DOCTOR: i32 = 103;
const DOWNLOAD: i32 = 104;
const SRC: i32 = 105;
const DEST: i32 = 106;
const BROWSE_SRC: i32 = 107;
const BROWSE_DST: i32 = 108;
const FILES: i32 = 109;
const SELECTION: i32 = 110;
const PROFILE: i32 = 111;
const MORE: i32 = 112;
const START: i32 = 113;
const STOP: i32 = 114;
const RESULTS: i32 = 115;
const LOG: i32 = 116;
const CURRENT: i32 = 117;
const PROGRESS: i32 = 118;
const TOTAL: i32 = 119;
const OVERALL: i32 = 120;
const STATUS: i32 = 121;
const COMMAND: i32 = 122;
const MERGE: i32 = 130;
const EXTRACT: i32 = 131;
const FRAMES: i32 = 132;
const COPY: i32 = 133;
const AUDIO: i32 = 134;
const FRAME_MODE: i32 = 135;
const FRAME_VALUE: i32 = 136;
const ESTIMATE: i32 = 137;
const OVERWRITE: i32 = 138;
const DRY: i32 = 139;
const LOGGING: i32 = 140;
const ASPECT: i32 = 141;
const TRACK: i32 = 142;
const GPU: i32 = 143;
const PRESET: i32 = 144;
const TUNE: i32 = 145;
const RC: i32 = 146;
const SILENT: i32 = 147;
const SIL_DUR: i32 = 148;
const SIL_DB: i32 = 149;
const LENGTH_MODE: i32 = 150;
const CLIP: i32 = 151;
const REMOTE: i32 = 152;
const PREFER: i32 = 153;
const WAIT: i32 = 154;
const ENDPOINT: i32 = 155;
const KEY: i32 = 156;
const ASR: i32 = 157;
const LANG: i32 = 158;
const DIAR: i32 = 159;
const PEOPLE: i32 = 160;
const ASR_TRACK: i32 = 161;
const ASR_ENDPOINT: i32 = 162;
const ASR_KEY: i32 = 163;
const HW_STATUS: i32 = 164;
const RESTORE: i32 = 165;
const KEEP_EXT: i32 = 166;
const FORMATS: i32 = 167;
const STYLE: i32 = 168;
const PATHS: i32 = 169;
const OPTIONS: i32 = 170;
const ENCODING: i32 = 171;
const PLAYBACK: i32 = 172;
const SPLIT: i32 = 173;
const SERVER: i32 = 174;
const SPEECH: i32 = 175;
const PROGRESS_BOX: i32 = 176;
const COMMAND_LABEL: i32 = 177;
const LABEL: i32 = 300;
const ACODEC: i32 = 200;
const CHANNELS: i32 = 202;
const ABIT: i32 = 204;
const RATE: i32 = 206;
const NORM: i32 = 208;
const VCODEC: i32 = 210;
const RES: i32 = 212;
const VBIT: i32 = 214;
const FPS: i32 = 216;
const QUALITY: i32 = 218;
const ROTATE: i32 = 220;
const SUB: i32 = 222;
const CONTAINER: i32 = 224;
const SPEED: i32 = 226;
const THREADS: i32 = 228;
const FROM: i32 = 230;
const LENGTH: i32 = 232;
const FIELDS: &[(i32, &str, &str, &[&str])] = &[
    (
        ACODEC,
        "audio.codec",
        "Аудио кодек:",
        &["aac", "libmp3lame", "libopus", "libvorbis", "flac"],
    ),
    (
        CHANNELS,
        "audio.channels",
        "Каналы:",
        &["1 - Mono", "2 - Stereo"],
    ),
    (ABIT, "audio.bitrate", "Аудио битрейт:", &[]),
    (RATE, "audio.sampling_rate", "Дискретизация:", &[]),
    (
        NORM,
        "audio.normalize",
        "Нормализация:",
        &["loudnorm", "dynaudnorm"],
    ),
    (
        VCODEC,
        "video.codec",
        "Видео кодек:",
        &[
            "libx264",
            "libx265",
            "libsvtav1",
            "libaom-av1",
            "libvpx-vp9",
            "h264_nvenc",
            "hevc_nvenc",
            "av1_nvenc",
            "h264_qsv",
        ],
    ),
    (
        RES,
        "video.resolution",
        "Разрешение:",
        &[
            "1920x1080",
            "1280x720",
            "854x480",
            "640x360",
            "1440x1080",
            "960x720",
            "640x480",
            "480x360",
        ],
    ),
    (VBIT, "video.bitrate", "Видео битрейт:", &[]),
    (FPS, "video.framerate", "Кадры/с:", &[]),
    (QUALITY, "video.quality", "Качество (CRF):", &[]),
    (
        ROTATE,
        "video.rotation",
        "Поворот:",
        &["1 - По часовой", "2 - Против часовой"],
    ),
    (
        SUB,
        "video.subtitles",
        "Субтитры:",
        &["burn - На видео", "meta - Дорожкой"],
    ),
    (
        CONTAINER,
        "video.container",
        "Контейнер:",
        &["mp4", "mkv", "webm", "avi", "ts"],
    ),
    (SPEED, "speed.playback_speed", "Скорость:", &[]),
    (THREADS, "performance.threads", "Потоки ffmpeg:", &[]),
    (FROM, "split.start", "Начало (чч:мм:сс):", &[]),
    (LENGTH, "split.length", "", &[]),
];
const FLAGS: &[(i32, &str)] = &[
    (OVERWRITE, "options.overwrite_existing"),
    (DRY, "other.dry_run"),
    (LOGGING, "other.enable_log"),
    (SILENT, "split.split_by_silence"),
    (REMOTE, "remote.enabled"),
    (ASR, "asr.enabled"),
    (DIAR, "asr.diarize"),
    (KEEP_EXT, "other.save_old_extension"),
];
const TEXTS: &[(i32, &str)] = &[
    (SIL_DUR, "split.silence_duration"),
    (SIL_DB, "split.silence_threshold"),
    (PREFER, "remote.prefer"),
    (WAIT, "remote.wait_timeout"),
    (ENDPOINT, "remote.endpoint"),
    (KEY, "remote.api_key"),
    (LANG, "asr.language"),
    (PEOPLE, "asr.num_speakers"),
    (ASR_TRACK, "asr.audio_track"),
    (ASR_ENDPOINT, "asr.endpoint"),
    (ASR_KEY, "asr.api_key"),
    (FORMATS, "other.format_files_in"),
    (STYLE, "other.subtitles_style"),
];
const UNSET: &str = "не задано";
const GPU_NAMES: &[&str] = &["Без ускорения", "NVIDIA (NVENC)", "Intel (QSV)"];
const PRESETS: &[&str] = &[UNSET, "p1", "p2", "p3", "p4", "p5", "p6", "p7"];
const QSV: &[&str] = &[
    UNSET, "veryfast", "faster", "fast", "medium", "slow", "slower", "veryslow",
];

pub fn error(s: &str) {
    unsafe {
        MessageBoxW(
            null_mut(),
            wide(s).as_ptr(),
            wide(TITLE).as_ptr(),
            MB_ICONERROR,
        );
    }
}

// WinForms v22 uses a fixed header and a scrollable panel at (10, 36).
// Coordinates below are relative to that panel. Each encoder setting has a
// separate caption and checkbox, so disabling the value leaves the switch live.
fn encoding_field(w: &Window, c: &Config, id: i32, y: i32) {
    let &(_, key, label, options) = FIELDS.iter().find(|f| f.0 == id).unwrap();
    let (x, width, toggle, input) = match id {
        ACODEC..=NORM => (18, 95, 115, 120),
        VCODEC..=QUALITY => (275, 98, 375, 120),
        _ => (532, 88, 622, 130),
    };
    w.caption(LABEL + id, label, [x, y, width, 16], REG);
    w.check(id, "", c.flag(key).is_some(), [toggle, y, 18, 18]);
    let value = c.val(key);
    if options.is_empty() {
        w.edit(id + 1, value, toggle + 20, y, input)
    } else {
        w.combo(
            id + 1,
            options,
            value,
            matches!(id, NORM | RES),
            toggle + 20,
            y,
            input,
        )
    }
}

fn form(top: &Window, w: &Window, c: &Config) {
    top.caption(VERSION, "ffmpeg: определяется...", [20, 13, 390, 18], SEGOE);
    top.color(VERSION, 0x696969);
    top.caption(DOWNLOAD, "", [415, 13, 130, 18], SEGOE);
    top.push(UPDATE, "Проверить обновления", [550, 10, 240, 22], SMALL_UI);

    let folder = |key| {
        if c.get(key).is_empty() {
            String::new()
        } else {
            string(&c.path(key))
        }
    };
    w.caption(SELECTION, SOURCE_CAPTION, [10, 8, 740, 16], SEGOE);
    w.edit(SRC, &folder("folders.source"), 10, 26, 544);
    w.push(FILES, "Состав пакета…", [559, 26, 140, 23], SEGOE);
    w.push(BROWSE_SRC, "Обзор", [705, 26, 75, 23], SEGOE);
    w.caption(
        LABEL + DEST,
        "Выберите папку для сохранения готовых файлов:",
        [10, 56, 600, 15],
        SEGOE,
    );
    w.edit(DEST, &folder("folders.destination"), 10, 74, 690);
    w.push(BROWSE_DST, "Обзор", [705, 74, 75, 23], SEGOE);

    w.check(
        AUDIO,
        "Сохранить только аудио",
        c.on("options.audio_only"),
        [18, 124, 185, 20],
    );
    w.check(
        MERGE,
        "Объединить файлы",
        c.on("options.merge_files"),
        [218, 124, 160, 20],
    );
    w.check(
        FRAMES,
        "Кадры",
        c.on("options.create_frame"),
        [398, 124, 76, 20],
    );
    let sheet = c.get("options.contact_sheet") != "0";
    w.combo(
        FRAME_MODE,
        &["PNG каждые N с", "Лист из N кадров"],
        if sheet {
            "Лист из N кадров"
        } else {
            "PNG каждые N с"
        },
        false,
        475,
        122,
        152,
    );
    w.edit(
        FRAME_VALUE,
        c.get(if sheet {
            "options.contact_sheet"
        } else {
            "options.frame_interval"
        }),
        630,
        122,
        49,
    );
    w.push(ESTIMATE, "Сколько?", [682, 121, 88, 23], REG);
    w.check(
        COPY,
        "Без перекодирования",
        c.on("options.copy_codecs"),
        [18, 146, 185, 20],
    );
    w.check(
        THREADS,
        "Потоки ffmpeg:",
        c.flag("performance.threads").is_some(),
        [218, 146, 120, 20],
    );
    w.edit(THREADS + 1, c.val("performance.threads"), 343, 146, 35);
    w.check(
        EXTRACT,
        "Извлечь аудио (без перекодирования)",
        c.on("options.extract_audio_copy"),
        [398, 146, 270, 20],
    );
    w.check(
        DRY,
        "Предпросмотр команд",
        c.on("other.dry_run"),
        [18, 168, 165, 20],
    );
    w.check(
        LOGGING,
        "Логирование",
        c.on("other.enable_log"),
        [218, 168, 120, 20],
    );
    w.check(ASPECT, "Сохранять пропорции", c.keep(), [398, 168, 175, 20]);
    w.check(
        OVERWRITE,
        "Перезаписывать существующие",
        c.overwrite(),
        [578, 168, 197, 20],
    );

    w.caption(0, "GPU ускорение:", [18, 192, 90, 16], REG);
    let gpu = match c.flag("gpu.hw_accel") {
        Some("nvidia") => 1,
        Some("intel") => 2,
        _ => 0,
    };
    w.combo(GPU, GPU_NAMES, GPU_NAMES[gpu], false, 110, 190, 140);
    for (id, key, label, items, x, dx, width) in [
        (
            PRESET,
            "gpu.preset",
            "Пресет:",
            if gpu == 2 { QSV } else { PRESETS },
            260,
            50,
            90,
        ),
        (
            TUNE,
            "gpu.tune",
            "Tune:",
            &[UNSET, "hq", "ll", "ull", "lossless"][..],
            407,
            42,
            70,
        ),
        (
            RC,
            "gpu.rc",
            "RC:",
            &[UNSET, "vbr", "cbr", "constqp"][..],
            525,
            30,
            70,
        ),
    ] {
        w.caption(LABEL + id, label, [x, 192, dx - 2, 16], REG);
        w.combo(
            id,
            items,
            c.flag(key).unwrap_or(UNSET),
            false,
            x + dx,
            190,
            width,
        );
    }
    w.caption(HW_STATUS, "", [18, 214, 750, 14], REG);

    for column in [
        &[ACODEC, CHANNELS, ABIT, RATE, NORM][..],
        &[VCODEC, RES, VBIT, FPS, QUALITY],
        &[ROTATE, SUB, CONTAINER],
    ] {
        for (row, &id) in column.iter().enumerate() {
            encoding_field(w, c, id, 258 + row as i32 * 22)
        }
    }

    w.check(
        SPEED,
        "Скорость:",
        c.flag("speed.playback_speed").is_some(),
        [18, 388, 80, 18],
    );
    w.edit(SPEED + 1, c.val("speed.playback_speed"), 102, 388, 55);
    w.caption(
        LABEL + SPEED,
        "1 = норма, 2 = вдвое быстрее",
        [168, 390, 166, 16],
        REG,
    );
    w.caption(LABEL + TRACK, "Звук видео:", [342, 390, 84, 18], REG);
    w.combo(
        TRACK,
        &["Авто", "Все", "1", "2"],
        match c.get("audio.tracks") {
            "auto" => "Авто",
            "all" => "Все",
            s => s,
        },
        true,
        426,
        387,
        98,
    );
    w.push(
        PROFILE,
        "Наборы параметров кодирования…",
        [537, 385, 230, 25],
        REG,
    );

    w.caption(0, "Начало (чч:мм:сс):", [18, 438, 130, 16], REG);
    w.check(
        FROM,
        "",
        c.flag("split.start").is_some(),
        [150, 438, 18, 18],
    );
    w.edit(FROM + 1, c.val("split.start"), 170, 438, 80);
    w.combo(
        LENGTH_MODE,
        &["Длительность", "До"],
        "Длительность",
        false,
        263,
        437,
        159,
    );
    w.check(
        LENGTH,
        "",
        c.flag("split.length").is_some(),
        [430, 438, 18, 18],
    );
    w.edit(LENGTH + 1, c.val("split.length"), 450, 438, 80);
    w.check(
        SILENT,
        "Разрезать по тишине",
        c.on("split.split_by_silence"),
        [18, 462, 145, 18],
    );
    w.caption(0, "Мин. тишина (сек):", [170, 464, 115, 16], REG);
    w.edit(SIL_DUR, c.get("split.silence_duration"), 287, 462, 45);
    w.caption(0, "Порог тишины:", [340, 464, 86, 16], REG);
    w.edit(SIL_DB, c.get("split.silence_threshold"), 426, 462, 55);
    w.caption(CLIP, "", [18, 486, 750, 34], REG);

    w.check(
        REMOTE,
        "Считать на сервере",
        c.on("remote.enabled"),
        [18, 548, 300, 18],
    );
    w.caption(0, "Считать:", [330, 550, 60, 16], REG);
    w.combo(
        PREFER,
        &["auto", "gpu", "cpu"],
        c.get("remote.prefer"),
        false,
        392,
        547,
        90,
    );
    w.caption(0, "Ждать карту, сек:", [498, 550, 126, 16], REG);
    w.edit(WAIT, c.get("remote.wait_timeout"), 626, 547, 70);
    w.caption(0, "Адрес:", [18, 579, 52, 16], REG);
    w.edit(ENDPOINT, c.get("remote.endpoint"), 72, 576, 400);
    w.caption(0, "Ключ:", [480, 579, 44, 16], REG);
    w.edit(KEY, c.get("remote.api_key"), 528, 576, 200);

    w.check(
        ASR,
        "Расшифровать вместо конвертации",
        c.on("asr.enabled"),
        [18, 644, 262, 18],
    );
    w.caption(0, "Язык:", [290, 646, 40, 16], REG);
    w.combo(
        LANG,
        &["ru", "en"],
        c.get("asr.language"),
        false,
        332,
        643,
        56,
    );
    w.check(
        DIAR,
        "Размечать говорящих",
        c.on("asr.diarize"),
        [402, 644, 150, 18],
    );
    w.caption(0, "Сколько говорящих:", [558, 646, 114, 16], REG);
    w.edit(PEOPLE, c.get("asr.num_speakers"), 674, 643, 40);
    w.caption(0, "Адрес:", [18, 673, 52, 16], REG);
    w.edit(ASR_ENDPOINT, c.get("asr.endpoint"), 72, 670, 274);
    w.caption(0, "Ключ:", [354, 673, 44, 16], REG);
    w.edit(ASR_KEY, c.get("asr.api_key"), 398, 670, 194);
    w.caption(0, "№ дорожки:", [600, 673, 105, 18], REG);
    w.edit(ASR_TRACK, c.get("asr.audio_track"), 705, 670, 55);

    w.check(
        KEEP_EXT,
        "Оставлять старое расширение файла в названии",
        c.on("other.save_old_extension"),
        [18, 720, 400, 18],
    );
    w.caption(LABEL + FORMATS, "Формат файлов:", [18, 744, 100, 16], REG);
    w.edit(FORMATS, c.get("other.format_files_in"), 120, 744, 648);
    w.caption(LABEL + STYLE, "Стиль субтитров:", [18, 768, 100, 16], REG);
    w.edit(STYLE, c.get("other.subtitles_style"), 120, 768, 648);

    w.push(RESULTS, "Папка результата", [10, 724, 154, 30], SEGOE);
    w.push(
        START,
        "Начать перекодирование",
        [174, 724, 260, 30],
        START_FONT,
    );
    w.push(STOP, "Остановить", [446, 724, 170, 30], STOP_FONT);
    w.push(DOCTOR, "Проверить окружение", [630, 724, 150, 30], REG);
    w.enable(RESULTS, false);
    w.enable(STOP, false);
    w.caption(CURRENT, "", [18, 776, 750, 16], LARGE);
    w.caption(TOTAL, "", [18, 818, 750, 16], LARGE);
    for (id, y) in [(PROGRESS, 796), (OVERALL, 838)] {
        w.child(
            id,
            "msctls_progress32",
            "",
            [18, y, 750, 18],
            WS_TABSTOP,
            REG,
        );
    }
    w.caption(STATUS, "", [18, 862, 750, 16], REG);
    w.caption(COMMAND_LABEL, "Команда:", [18, 882, 60, 16], REG);
    w.child(
        COMMAND,
        "EDIT",
        "",
        [78, 880, 690, 20],
        (ES_AUTOHSCROLL | ES_READONLY) as u32 | WS_TABSTOP,
        MONO,
    );
    // Place the borders behind all tab stops so a repaint or a click on the
    // expanded section never covers the fields inside it.
    w.group(OPTIONS, "Опции", 106, 128);
    w.group(ENCODING, "Настройки кодирования", 240, 130);
    w.group(PLAYBACK, "Скорость воспроизведения", 374, 42);
    w.group(SPLIT, "Настройки разреза файлов", 420, 106);
    w.group(SERVER, "Сервер конвертации", 530, 92);
    w.group(SPEECH, "Распознавание речи (ASR)", 626, 72);
    w.group(MORE, COLLAPSED, 702, 18);
    w.group(PROGRESS_BOX, "Прогресс", 758, 168);
    layout(top, w, false);
}
pub fn run() -> Result<()> {
    let mut c = Config::load(env::current_exe()?.parent().unwrap().into())?;
    prepare_choices(&mut c);
    let _graphics = init(&c.base)?;
    let top = Window::new(null_mut(), TITLE, 820, 1022)?;
    let w = panel(&top)?;
    form(&top, &w, &c);
    sync(&w, 0);
    top.show();
    w.focus(SRC);
    w.send(SRC, EM_SETSEL, 0, -1);
    event_loop(top, w, c)
}

mod dialog;
fn prepare_choices(c: &mut Config) {
    let intel = c.flag("gpu.hw_accel") == Some("intel");
    for (key, pattern, default) in [
        ("audio.codec", r"^[A-Za-z0-9_][A-Za-z0-9_.-]*$", "aac"),
        ("audio.channels", r"^0*[1-9][0-9]*$", "2"),
        ("video.codec", r"^[A-Za-z0-9_][A-Za-z0-9_.-]*$", "libx264"),
        ("video.rotation", "^[0-3]$", "2"),
        ("video.subtitles", "^(meta|burn)$", "burn"),
        ("video.container", "^[A-Za-z0-9][A-Za-z0-9_-]*$", "mp4"),
        ("gpu.hw_accel", "^(off|intel|nvidia)$", "off"),
        (
            "gpu.preset",
            if intel {
                "^(veryfast|faster|fast|medium|slow|slower|veryslow)$"
            } else {
                "^(p[1-7]|default|slow|medium|fast|hp|hq|bd|ll|llhq|llhp|lossless|losslesshp)$"
            },
            if intel { "medium" } else { "p5" },
        ),
        ("gpu.tune", "^(hq|uhq|ll|ull|lossless)$", "hq"),
        (
            "gpu.rc",
            "^(constqp|vbr|cbr|cbr_ld_hq|cbr_hq|vbr_hq|vbr_minqp|ll_2pass_quality|ll_2pass_size|vbr_2pass)$",
            "vbr",
        ),
        ("remote.prefer", "^(auto|gpu|cpu)$", "auto"),
        ("asr.language", "^.+$", "ru"),
    ] {
        let enabled = c.flag(key).is_some();
        if key.starts_with("gpu.") && !enabled {
            continue;
        }
        let value = c.val(key);
        if !valid(pattern, value) {
            let sign = if key.starts_with("asr.") || key.starts_with("remote.") {
                ""
            } else if enabled {
                "+"
            } else {
                "-"
            };
            c.set(key, format!("{sign}{default}"));
            c.warnings.push(format!(
                "WARN: {key} — недопустимое значение, в форме выбрано {default}"
            ));
        } else if let Some((_, _, _, items)) = FIELDS.iter().find(|f| f.1 == key)
            && !items
                .iter()
                .any(|s| s.split_ascii_whitespace().next() == Some(value))
        {
            c.warnings
                .push(format!("{key} — добавлен вариант из config.ini: {value}"));
        }
    }
}
fn length(w: &Window) -> Result<String> {
    let end = w.get(LENGTH + 1);
    if w.checked(FROM) && w.index(LENGTH_MODE) == 1 {
        let start = seconds(w.get(FROM + 1).trim())?;
        let until = seconds(end.trim())?;
        ensure!(until > start, "Конец должен быть позже начала");
        Ok(clock((until - start) as u64))
    } else {
        Ok(end.trim().to_owned())
    }
}
fn sync(w: &Window, changed: i32) {
    if matches!(changed, COPY | AUDIO | EXTRACT) && w.checked(changed) {
        for id in [COPY, AUDIO, EXTRACT] {
            if id != changed {
                w.mark(id, false)
            }
        }
    }
    let encode = !w.checked(COPY) && !w.checked(EXTRACT);
    let video = encode && !w.checked(AUDIO);
    if video && w.checked(QUALITY) {
        w.mark(VBIT, false)
    }
    for &(id, _, _, _) in FIELDS {
        if !(ACODEC..=CONTAINER).contains(&id) {
            continue;
        }
        let enabled = if id <= NORM { encode } else { video };
        let edit =
            enabled && !(id == VBIT && w.checked(QUALITY) || id == QUALITY && w.checked(VBIT));
        w.enable(id, enabled);
        w.enable(id + 1, edit);
        w.color(LABEL + id, if edit { 0 } else { 0xc8c8c8 });
    }
    for id in [SPEED, SPEED + 1, GPU, ASPECT] {
        w.enable(id, encode)
    }
    for id in [ENCODING, PLAYBACK, LABEL + SPEED, LABEL + TRACK, PROFILE] {
        w.color(id, if encode { 0 } else { 0xc8c8c8 })
    }
    let gpu = w.index(GPU);
    for id in [PRESET, TUNE, RC] {
        let visible = gpu == 1 || gpu == 2 && id == PRESET;
        w.visible(id, visible);
        w.visible(LABEL + id, visible);
    }
    w.enable(LENGTH_MODE, w.checked(FROM));
    if !w.checked(FROM) {
        w.send(LENGTH_MODE, CB_SETCURSEL, 0, 0);
    }
    let hint = if w.checked(FROM) && w.checked(LENGTH) {
        match length(w) {
            Ok(len) if !len.is_empty() => format!(
                "Начало {}    •    Длительность {}",
                w.get(FROM + 1),
                len.replace('-', ":")
            ),
            _ => "Укажите конец позже начала в формате чч:мм:сс.".into(),
        }
    } else {
        "Для нарезки на части включите только длительность. Для одного фрагмента включите начало и задайте длительность или конец.".into()
    };
    w.set(CLIP, &hint);
}
fn snapshot(w: &Window, c: &Config, launch: bool) -> Result<Config> {
    let mut next = c.clone();
    next.set("folders.source", w.get(SRC));
    next.set("folders.destination", w.get(DEST));
    for (i, (k, _, _)) in MODES.iter().enumerate() {
        next.set(k, yes(w.checked(MERGE + i as i32)))
    }
    for &(id, k) in FLAGS {
        next.set(k, yes(w.checked(id)))
    }
    for &(id, k) in TEXTS {
        let s = w.get(id);
        if matches!(id, KEY | ASR_KEY) {
            next.set(k, s)
        } else {
            next.set(k, s.trim())
        }
    }
    let sheet = w.checked(FRAMES) && w.index(FRAME_MODE) == 1;
    next.set(
        "options.contact_sheet",
        if sheet {
            w.get(FRAME_VALUE).trim().to_owned()
        } else {
            "0".into()
        },
    );
    next.set(
        "options.frame_interval",
        if sheet {
            "1".into()
        } else {
            w.get(FRAME_VALUE).trim().to_owned()
        },
    );
    next.set(
        "video.keep_aspect_ratio",
        if w.checked(ASPECT) { "+yes" } else { "-no" },
    );
    next.set(
        "audio.tracks",
        match w.get(TRACK).trim().to_lowercase().as_str() {
            "все" => "all",
            "авто" => "auto",
            s => s,
        },
    );
    for &(id, k, _, _) in FIELDS {
        let mut value = w.get(id + 1).trim().to_owned();
        if matches!(id, ACODEC | CHANNELS | VCODEC | ROTATE | SUB | CONTAINER) {
            value = value.split_whitespace().next().unwrap_or("").into()
        }
        if matches!(id, ACODEC | VCODEC | NORM) {
            value.make_ascii_lowercase()
        }
        if launch
            && id == LENGTH
            && w.checked(LENGTH)
            && matches!(next.mode(), Mode::Video | Mode::Audio | Mode::Copy)
        {
            value = length(w)?
        }
        if matches!(id, FROM | LENGTH) {
            value = value.replace(':', "-")
        }
        next.set(
            k,
            format!("{}{value}", if w.checked(id) { "+" } else { "-" }),
        )
    }
    let gpu = w.index(GPU);
    next.set(
        "gpu.hw_accel",
        match gpu {
            1 => "+nvidia",
            2 => "+intel",
            _ => "-off",
        },
    );
    for (id, k) in [(PRESET, "gpu.preset"), (TUNE, "gpu.tune"), (RC, "gpu.rc")] {
        let val = w.get(id);
        next.set(
            k,
            if gpu == 0 || gpu == 2 && id != PRESET || val == UNSET {
                "-".into()
            } else {
                format!("+{}", val.split_whitespace().next().unwrap_or(""))
            },
        );
    }
    next.set("gui.precheck", "yes");
    Ok(next)
}

enum Notice {
    Version(String),
    Update(Result<(String, bool)>),
    Gpu(String, String, Result<String>),
    Estimate(Result<String>),
}
fn probe(top: &Window, c: &Config, send: &Sender<Notice>) {
    top.set(VERSION, "ffmpeg: определяется...");
    top.color(VERSION, 0x696969);
    let tx = send.clone();
    let ff = c.ff.clone();
    thread::spawn(move || {
        let s = media::version(&ff, &AtomicBool::new(false)).unwrap_or_default();
        let _ = tx.send(Notice::Version(s));
    });
}
fn gpu_probe(w: &Window, c: &Config, send: &Sender<Notice>) {
    w.set(HW_STATUS, "");
    let mut next = c.clone();
    if w.index(GPU) == 0 || !next.ff.is_file() {
        return;
    }
    let name = w.get(GPU);
    let codec = w.get(VCODEC + 1);
    // The form probes the family shown by the combo, even when the
    // checkbox is off. The encoder still uses the actual checked settings.
    next.set(
        "gpu.hw_accel",
        if w.index(GPU) == 1 {
            "+nvidia"
        } else {
            "+intel"
        },
    );
    let shown = codec.to_ascii_lowercase();
    next.set(
        "video.codec",
        if shown.contains("x265") || shown.contains("hevc") {
            "+libx265"
        } else if shown.contains("av1") {
            "+libsvtav1"
        } else {
            "+libx264"
        },
    );
    let tx = send.clone();
    thread::spawn(move || {
        let _ = tx.send(Notice::Gpu(
            name,
            codec,
            media::gpu_encoder(&next, &AtomicBool::new(false)),
        ));
    });
}

fn numeric_version(v: &str) -> Option<Vec<u64>> {
    let n = v.split('-').next()?;
    if !valid(r"^[0-9]{1,9}(\.[0-9]{1,9}){1,3}$", n) {
        return None;
    }
    let mut parts: Vec<u64> = n
        .split('.')
        .map(str::parse)
        .collect::<Result<_, _>>()
        .ok()?;
    while parts.last() == Some(&0) {
        parts.pop();
    }
    Some(parts)
}
fn updates(c: &Config, current: &str) -> Result<(String, bool)> {
    let (rc, s) = media::capture(
        &c.curl,
        &[
            "-q",
            "-fsS",
            "--max-time",
            "8",
            "--user-agent",
            "ffmpeg-gui/1.0",
            "https://www.gyan.dev/ffmpeg/builds/release-version",
        ],
        12,
        &AtomicBool::new(false),
    )?;
    ensure!(rc == 0, "Не удалось проверить версию FFmpeg");
    let version = s.trim();
    let latest = numeric_version(version).context("Неизвестный ответ сервера")?;
    Ok(match numeric_version(current) {
        Some(v) if v >= latest => (format!("актуально ({version})"), false),
        Some(_) => (format!("Скачать {version}"), true),
        None if current.is_empty() => (format!("Скачать {version}"), true),
        None => (format!("релиз {version}"), true),
    })
}
fn estimate(c: &Config) -> Result<String> {
    let files = state::inputs(c, false)?;
    let mut n = 0u64;
    let mut unknown = 0;
    let interval = c
        .get("options.frame_interval")
        .parse::<u32>()
        .context("Проверьте интервал кадров")?;
    ensure!(
        (1..=99999).contains(&interval),
        "Укажите интервал 1–99999 с"
    );
    for p in &files {
        if c.get("options.contact_sheet") != "0" {
            n += 1;
            continue;
        }
        if let Ok(info) = Info::probe(c, p, &AtomicBool::new(false))
            && info.duration > 0.
        {
            n += (info.duration / interval as f64).ceil() as u64
        } else {
            unknown += 1
        }
    }
    Ok(format!(
        "Исходников: {}. Примерно {n} PNG. Неизвестная длительность: {unknown}.",
        files.len()
    ))
}

#[test]
fn estimate_counts_unavailable_probes_as_unknown() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let mut c = Config::from_ini(dir.path().into(), "[folders]\nsource=.");
    c.ff = dir.path().join("missing.exe");
    for file in ["a.mp4", "b.mp4"] {
        std::fs::write(dir.path().join(file), "")?;
    }
    assert!(estimate(&c)?.contains("Неизвестная длительность: 2."));
    Ok(())
}

struct App {
    w: Window,
    top: Window,
    expanded: bool,
    update_available: bool,
    current_file: String,
    c: Config,
    version: String,
    send: Sender<Notice>,
    events: Sender<Event>,
    stop: Option<Arc<AtomicBool>>,
    closing: bool,
    results: Vec<PathBuf>,
    dest: PathBuf,
    log: Vec<String>,
    index: usize,
    count: usize,
}
impl App {
    fn launch(&mut self) -> Result<()> {
        let w = &self.w;
        let mut job = snapshot(w, &self.c, true)?;
        if w.get(SRC).trim().is_empty() || !job.src().is_dir() {
            w.alert(
                "Ошибка",
                &format!("Папка источника не найдена:\n{}", w.get(SRC)),
                MB_ICONERROR,
            );
            return Ok(());
        }
        job.validate()?;
        if job.mode() != Mode::Asr {
            let modes: Vec<_> = MODES
                .iter()
                .filter(|(k, _, _)| job.on(k))
                .map(|(_, mode, s)| match mode {
                    Mode::Merge => "объединение файлов",
                    Mode::Extract => "извлечение аудио без перекодирования",
                    Mode::Frames => "извлечение кадров",
                    Mode::Copy => "копирование кодеков",
                    Mode::Audio => "только аудио",
                    _ => *s,
                })
                .collect();
            if modes.len() > 1
                && !w.alert(
                    "Конфликт режимов",
                    &format!(
                        "Включено несколько взаимоисключающих режимов:\n\n  - {}\n\nБудет применён только «{}», остальные проигнорированы.\n\nПродолжить?",
                        modes.join("\n  - "),
                        modes[0]
                    ),
                    MB_YESNO | MB_ICONWARNING,
                )
            {
                return Ok(());
            }
        } else if job.selected.is_empty() {
            let extra = state::inputs(&job, true)?
                .len()
                .saturating_sub(state::inputs(&job, false)?.len());
            if extra > 0
                && w.alert(
                    "ASR",
                    &format!(
                        "Включить записи диктофона в этот запуск? Дополнительных WAV, FLAC и Opus: {extra}."
                    ),
                    MB_YESNO | MB_DEFBUTTON2 | MB_ICONQUESTION,
                )
            {
                job.set(
                    "other.format_files_in",
                    format!("{},wav,flac,opus", job.get("other.format_files_in")),
                )
            }
        }
        let stop = Arc::new(AtomicBool::new(false));
        self.stop = Some(stop.clone());
        self.log.clear();
        self.results.clear();
        self.dest = job.dest();
        self.index = 0;
        self.count = 0;
        self.current_file.clear();
        w.set(CURRENT, "Запуск...");
        w.set(TOTAL, "");
        w.set(STATUS, "");
        w.set(COMMAND, "");
        for id in [PROGRESS, OVERALL] {
            w.send(id, PBM_SETPOS, 0, 0);
        }
        w.enable(START, false);
        w.enable(RESULTS, false);
        w.enable(STOP, true);
        let send = self.events.clone();
        thread::spawn(move || {
            let result = std::panic::catch_unwind(|| Work::new(job, stop, send.clone()).run())
                .unwrap_or_else(|_| Err(anyhow::anyhow!("Обработчик неожиданно завершился")));
            let _ = send.send(Event::Done(result));
        });
        Ok(())
    }
    fn action(&mut self, id: i32) -> Result<()> {
        let w = &self.w;
        match id {
            SRC => {
                self.c.selected.clear();
                w.set(SELECTION, SOURCE_CAPTION)
            }
            BROWSE_SRC => w.choose_folder(SRC, Some("Select source folder")),
            BROWSE_DST => w.choose_folder(DEST, Some("Select destination folder")),
            MORE => {
                self.expanded = !self.expanded;
                layout(&self.top, w, self.expanded)
            }
            PATHS => {
                dialog::paths(w, &mut self.c)?;
                probe(&self.top, &self.c, &self.send)
            }
            PROFILE => {
                dialog::profiles(w)?;
                gpu_probe(w, &self.c, &self.send)
            }
            FILES => {
                let mut config = snapshot(w, &self.c, false)?;
                dialog::files(w, &mut config)?;
                self.c.selected = config.selected;
            }
            FRAME_MODE => {
                let sheet = self.c.get("options.contact_sheet");
                w.set(
                    FRAME_VALUE,
                    if w.index(FRAME_MODE) == 0 {
                        self.c.get("options.frame_interval")
                    } else if sheet == "0" {
                        "12"
                    } else {
                        sheet
                    },
                )
            }
            ESTIMATE => {
                let mut c = snapshot(w, &self.c, false)?;
                if w.index(FRAME_MODE) != 0 {
                    c.set(
                        "options.contact_sheet",
                        w.get(FRAME_VALUE).trim().to_owned(),
                    );
                    c.set("options.frame_interval", "1")
                }
                let tx = self.send.clone();
                w.enable(ESTIMATE, false);
                thread::spawn(move || {
                    let _ = tx.send(Notice::Estimate(estimate(&c)));
                });
            }
            GPU => {
                let intel = w.index(GPU) == 2;
                let mut preset = self.c.flag("gpu.preset").unwrap_or(UNSET);
                if intel && !QSV.contains(&preset) {
                    preset = "medium"
                }
                if !intel && ["veryfast", "faster", "slower", "veryslow"].contains(&preset) {
                    preset = "p5"
                }
                w.items(PRESET, if intel { QSV } else { PRESETS }, preset);
                let info = match w.index(GPU) {
                    1 => {
                        "Кодеки автоматически заменяются: libx264->h264_nvenc, libx265->hevc_nvenc, libsvtav1->av1_nvenc"
                    }
                    2 => {
                        "Кодеки автоматически заменяются: libx264->h264_qsv, libx265->hevc_qsv, libsvtav1->av1_qsv"
                    }
                    _ => "",
                };
                w.color(HW_STATUS, 0);
                w.set(HW_STATUS, info);
                sync(w, id)
            }
            DOCTOR => {
                w.alert(
                    "Проверка окружения",
                    &dialog::environment(w, &self.c),
                    MB_ICONINFORMATION,
                );
            }
            UPDATE => {
                self.top.enable(UPDATE, false);
                self.top.set(UPDATE, "Запрос...");
                let tx = self.send.clone();
                let version = self.version.clone();
                let c = self.c.clone();
                thread::spawn(move || {
                    let _ = tx.send(Notice::Update(updates(&c, &version)));
                });
            }
            DOWNLOAD if self.update_available => {
                w.open("https://www.gyan.dev/ffmpeg/builds/ffmpeg-release-essentials.zip")
            }
            RESTORE => {
                if let Some(path) = w.select_file("Данные ASR\0*.asr.json\0\0") {
                    let txt = crate::asr::restore(&path)?;
                    w.alert("Восстановлено", &string(&txt), MB_ICONINFORMATION);
                }
            }
            START if self.stop.is_none() => return self.launch(),
            STOP => self.cancel(),
            RESULTS => {
                self.results.retain(|p| p.exists());
                if let Some(first) = self.results.first() {
                    if self.results.len() == 1 && first.is_file() {
                        crate::process::command(&video_common::system_binary("explorer.exe")?)
                            .arg(format!("/select,{}", first.display()))
                            .spawn()?;
                    } else {
                        let folder = if first.is_dir() {
                            first
                        } else {
                            first.parent().unwrap()
                        };
                        let common = self
                            .results
                            .iter()
                            .all(|p| p == folder || p.parent() == Some(folder));
                        w.open(&string(if common { folder } else { &self.dest }))
                    }
                } else {
                    w.enable(RESULTS, false)
                }
            }
            LOG => dialog::log(w, &self.log)?,
            MERGE..=AUDIO | ASR | VBIT | QUALITY | FROM | LENGTH | LENGTH_MODE | 231 | 233 => {
                sync(w, id)
            }
            _ => (),
        }
        Ok(())
    }
    fn cancel(&self) {
        if let Some(stop) = &self.stop {
            stop.store(true, Ordering::Release);
            self.w.enable(STOP, false)
        }
    }
    fn notice(&mut self, n: Notice) -> Result<()> {
        if self.closing {
            return Ok(());
        }
        let w = &self.w;
        match n {
            Notice::Version(v) => {
                self.version = v;
                self.top.color(
                    VERSION,
                    if self.version.is_empty() {
                        0x2222b2
                    } else {
                        0x006400
                    },
                );
                self.top.set(
                    VERSION,
                    &format!(
                        "ffmpeg: {}",
                        if self.version.is_empty() {
                            "не найден в PATH"
                        } else {
                            &self.version
                        }
                    ),
                );
                if !self.version.is_empty() {
                    gpu_probe(w, &self.c, &self.send)
                }
            }
            Notice::Gpu(name, codec, r) if name == w.get(GPU) && codec == w.get(VCODEC + 1) => {
                match r {
                    Ok(_) => (),
                    Err(_) => {
                        let hardware = if w.index(GPU) == 1 {
                            "NVIDIA NVENC"
                        } else {
                            "Intel QSV"
                        };
                        w.color(HW_STATUS, 0x2222b2);
                        w.set(
                            HW_STATUS,
                            &format!(
                                "{hardware} недоступен (нет GPU/драйвера) — переключено на CPU"
                            ),
                        );
                        w.send(GPU, CB_SETCURSEL, 0, 0);
                        sync(w, 0)
                    }
                }
            }
            Notice::Gpu(..) => (),
            Notice::Update(r) => {
                self.top.enable(UPDATE, true);
                self.top.set(UPDATE, "Проверить обновления");
                self.update_available = false;
                match r {
                    Ok((s, on)) => {
                        self.update_available = on;
                        self.top
                            .color(DOWNLOAD, if on { 0xe16941 } else { 0x808080 });
                        self.top.set(DOWNLOAD, &s);
                    }
                    Err(e) => {
                        self.top.color(DOWNLOAD, 0x2222b2);
                        self.top.set(DOWNLOAD, "ошибка запроса");
                        self.top.alert(
                            "Ошибка проверки обновлений",
                            &e.to_string(),
                            MB_ICONWARNING,
                        );
                    }
                }
            }
            Notice::Estimate(r) => {
                w.enable(ESTIMATE, true);
                w.alert("Оценка", &r?, MB_OK);
            }
        }
        Ok(())
    }
    fn event(&mut self, event: Event) {
        let w = &self.w;
        match event {
            Event::Log(line) => self.log.push(line),
            Event::Command(cmd) => w.set(COMMAND, &cmd),
            Event::File(i, count, name) => {
                self.index = i;
                self.count = count;
                if i == 1 {
                    w.set(STATUS, &counts(0, 0, 0))
                }
                w.set(CURRENT, &name);
                self.current_file = name;
                w.set(TOTAL, &format!("Файл {i} из {count}"));
                w.send(PROGRESS, PBM_SETPOS, 0, 0);
                w.send(OVERALL, PBM_SETPOS, 100 * (i - 1) / count, 0);
            }
            Event::Counts(ok, fail, skip) => w.set(STATUS, &counts(ok, fail, skip)),
            Event::Progress(phase, n) => {
                if self.current_file.is_empty() {
                    w.set(CURRENT, &phase);
                } else if matches!(phase.as_str(), "FFmpeg" | "Обработано" | "Часть 1/1")
                {
                    w.set(CURRENT, &self.current_file);
                } else {
                    w.set(CURRENT, &format!("{} · {phase}", self.current_file));
                }
                w.send(PROGRESS, PBM_SETPOS, n as usize, 0);
                if let Some(total) =
                    (100 * self.index.saturating_sub(1) + n as usize).checked_div(self.count)
                {
                    w.send(OVERALL, PBM_SETPOS, total, 0);
                }
            }
            Event::Done(result) => {
                let stopped = self.stop.take().is_some_and(|s| s.load(Ordering::Acquire));
                w.enable(START, true);
                w.enable(STOP, false);
                w.set(TOTAL, &format!("Файлов: {} / {}", self.index, self.count));
                let mut error = None;
                let heading = match result {
                    Ok(s) => {
                        let mut report = counts(s.ok, s.failed, s.skipped);
                        if s.left > 0 {
                            report += &format!("   Не обработано: {}", s.left)
                        }
                        self.results = s.results;
                        if s.fallback > 0 {
                            report += &format!("   Локально после сбоя службы: {}", s.fallback)
                        }
                        w.set(STATUS, &report);
                        if stopped {
                            "Отменено"
                        } else if s.failed > 0 {
                            error = Some(format!("Файлов с ошибками: {}", s.failed));
                            "Ошибка"
                        } else if self.count == 0 {
                            "Входных файлов нет"
                        } else {
                            w.send(PROGRESS, PBM_SETPOS, 100, 0);
                            w.send(OVERALL, PBM_SETPOS, 100, 0);
                            if s.fallback > 0 {
                                "Готово с локальной обработкой"
                            } else {
                                "Готово"
                            }
                        }
                    }
                    Err(_) if stopped => "Отменено",
                    Err(e) => {
                        error = Some(format!("{e:#}"));
                        "Ошибка"
                    }
                };
                w.enable(RESULTS, !self.results.is_empty());
                w.set(CURRENT, heading);
                if let Some(message) = error
                    && !self.closing
                {
                    let reason = self
                        .log
                        .iter()
                        .rev()
                        .find(|s| s.contains("Ошибка:"))
                        .cloned()
                        .unwrap_or_default();
                    self.log.push(message.clone());
                    w.alert(
                        "Ошибка скрипта",
                        &format!("{message}\n{reason}"),
                        MB_ICONERROR,
                    );
                }
            }
        }
    }
}

fn counts(ok: usize, fail: usize, skip: usize) -> String {
    format!("OK: {ok}   Ошибки: {fail}   Пропущено: {skip}")
}

fn event_loop(top: Window, mut w: Window, c: Config) -> Result<()> {
    let (send, rx) = mpsc::channel();
    let (events, worker) = mpsc::channel();
    w.tooltips(&[
        (
            ASR,
            "Вместо конвертации отправляется звук на сервер распознавания.",
        ),
        (
            PEOPLE,
            "От 1 до 50. Пустое поле — определить автоматически.",
        ),
        (TRACK, "Авто, Все или номер с единицы."),
        (
            DRY,
            "Показать план без создания результатов. Включённые службы проверяются по сети.",
        ),
        (SILENT, "Сдвигать границы частей к ближайшим паузам."),
        (FROM + 1, "чч:мм:сс"),
        (LENGTH + 1, "чч:мм:сс"),
    ]);
    probe(&top, &c, &send);
    if !c.warnings.is_empty() {
        w.alert("config.ini", &c.warnings.join("\n"), MB_ICONWARNING);
    }
    let mut app = App {
        w,
        top,
        expanded: false,
        update_available: false,
        current_file: String::new(),
        c,
        version: String::new(),
        send,
        events,
        stop: None,
        closing: false,
        results: vec![],
        dest: PathBuf::new(),
        log: vec![],
        index: 0,
        count: 0,
    };
    let mut pending: Vec<Event> = Vec::new();
    unsafe {
        let h = app.top.h;
        SetTimer(h, 1, 80, None);
        let mut msg = MSG::default();
        while GetMessageW(&mut msg, null_mut(), 0, 0) > 0 {
            match msg.message {
                CLOSED if msg.hwnd == h => {
                    if app.stop.is_none() {
                        break;
                    }
                    app.closing = true;
                    app.cancel();
                    EnableWindow(h, 0);
                }
                ACTION if msg.hwnd == h && !app.closing => {
                    if let Err(e) = app.action(msg.wParam as i32) {
                        let title = match msg.wParam as i32 {
                            START => "Проверка настроек",
                            PROFILE => "Наборы",
                            FILES => BATCH_TITLE,
                            ESTIMATE => "Оценка",
                            _ => TITLE,
                        };
                        app.w.alert(title, &format!("{e:#}"), MB_ICONWARNING);
                    }
                }
                WM_KEYDOWN if msg.wParam == b'L' as usize && GetKeyState(VK_CONTROL as i32) < 0 => {
                    PostMessageW(h, ACTION, LOG as usize, 0);
                }
                WM_TIMER if msg.hwnd == h => {
                    let paused = app.top.minimized() && !app.closing;
                    for event in worker.try_iter() {
                        if let Event::Log(line) = event {
                            app.log.push(line);
                            continue;
                        }
                        if matches!(event, Event::File(..)) {
                            pending.retain(|e| !matches!(e, Event::Progress(..)))
                        }
                        pending.retain(|e| {
                            std::mem::discriminant(e) != std::mem::discriminant(&event)
                        });
                        pending.push(event);
                    }
                    if !paused {
                        for n in rx.try_iter() {
                            if let Err(e) = app.notice(n) {
                                app.w.alert(TITLE, &format!("{e:#}"), MB_ICONWARNING);
                            }
                        }
                        for event in pending.drain(..) {
                            app.event(event)
                        }
                    }
                    if app.closing && app.stop.is_none() {
                        break;
                    }
                }
                _ => {
                    if IsDialogMessageW(h, &msg) == 0 {
                        TranslateMessage(&msg);
                        DispatchMessageW(&msg);
                    }
                }
            }
        }
        KillTimer(h, 1);
    }
    Ok(())
}
