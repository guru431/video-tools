mod native;
use crate::{
    config::*,
    doctor,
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

const TITLE: &str = "Video Converter (FFmpeg) v22";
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
        "Кодек",
        &["aac", "libmp3lame", "libopus", "libvorbis", "flac"],
    ),
    (
        CHANNELS,
        "audio.channels",
        "Каналы",
        &["1 - Mono", "2 - Stereo"],
    ),
    (ABIT, "audio.bitrate", "Кбит/с", &[]),
    (RATE, "audio.sampling_rate", "Частота, Гц", &[]),
    (
        NORM,
        "audio.normalize",
        "Нормализация",
        &["loudnorm", "dynaudnorm"],
    ),
    (
        VCODEC,
        "video.codec",
        "Кодек",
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
            "hevc_qsv",
            "av1_qsv",
        ],
    ),
    (
        RES,
        "video.resolution",
        "Разрешение",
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
    (VBIT, "video.bitrate", "Кбит/с", &[]),
    (FPS, "video.framerate", "Кадры/с", &[]),
    (QUALITY, "video.quality", "CRF / CQ", &[]),
    (
        ROTATE,
        "video.rotation",
        "Поворот",
        &[
            "1 - По часовой",
            "2 - Против часовой",
            "0 - С отражением",
            "3 - С отражением",
        ],
    ),
    (
        SUB,
        "video.subtitles",
        "Субтитры",
        &["burn - На видео", "meta - Дорожкой"],
    ),
    (
        CONTAINER,
        "video.container",
        "Контейнер",
        &["mp4", "mkv", "webm", "avi", "ts"],
    ),
    (SPEED, "speed.playback_speed", "Скорость", &[]),
    (THREADS, "performance.threads", "Потоки", &[]),
    (FROM, "split.start", "Начало", &[]),
    (LENGTH, "split.length", "Длина", &[]),
];
const FLAGS: &[(i32, &str)] = &[
    (OVERWRITE, "options.overwrite_existing"),
    (DRY, "other.dry_run"),
    (LOGGING, "other.enable_log"),
    (SILENT, "split.split_by_silence"),
    (REMOTE, "remote.enabled"),
    (ASR, "asr.enabled"),
    (DIAR, "asr.diarize"),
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

fn field(w: &Window, c: &Config, id: i32, x: i32, y: i32, label_width: i32, width: i32) {
    let &(_, k, label, options) = FIELDS.iter().find(|f| f.0 == id).unwrap();
    let enabled = c.flag(k).is_some() && !(id == VBIT && c.flag("video.quality").is_some());
    w.check(id, label, enabled, x, y, label_width);
    let val = c.val(k);
    let v = if id == LENGTH || id == FROM {
        val.replace('-', ":")
    } else {
        val.into()
    };
    if options.is_empty() {
        w.edit(id + 1, &v, x + label_width, y, width)
    } else {
        w.combo(id + 1, options, &v, id == RES, x + label_width, y, width)
    }
}
fn form(w: &Window, c: &Config) {
    w.text(VERSION, "Проверяю FFmpeg…", 14, 14, 267);
    w.button(UPDATE, "Проверить обновления", [289, 8, 182, 28]);
    w.button(DOWNLOAD, "Скачать FFmpeg", [477, 8, 145, 28]);
    w.visible(DOWNLOAD, false);
    w.button(DOCTOR, "Проверить окружение", [632, 8, 202, 28]);
    for (id, name, key, y) in [
        (SRC, "Источник", "folders.source", 45),
        (DEST, "Назначение", "folders.destination", 76),
    ] {
        w.label(name, 14, y + 3, 100);
        let path = if c.get(key).is_empty() {
            String::new()
        } else {
            string(&c.path(key))
        };
        w.edit(id, &path, 114, y, 534);
        w.button(id + 2, "…", [654, y, 37, 24])
    }
    w.button(FILES, "Состав пакета…", [698, 44, 136, 26]);
    w.button(PROFILE, "Наборы…", [698, 75, 136, 26]);
    w.text(SELECTION, "Вся папка с подпапками", 114, 104, 550);
    w.group("Режим и обработка", [12, 125, 822, 114]);
    for ((key, _, label), (id, x, y, width)) in MODES.iter().zip([
        (MERGE, 26, 146, 170),
        (EXTRACT, 203, 146, 280),
        (FRAMES, 26, 175, 148),
        (COPY, 489, 146, 185),
        (AUDIO, 689, 146, 133),
    ]) {
        w.check(id, label, c.on(key), x, y, width)
    }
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
        177,
        175,
        157,
    );
    w.edit(
        FRAME_VALUE,
        c.get(if sheet {
            "options.contact_sheet"
        } else {
            "options.frame_interval"
        }),
        341,
        175,
        53,
    );
    w.button(ESTIMATE, "Оценить", [401, 174, 90, 25]);
    field(w, c, THREADS, 515, 175, 82, 56);
    field(w, c, SPEED, 666, 175, 89, 61);
    for (id, title, x, width, k) in [
        (
            OVERWRITE,
            "Перезаписывать существующие",
            26,
            265,
            "options.overwrite_existing",
        ),
        (DRY, "Пробный запуск", 304, 167, "other.dry_run"),
        (LOGGING, "Запись лога", 492, 135, "other.enable_log"),
    ] {
        w.check(id, title, c.on(k), x, 205, width)
    }
    w.button(MORE, "Дополнительно…", [637, 203, 179, 26]);
    w.group("Аудио", [12, 244, 268, 202]);
    for (i, id) in [ACODEC, CHANNELS, ABIT, RATE, NORM].iter().enumerate() {
        field(w, c, *id, 25, 267 + i as i32 * 29, 126, 116)
    }
    w.label("Дорожки", 26, 416, 93);
    w.combo(
        TRACK,
        &["Авто", "Все", "1", "2"],
        match c.get("audio.tracks") {
            "auto" => "Авто",
            "all" => "Все",
            s => s,
        },
        true,
        151,
        412,
        116,
    );
    w.group("Видео", [290, 244, 544, 202]);
    for (i, id) in [VCODEC, RES, ROTATE, SUB].iter().enumerate() {
        field(w, c, *id, 304, 267 + i as i32 * 29, 111, 161)
    }
    for (i, id) in [FPS, VBIT, QUALITY, CONTAINER].iter().enumerate() {
        field(w, c, *id, 595, 267 + i as i32 * 29, 110, 111)
    }
    w.check(ASPECT, "Сохранять пропорции", c.keep(), 304, 382, 200);
    w.text(HW_STATUS, "", 505, 386, 312);
    w.combo(
        GPU,
        GPU_NAMES,
        match c.flag("gpu.hw_accel") {
            Some("nvidia") => GPU_NAMES[1],
            Some("intel") => GPU_NAMES[2],
            _ => GPU_NAMES[0],
        },
        false,
        304,
        412,
        127,
    );
    for (id, k, label, items, x, width) in [
        (
            PRESET,
            "gpu.preset",
            "Preset",
            if w.index(GPU) == 2 { QSV } else { PRESETS },
            437,
            87,
        ),
        (
            TUNE,
            "gpu.tune",
            "Tune",
            &[UNSET, "hq", "ll", "ull", "lossless"][..],
            575,
            87,
        ),
        (
            RC,
            "gpu.rc",
            "RC",
            &[UNSET, "vbr", "cbr", "constqp"][..],
            707,
            87,
        ),
    ] {
        let dx = match id {
            RC => 23,
            TUNE => 39,
            _ => 45,
        };
        w.label(label, x, 415, dx);
        w.combo(
            id,
            items,
            c.flag(k).unwrap_or(UNSET),
            false,
            x + dx,
            412,
            width,
        )
    }
    w.group("Фрагмент и нарезка", [12, 451, 822, 87]);
    field(w, c, FROM, 25, 473, 80, 87);
    w.combo(
        LENGTH_MODE,
        &["Длительность", "До"],
        "Длительность",
        false,
        203,
        473,
        129,
    );
    field(w, c, LENGTH, 343, 473, 71, 85);
    w.check(
        SILENT,
        "По тишине",
        c.on("split.split_by_silence"),
        519,
        473,
        110,
    );
    w.edit(SIL_DUR, c.get("split.silence_duration"), 632, 473, 51);
    w.label("с", 687, 476, 19);
    w.edit(SIL_DB, c.get("split.silence_threshold"), 713, 473, 103);
    w.text(CLIP, "", 26, 505, 787);
    w.group("Служба конвертации", [12, 543, 822, 86]);
    w.check(
        REMOTE,
        "Считать на сервере",
        c.on("remote.enabled"),
        25,
        564,
        175,
    );
    w.label("Устройство", 235, 568, 99);
    w.combo(
        PREFER,
        &["auto", "gpu", "cpu"],
        c.get("remote.prefer"),
        false,
        334,
        564,
        108,
    );
    w.label("Ждать карту, с", 501, 568, 133);
    w.edit(WAIT, c.get("remote.wait_timeout"), 634, 564, 182);
    w.group("Распознавание речи вместо конвертации", [12, 634, 822, 86]);
    w.check(ASR, "Распознавать", c.on("asr.enabled"), 25, 655, 132);
    w.label("Язык", 165, 658, 44);
    w.combo(
        LANG,
        &["ru", "en"],
        c.get("asr.language"),
        true,
        209,
        655,
        70,
    );
    w.check(
        DIAR,
        "Разметка говорящих",
        c.on("asr.diarize"),
        295,
        655,
        181,
    );
    w.label("Число", 480, 659, 51);
    w.edit(PEOPLE, c.get("asr.num_speakers"), 535, 655, 45);
    w.label("Дорожка", 595, 659, 73);
    w.edit(ASR_TRACK, c.get("asr.audio_track"), 668, 655, 45);
    w.button(RESTORE, "Из JSON…", [721, 654, 95, 25]);
    for (id, key, pwd, api, y) in [
        (ENDPOINT, "remote.endpoint", KEY, "remote.api_key", 594),
        (ASR_ENDPOINT, "asr.endpoint", ASR_KEY, "asr.api_key", 685),
    ] {
        w.label("Адрес", 25, y + 3, 58);
        w.edit(id, c.get(key), 85, y, 421);
        w.label("Ключ", 519, y + 3, 52);
        w.edit(pwd, c.get(api), 570, y, 246)
    }
    w.button(RESULTS, "Папка результата", [12, 730, 180, 34]);
    w.child(
        START,
        "BUTTON",
        "Начать перекодирование",
        [202, 730, 291, 34],
        WS_TABSTOP | BS_OWNERDRAW as u32,
        BOLD,
    );
    w.button(STOP, "Остановить", [503, 730, 163, 34]);
    w.button(LOG, "Журнал…", [676, 730, 158, 34]);
    w.enable(RESULTS, false);
    w.enable(STOP, false);
    w.text(CURRENT, "Текущий файл", 14, 775, 433);
    w.text(TOTAL, "Всего файлов", 14, 800, 433);
    for (id, y) in [(PROGRESS, 774), (OVERALL, 799)] {
        w.child(id, "msctls_progress32", "", [450, y, 384, 18], 0, REG);
    }
    w.text(STATUS, "Готов к работе", 14, 825, 817);
    w.label("Команда", 14, 853, 78);
    w.child(
        COMMAND,
        "EDIT",
        "",
        [92, 849, 742, 24],
        (ES_AUTOHSCROLL | ES_READONLY) as u32 | WS_TABSTOP,
        REG,
    );
}
pub fn run() -> Result<()> {
    let mut c = Config::load(env::current_exe()?.parent().unwrap().into())?;
    prepare_choices(&mut c);
    init(&c.base)?;
    let w = Window::new(null_mut(), TITLE, 846, 885)?;
    form(&w, &c);
    w.show();
    w.focus(SRC);
    event_loop(w, c)
}

