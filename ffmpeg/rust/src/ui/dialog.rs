use super::*;
use serde_json::{Value, json};

pub fn more(parent: &Window, c: &mut Config) -> Result<()> {
    let w = Window::new(parent.h, "Дополнительные настройки", 730, 207)?;
    for (i, (label, value)) in [
        ("FFmpeg", string(&c.ff)),
        ("Форматы входа", c.get("other.format_files_in").into()),
        ("Стиль субтитров", c.get("other.subtitles_style").into()),
        ("Файл журнала", c.get("other.log_file").into()),
    ]
    .iter()
    .enumerate()
    {
        let y = 14 + 32 * i as i32;
        w.label(label, 12, y + 4, 134);
        w.edit(10 + i as i32, value, 151, y, if i == 0 { 505 } else { 565 });
    }
    w.button(14, "…", [661, 13, 55, 25]);
    w.check(
        15,
        "Сохранять исходное расширение в имени файла",
        c.on("other.save_old_extension"),
        14,
        143,
        432,
    );
    w.button(16, "Применить", [554, 159, 162, 31]);
    w.modal(parent, |id| {
        match id {
            14 => {
                if let Some(file) = w.select_file("FFmpeg (*.exe)\0*.exe\0\0") {
                    w.set(10, &string(&file))
                }
            }
            16 => {
                let ff = w.get(10);
                let name = ff.trim().trim_matches('"');
                c.ff = if name.is_empty() || matches!(name, "ffmpeg" | "ffmpeg.exe") {
                    locate(&c.base, "ffmpeg.exe")
                } else {
                    c.base.join(name)
                };
                c.set("other.format_files_in", w.get(11));
                c.set("other.subtitles_style", w.get(12));
                c.set("other.log_file", w.get(13));
                c.set("other.save_old_extension", yes(w.checked(15)));
                return Ok(true);
            }
            _ => (),
        }
        Ok(false)
    })
}

pub fn files(parent: &Window, c: &mut Config) -> Result<()> {
    let files = state::inputs(c, true)?;
    ensure!(
        !files.is_empty(),
        "Нет файлов с расширениями из format_files_in"
    );
    let w = Window::new(parent.h, "Состав пакета", 744, 480)?;
    w.label(
        "Щелчок по строке ставит или снимает отметку. Выделенные строки войдут в пакет.",
        13,
        10,
        718,
    );
    w.child(
        10,
        "LISTBOX",
        "",
        [13, 35, 718, 231],
        WS_TABSTOP
            | WS_VSCROLL
            | WS_HSCROLL
            | (LBS_MULTIPLESEL | LBS_NOTIFY | LBS_NOINTEGRALHEIGHT) as u32,
        REG,
    );
    let mut sizes = vec![];
    let mut width = 710;
    let mut ordinary = c.clone();
    ordinary.set("asr.enabled", "no");
    let normal: std::collections::HashSet<_> =
        state::inputs(&ordinary, true)?.into_iter().collect();
    for (i, p) in files.iter().enumerate() {
        let name = string(p.strip_prefix(c.src())?);
        width = width.max(name.chars().count() * 10);
        w.send(10, LB_ADDSTRING, 0, wide(&name).as_ptr() as _);
        let on = if c.selected.is_empty() {
            normal.contains(p)
        } else {
            c.selected.contains(p)
        };
        w.send(10, LB_SETSEL, on as usize, i as _);
        sizes.push(state::size(p))
    }
    w.send(10, LB_SETHORIZONTALEXTENT, width, 0);
    w.text(11, "", 13, 274, 715);
    w.child(
        12,
        "EDIT",
        "Выберите файл, чтобы увидеть номера и языки аудиодорожек.",
        [13, 302, 718, 113],
        WS_VSCROLL | WS_TABSTOP | (ES_READONLY | ES_MULTILINE | ES_AUTOVSCROLL) as u32,
        REG,
    );
    w.button(13, "Снять отметки", [13, 432, 136, 32]);
    w.button(14, "Вся папка", [157, 432, 133, 32]);
    w.button(15, "Только отмеченные", [535, 432, 196, 32]);
    let selected = || -> Vec<usize> {
        let mut ids = vec![0i32; files.len()];
        let n = w.send(10, LB_GETSELITEMS, ids.len(), ids.as_mut_ptr() as _);
        ids.into_iter()
            .take(n.max(0) as usize)
            .map(|i| i as usize)
            .collect()
    };
    let update = || {
        let chosen = selected();
        w.set(
            11,
            &format!(
                "Выбрано {} из {}    •    {:.2} МиБ",
                chosen.len(),
                files.len(),
                chosen.iter().map(|&i| sizes[i]).sum::<u64>() as f64 / 1048576.
            ),
        );
    };
    update();
    let mut choice = None;
    w.modal(parent, |id| {
        match id {
            10 => {
                update();
                if let Some(p) = files.get(w.send(10, LB_GETCARETINDEX, 0, 0) as usize) {
                    let tracks = Info::probe(c, p, &AtomicBool::new(false))?.tracks;
                    let mut lines = vec![format!(
                        "Звук видео: {}    •    ASR: №{}",
                        parent.get(TRACK),
                        parent.get(ASR_TRACK)
                    )];
                    if tracks.is_empty() {
                        lines.push("Звуковые дорожки не найдены".into())
                    }
                    for (i, t) in tracks.iter().enumerate() {
                        lines.push(format!("№{}   {t}", i + 1))
                    }
                    w.set(12, &lines.join("\r\n"))
                }
            }
            13 => {
                w.send(10, LB_SETSEL, 0, -1);
                update()
            }
            14 => {
                choice = Some(vec![]);
                return Ok(true);
            }
            15 => {
                let ids = selected();
                ensure!(
                    !ids.is_empty(),
                    "Нет отмеченных файлов. Предыдущий выбор сохранён."
                );
                choice = Some(ids.iter().map(|&i| files[i].clone()).collect());
                return Ok(true);
            }
            _ => (),
        }
        Ok(false)
    })?;
    if let Some(paths) = choice {
        c.selected = paths;
        if c.selected.is_empty() {
            parent.set(SELECTION, "Вся папка с подпапками")
        } else {
            parent.set(SELECTION, &w.get(11))
        }
    }
    Ok(())
}