mod dialog;
fn prepare_choices(c: &mut Config) {
    let intel = c.flag("gpu.hw_accel") == Some("intel");
    for (key, pattern, default) in [
        ("audio.codec", r"^[A-Za-z0-9_][A-Za-z0-9_.-]*$", "aac"),
        ("audio.channels", r"^0*[1-9][0-9]*$", "2"),
        ("audio.normalize", "^(loudnorm|dynaudnorm)$", "loudnorm"),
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
                "{key} — недопустимое значение. В форме выбрано {default}"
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
    if (MERGE..=AUDIO).contains(&changed) && w.checked(changed) {
        for id in MERGE..=AUDIO {
            if id != changed {
                w.mark(id, false)
            }
        }
    }
    if changed == VBIT && w.checked(VBIT) {
        w.mark(QUALITY, false)
    }
    if w.checked(QUALITY) {
        w.mark(VBIT, false)
    }
    let asr = w.checked(ASR);
    let files = !asr && !w.checked(MERGE) && !w.checked(EXTRACT) && !w.checked(FRAMES);
    let sound = files && !w.checked(COPY);
    let video = sound && !w.checked(AUDIO);
    let gpu = w.index(GPU);
    for id in MERGE..=AUDIO {
        w.enable(id, !asr)
    }
    for &(id, _, _, _) in FIELDS {
        let on = match id {
            FROM | LENGTH | THREADS => files,
            ACODEC..=NORM | SPEED => sound,
            _ => video,
        };
        w.enable(id, on);
        w.enable(
            id + 1,
            on && !(id == VBIT && w.checked(QUALITY) || id == QUALITY && w.checked(VBIT)),
        );
    }
    for id in [ASPECT, TRACK, GPU] {
        w.enable(id, video)
    }
    for id in [PRESET, TUNE, RC] {
        w.enable(id, video && gpu > 0 && (gpu == 1 || id == PRESET))
    }
    for id in [FRAME_MODE, FRAME_VALUE, ESTIMATE] {
        w.enable(id, !asr)
    }
    for id in [SILENT, SIL_DUR, SIL_DB] {
        w.enable(id, files)
    }
    w.enable(LENGTH_MODE, files && w.checked(FROM));
    if !w.checked(FROM) {
        w.send(LENGTH_MODE, CB_SETCURSEL, 0, 0);
    }
    for id in [REMOTE, PREFER, WAIT, ENDPOINT, KEY] {
        w.enable(id, video)
    }
    w.set(
        START,
        if asr {
            "Начать распознавание"
        } else {
            "Начать перекодирование"
        },
    );
    let hint = if w.checked(FROM) && w.checked(LENGTH) {
        match length(w) {
            Ok(len) => format!("Начало {}    •    Длительность {len}", w.get(FROM + 1)),
            Err(e) => e.to_string(),
        }
    } else {
        "Для нарезки включите только длину. Для одного фрагмента укажите начало и длительность или конец.".into()
    };
    w.set(CLIP, &hint);
}
fn snapshot(w: &Window, c: &Config) -> Result<Config> {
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
            w.get(FRAME_VALUE)
        } else {
            "0".into()
        },
    );
    next.set(
        "options.frame_interval",
        if sheet {
            "1".into()
        } else {
            w.get(FRAME_VALUE)
        },
    );
    next.set(
        "video.keep_aspect_ratio",
        if w.checked(ASPECT) { "+yes" } else { "-no" },
    );
    next.set(
        "audio.tracks",
        match w.get(TRACK).trim() {
            "Все" => "all",
            "Авто" => "auto",
            s => s,
        },
    );
    for &(id, k, _, _) in FIELDS {
        let mut value = w.get(id + 1).trim().to_owned();
        if matches!(id, ACODEC | CHANNELS | VCODEC | ROTATE | SUB | CONTAINER) {
            value = value.split_whitespace().next().unwrap_or("").into()
        }
        if id == LENGTH && w.checked(LENGTH) && !w.checked(ASR) {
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
fn probe(w: &Window, c: &Config, send: &Sender<Notice>) {
    let tx = send.clone();
    let ff = c.ff.clone();
    w.enable(UPDATE, false);
    thread::spawn(move || {
        let s = media::version(&ff, &AtomicBool::new(false)).unwrap_or_default();
        let _ = tx.send(Notice::Version(s));
    });
}
fn gpu_probe(w: &Window, c: &Config, send: &Sender<Notice>) {
    w.set(HW_STATUS, "");
    let Ok(next) = snapshot(w, c) else { return };
    if w.index(GPU) == 0 || !next.ff.is_file() {
        return;
    }
    let name = w.get(GPU);
    let codec = w.get(VCODEC + 1);
    let tx = send.clone();
    w.set(HW_STATUS, "Проверяю аппаратный кодек…");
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
            "10",
            "https://www.gyan.dev/ffmpeg/builds/release-version",
        ],
        12,
        &AtomicBool::new(false),
    )?;
    ensure!(rc == 0, "Не удалось проверить версию FFmpeg");
    let version = s.trim();
    let latest = numeric_version(version).context("Неизвестный ответ сервера")?;
    Ok(match numeric_version(current) {
        Some(v) if v >= latest => ("Обновлений нет".into(), false),
        Some(_) => (format!("Скачать {version}"), true),
        None => (format!("Релиз {version}"), true),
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
        let d = Info::probe(c, p, &AtomicBool::new(false))?.duration;
        if d > 0. {
            n += (d / interval as f64).ceil() as u64
        } else {
            unknown += 1
        }
    }
    Ok(format!(
        "Исходников: {}. Примерно {n} PNG. Неизвестная длительность: {unknown}.",
        files.len()
    ))
}

struct App {
    w: Window,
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
        let mut job = snapshot(w, &self.c)?;
        job.validate()?;
        if job.mode() != Mode::Asr {
            let modes: Vec<_> = MODES
                .iter()
                .filter(|(k, _, _)| job.on(k))
                .map(|(_, _, s)| *s)
                .collect();
            if modes.len() > 1
                && !w.alert(
                    "Конфликт режимов",
                    &format!(
                        "Включено несколько режимов. Применить только «{}»?",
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
                        "Включить в этот запуск дополнительные записи WAV, FLAC и Opus ({extra})?"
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
        w.set(CURRENT, "Подготовка…");
        w.set(STATUS, "Проверка настроек и инструментов");
        w.set(COMMAND, "");
        for id in [PROGRESS, OVERALL] {
            w.send(id, PBM_SETPOS, 0, 0);
        }
        for id in [START, RESULTS, FILES, MORE, PROFILE, RESTORE, LOG] {
            w.enable(id, false)
        }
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
                w.set(SELECTION, "Вся папка с подпапками")
            }
            BROWSE_SRC => w.choose_folder(SRC),
            BROWSE_DST => w.choose_folder(DEST),
            MORE => {
                dialog::more(w, &mut self.c)?;
                probe(w, &self.c, &self.send)
            }
            PROFILE => {
                dialog::profiles(w)?;
                gpu_probe(w, &self.c, &self.send)
            }
            FILES => {
                let mut config = snapshot(w, &self.c)?;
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
                let mut c = snapshot(w, &self.c)?;
                if w.index(FRAME_MODE) != 0 {
                    c.set("options.contact_sheet", w.get(FRAME_VALUE));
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
                gpu_probe(w, &self.c, &self.send);
                sync(w, id)
            }
            id if id == VCODEC + 1 => gpu_probe(w, &self.c, &self.send),
            DOCTOR => {
                w.alert(
                    "Проверка окружения",
                    &doctor(&snapshot(w, &self.c)?),
                    MB_ICONINFORMATION,
                );
            }
            UPDATE => {
                w.enable(UPDATE, false);
                let tx = self.send.clone();
                let version = self.version.clone();
                let c = self.c.clone();
                thread::spawn(move || {
                    let _ = tx.send(Notice::Update(updates(&c, &version)));
                });
            }
            DOWNLOAD => w.open("https://www.gyan.dev/ffmpeg/builds/ffmpeg-release-essentials.zip"),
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
                        crate::process::command(Path::new("explorer.exe"))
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
            self.w.set(STATUS, "Остановка…");
            self.w.enable(STOP, false)
        }
    }
    fn notice(&mut self, n: Notice) -> Result<()> {
        let w = &self.w;
        match n {
            Notice::Version(v) => {
                self.version = v;
                w.set(
                    VERSION,
                    &format!(
                        "ffmpeg: {}",
                        if self.version.is_empty() {
                            "не найден"
                        } else {
                            &self.version
                        }
                    ),
                );
                w.enable(UPDATE, true);
                gpu_probe(w, &self.c, &self.send)
            }
            Notice::Gpu(name, codec, r) if name == w.get(GPU) && codec == w.get(VCODEC + 1) => {
                match r {
                    Ok(n) => w.set(HW_STATUS, &format!("{n} доступен")),
                    Err(_) => {
                        w.set(HW_STATUS, "GPU недоступен. Выбран CPU");
                        w.send(GPU, CB_SETCURSEL, 0, 0);
                        sync(w, 0)
                    }
                }
            }
            Notice::Gpu(..) => (),
            Notice::Update(r) => {
                w.enable(UPDATE, true);
                let (s, on) = r?;
                w.set(DOWNLOAD, &s);
                w.visible(DOWNLOAD, true);
                w.enable(DOWNLOAD, on)
            }
            Notice::Estimate(r) => {
                w.enable(ESTIMATE, true);
                w.alert("Оценка кадров", &r?, MB_ICONINFORMATION);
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
                w.set(CURRENT, &name);
                w.set(TOTAL, &format!("Файл {i} из {count}"));
                w.send(PROGRESS, PBM_SETPOS, 0, 0);
                w.send(OVERALL, PBM_SETPOS, 100 * (i - 1) / count, 0);
            }
            Event::Progress(phase, n) => {
                w.set(STATUS, &format!("{phase}   {n}%"));
                w.send(PROGRESS, PBM_SETPOS, n as usize, 0);
                if let Some(total) =
                    (100 * self.index.saturating_sub(1) + n as usize).checked_div(self.count)
                {
                    w.send(OVERALL, PBM_SETPOS, total, 0);
                }
            }
            Event::Done(result) => {
                let stopped = self.stop.take().is_some_and(|s| s.load(Ordering::Acquire));
                for id in [START, FILES, MORE, PROFILE, RESTORE, LOG] {
                    w.enable(id, true)
                }
                w.enable(STOP, false);
                let mut failed = false;
                let message = match result {
                    Ok(s) => {
                        failed = !s.success();
                        let text = s.text();
                        self.results = s.results;
                        if !failed {
                            w.send(OVERALL, PBM_SETPOS, 100, 0);
                        }
                        text
                    }
                    Err(_) if stopped => "Остановлено".into(),
                    Err(e) => {
                        failed = true;
                        format!("{e:#}")
                    }
                };
                w.enable(RESULTS, !self.results.is_empty());
                w.set(
                    CURRENT,
                    if stopped {
                        "Остановлено"
                    } else if failed {
                        "Завершено с ошибками"
                    } else {
                        "Готово"
                    },
                );
                w.set(STATUS, &message);
                if failed && !self.closing {
                    let reason = self
                        .log
                        .iter()
                        .rev()
                        .find(|s| s.contains("Ошибка:"))
                        .cloned()
                        .unwrap_or_default();
                    self.log.push(message.clone());
                    w.alert(TITLE, &format!("{message}\n{reason}"), MB_ICONERROR);
                }
            }
        }
    }
}

fn event_loop(mut w: Window, c: Config) -> Result<()> {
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
        (
            RESTORE,
            "Восстановить отсутствующий TXT из .asr.json без сети.",
        ),
        (SILENT, "Сдвигать границы частей к ближайшим паузам."),
        (FROM + 1, "чч:мм:сс"),
        (LENGTH + 1, "чч:мм:сс"),
    ]);
    sync(&w, 0);
    probe(&w, &c, &send);
    if !c.warnings.is_empty() {
        w.alert("Настройки", &c.warnings.join("\n"), MB_ICONWARNING);
    }
    let mut app = App {
        w,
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
    unsafe {
        let h = app.w.h;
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
                        app.w.alert(TITLE, &format!("{e:#}"), MB_ICONWARNING);
                    }
                }
                WM_TIMER if msg.hwnd == h => {
                    if !app.w.minimized() || app.closing {
                        for n in rx.try_iter() {
                            if let Err(e) = app.notice(n) {
                                app.w.alert(TITLE, &format!("{e:#}"), MB_ICONWARNING);
                            }
                        }
                        for event in worker.try_iter() {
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