const PROFILE_FIELDS: &[(i32, &str, &str)] = &[
    (ACODEC, "checkAudioCodec", "comboAudioCodec"),
    (CHANNELS, "checkAudioChannels", "comboAudioChannels"),
    (ABIT, "checkAudioBitrate", "textAudioBitrate"),
    (RATE, "checkAudioSampleRate", "textAudioSampleRate"),
    (NORM, "checkAudioNorm", "comboAudioNorm"),
    (VCODEC, "checkVideoCodec", "comboVideoCodec"),
    (RES, "checkVideoResolution", "comboVideoResolution"),
    (VBIT, "checkVideoBitrate", "textVideoBitrate"),
    (FPS, "checkFrameRate", "textFrameRate"),
    (QUALITY, "checkVideoQuality", "textVideoQuality"),
    (ROTATE, "checkVideoRotation", "comboVideoRotation"),
    (CONTAINER, "checkContainer", "comboContainer"),
];
const PROFILE_CHOICES: &[(i32, &str)] = &[
    (GPU, "comboHWAccel"),
    (PRESET, "comboGpuPreset"),
    (TUNE, "comboGpuTune"),
    (RC, "comboGpuRC"),
    (TRACK, "trackChoice"),
];

fn profile_data(parent: &Window, name: &str) -> Value {
    let mut entry = json!({"Name":name,"checkKeepAspect":parent.checked(ASPECT)});
    for &(id, k, v) in PROFILE_FIELDS {
        entry[k] = json!(parent.checked(id));
        entry[v] = json!(parent.get(id + 1));
    }
    for &(id, k) in PROFILE_CHOICES {
        entry[k] = json!(parent.get(id));
    }
    entry
}
fn apply(parent: &Window, entry: &Value) {
    if let Some(b) = entry["checkKeepAspect"].as_bool() {
        parent.mark(ASPECT, b)
    }
    for &(id, k, v) in PROFILE_FIELDS {
        if let Some(b) = entry[k].as_bool() {
            parent.mark(id, b)
        }
        if let Some(text) = entry[v].as_str() {
            if v.starts_with("combo") {
                parent.choose(id + 1, text)
            } else {
                parent.set(id + 1, text)
            }
        }
    }
    for &(id, k) in PROFILE_CHOICES {
        if let Some(text) = entry[k].as_str() {
            if id == GPU && !GPU_NAMES.contains(&text) {
                continue;
            }
            if id == PRESET {
                parent.items(id, if parent.index(GPU) == 2 { QSV } else { PRESETS }, text)
            } else {
                parent.choose(id, text)
            }
        }
    }
    sync(parent, 0)
}
pub fn profiles(parent: &Window) -> Result<()> {
    let store = state::local().join("profiles.json");
    let mut list: Vec<Value> = if store.is_file() {
        serde_json::from_str(fs::read_to_string(&store)?.trim_start_matches('\u{feff}'))?
    } else {
        vec![]
    };
    let w = Window::new(parent.h, "Набор параметров кодирования", 420, 115)?;
    let names: Vec<_> = list.iter().filter_map(|v| v["Name"].as_str()).collect();
    w.combo(
        10,
        &names,
        names.first().copied().unwrap_or(""),
        true,
        14,
        15,
        392,
    );
    w.button(11, "Применить", [14, 62, 185, 34]);
    w.button(12, "Сохранить как…", [220, 62, 186, 34]);
    w.modal(parent, |id| {
        if !matches!(id, 11 | 12) {
            return Ok(false);
        }
        let name = w.get(10);
        let name = name.trim();
        ensure!(!name.is_empty(), "Введите имя набора");
        let existing = list.iter().position(|v| {
            v["Name"]
                .as_str()
                .is_some_and(|s| s.to_lowercase() == name.to_lowercase())
        });
        if id == 11 {
            apply(
                parent,
                &list[existing.context("Выберите сохранённый набор")?],
            )
        } else {
            let entry = profile_data(parent, name);
            if let Some(i) = existing {
                if !w.alert(
                    TITLE,
                    &format!("Заменить набор «{name}»?"),
                    MB_YESNO | MB_ICONQUESTION,
                ) {
                    return Ok(false);
                }
                list[i] = entry
            } else {
                list.push(entry)
            }
            if store.is_file() {
                state::atomic(&state::append(&store, ".bak"), &fs::read(&store)?)?
            }
            state::atomic(&store, &serde_json::to_vec_pretty(&list)?)?;
        }
        Ok(true)
    })
}

pub fn log(parent: &Window, lines: &[String]) -> Result<()> {
    let w = Window::new(parent.h, "Журнал обработки", 807, 488)?;
    w.child(
        10,
        "EDIT",
        &lines
            .join("\r\n")
            .replace("\r\n", "\n")
            .replace('\n', "\r\n"),
        [10, 10, 787, 421],
        WS_VSCROLL | WS_TABSTOP | (ES_MULTILINE | ES_READONLY | ES_AUTOVSCROLL) as u32,
        REG,
    );
    w.button(11, "Закрыть", [624, 442, 172, 32]);
    w.modal(parent, |id| Ok(id == 11))
}
