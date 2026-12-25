use super::*;
use serde_json::{Value, json};

pub fn environment(w: &Window, c: &Config) -> String {
    let remote = w.checked(REMOTE);
    let asr = w.checked(ASR);
    let mut lines = vec![format!("Каталог приложения: {}\n", c.base.display())];
    lines.push(if c.ff.is_file(){ format!("ffmpeg:  есть — {}",c.ff.display()) }
        else if remote{"ffmpeg:  НЕТ — тонкий клиент: считает служба. Локально недоступны проверка результата и определение длительности.".into()}
        else{"ffmpeg:  НЕТ — конвертация невозможна. Положите ffmpeg.exe рядом с приложением или добавьте в PATH.".into()});
    if remote {
        let endpoint = w.get(ENDPOINT);
        let ep = endpoint.trim();
        lines.push(if ep.is_empty() {
            "Адрес:   НЕ ЗАДАН — заполните поле адреса службы.".into()
        } else if !valid("/v[0-9]+$", ep) {
            format!("Адрес:   {ep} — БЕЗ версии API (/v1). Вероятен HTTP 404 на /capabilities.")
        } else {
            format!("Адрес:   {ep}")
        });
        lines.push(
            if !w.get(KEY).trim().is_empty() || !c.get("remote.api_key_command").is_empty() {
                "Ключ:    задан (значение не показываем)"
            } else {
                "Ключ:    НЕ ЗАДАН — служба откажет на первом запросе."
            }
            .into(),
        );
        if !c.curl.is_file() {
            lines.push("curl:    НЕТ — служба конвертации недоступна.".into())
        }
    }
    if asr {
        lines.push(if c.curl.is_file() {
            format!("curl:    есть — {}", c.curl.display())
        } else {
            "curl:    НЕТ — распознавание речи не работает вовсе.".into()
        });
        let ep = w.get(ASR_ENDPOINT);
        lines.push(if ep.trim().is_empty() {
            "ASR:     адрес НЕ ЗАДАН — заполните поле адреса сервера распознавания.".into()
        } else {
            format!("ASR:     {}", ep.trim())
        });
        lines.push(
            if !w.get(ASR_KEY).trim().is_empty() || !c.get("asr.api_key_command").is_empty() {
                "Ключ ASR: задан (значение не показываем)"
            } else {
                "Ключ ASR: НЕ ЗАДАН — сервер откажет на первом запросе."
            }
            .into(),
        );
    }
    let mut folders = c.clone();
    folders.set("folders.source", w.get(SRC));
    folders.set("folders.destination", w.get(DEST));
    lines.push(format!(
        "\nИсточник:   {}{}",
        w.get(SRC),
        if !w.get(SRC).is_empty() && folders.src().is_dir() {
            ""
        } else {
            "   ← каталога НЕТ"
        }
    ));
    lines.push(format!("Назначение: {}", w.get(DEST)));
    if !w.get(DEST).is_empty() {
        lines.push(state::report(&folders).unwrap_or_else(|e| format!("Хранилище состояния: {e}")))
    }
    lines.join("\n")
}

pub fn paths(parent: &Window, c: &mut Config) -> Result<()> {
    let w = Window::new(parent.h, "Пути к FFmpeg и журналу", 730, 123)?;
    w.label("FFmpeg", 12, 18, 134);
    w.edit(10, &string(&c.ff), 151, 14, 505);
    w.button(14, "…", [661, 13, 55, 25]);
    w.label("Файл журнала", 12, 50, 134);
    w.edit(13, c.get("other.log_file"), 151, 46, 565);
    w.button(16, "Применить", [554, 79, 162, 31]);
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
                c.set("other.log_file", w.get(13));
                return Ok(true);
            }
            _ => (),
        }
        Ok(false)
    })
}

fn format_size(bytes: u64) -> String {
    use windows_sys::Win32::Globalization::GetNumberFormatEx;
    let value = format!("{:.2}", bytes as f64 / 1048576.);
    let mut localized = [0u16; 64];
    let n = unsafe {
        GetNumberFormatEx(
            std::ptr::null(),
            0,
            wide(&value).as_ptr(),
            std::ptr::null(),
            localized.as_mut_ptr(),
            localized.len() as i32,
        )
    };
    if n > 0 {
        String::from_utf16_lossy(&localized[..n as usize - 1])
    } else {
        value
    }
}

pub fn files(parent: &Window, c: &mut Config) -> Result<()> {
    let files = state::inputs(c, true)?;
    ensure!(
        !files.is_empty(),
        "Нет файлов с расширениями из format_files_in"
    );
    let w = Window::new(parent.h, BATCH_TITLE, 700, 452)?;
    w.child(
        BATCH_LIST,
        "LISTBOX",
        "",
        [12, 12, 676, 244],
        WS_TABSTOP
            | WS_VSCROLL
            | WS_HSCROLL
            | (LBS_MULTIPLESEL
                | LBS_NOTIFY
                | LBS_NOINTEGRALHEIGHT
                | LBS_OWNERDRAWFIXED
                | LBS_HASSTRINGS) as u32,
        REG,
    );
    let mut sizes = vec![];
    let mut width = 0;
    let mut ordinary = c.clone();
    ordinary.set("asr.enabled", "no");
    let normal: std::collections::HashSet<_> =
        state::inputs(&ordinary, true)?.into_iter().collect();
    for (i, p) in files.iter().enumerate() {
        let name = string(p.strip_prefix(c.src())?);
        width = width.max(name.chars().count() * 10);
        w.send(BATCH_LIST, LB_ADDSTRING, 0, wide(&name).as_ptr() as _);
        let on = if c.selected.is_empty() {
            normal.contains(p)
        } else {
            c.selected.contains(p)
        };
        w.send(BATCH_LIST, LB_SETSEL, on as usize, i as _);
        sizes.push(state::size(p))
    }
    w.send(BATCH_LIST, LB_SETHORIZONTALEXTENT, width, 0);
    w.caption(11, "", [12, 267, 660, 22], REG);
    w.child(
        12,
        "EDIT",
        "Выберите строку, чтобы увидеть номера и языки аудиодорожек.",
        [12, 292, 676, 92],
        WS_VSCROLL | WS_TABSTOP | (ES_READONLY | ES_MULTILINE | ES_AUTOVSCROLL) as u32,
        REG,
    );
    w.push(BATCH_CLEAR, "Снять отметки", [12, 404, 138, 30], REG);
    w.push(BATCH_ALL, "Вся папка", [160, 404, 145, 30], REG);
    w.push(BATCH_ACCEPT, "Только отмеченные", [500, 404, 188, 30], REG);
    let selected = || -> Vec<usize> {
        let mut ids = vec![0i32; files.len()];
        let n = w.send(BATCH_LIST, LB_GETSELITEMS, ids.len(), ids.as_mut_ptr() as _);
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
                "Выбрано {} из {}    •    {} МиБ",
                chosen.len(),
                files.len(),
                format_size(chosen.iter().map(|&i| sizes[i]).sum())
            ),
        );
    };
    update();
    let mut choice = None;
    let (tx, rx) = mpsc::channel::<(u64, Result<Info>)>();
    let mut generation = 0u64;
    let mut stop = Arc::new(AtomicBool::new(false));
    unsafe {
        SetTimer(w.h, 1, 80, None);
    }
    w.modal(parent, |id| {
        match id {
            BATCH_LIST => {
                update();
                if let Some(p) = files.get(w.send(BATCH_LIST, LB_GETCARETINDEX, 0, 0) as usize) {
                    stop.store(true, Ordering::Release);
                    stop = Arc::new(AtomicBool::new(false));
                    generation += 1;
                    let (id, tx, c, p, cancel) =
                        (generation, tx.clone(), c.clone(), p.clone(), stop.clone());
                    w.set(12, "Проверка дорожек…");
                    thread::spawn(move || {
                        let _ = tx.send((id, Info::probe(&c, &p, &cancel)));
                    });
                }
            }
            0 => {
                for (id, result) in rx.try_iter() {
                    if id != generation {
                        continue;
                    }
                    let tracks = match result {
                        Ok(info) => info.tracks,
                        Err(err) => {
                            w.set(12, &err.to_string());
                            continue;
                        }
                    };
                    let mut lines = vec![format!(
                        "Звук видео: {}    •    ASR: №{}",
                        parent.get(TRACK),
                        parent.get(ASR_TRACK)
                    )];
                    for (i, t) in tracks.iter().enumerate() {
                        lines.push(format!("№{}   {t}", i + 1))
                    }
                    w.set(12, &lines.join("\r\n"))
                }
            }
            BATCH_CLEAR => {
                w.send(BATCH_LIST, LB_SETSEL, 0, -1);
                update()
            }
            BATCH_ALL => {
                choice = Some(vec![]);
                return Ok(true);
            }
            BATCH_ACCEPT => {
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
    stop.store(true, Ordering::Release);
    unsafe {
        KillTimer(w.h, 1);
    }
    if let Some(paths) = choice {
        c.selected = paths;
        if c.selected.is_empty() {
            parent.set(SELECTION, SOURCE_CAPTION)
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
    let w = Window::new(parent.h, PROFILE_TITLE, 400, 105)?;
    let names: Vec<_> = list.iter().filter_map(|v| v["Name"].as_str()).collect();
    w.combo(10, &names, "", true, 12, 14, 376);
    w.push(12, "Сохранить как…", [211, 58, 177, 32], REG);
    w.push(11, "Применить", [12, 58, 175, 32], REG);
    w.modal(parent, |id| {
        if !matches!(id, 11 | 12) {
            return Ok(false);
        }
        let name = w.get(10);
        let name = name.trim();
        if name.is_empty() {
            return Ok(true);
        }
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
                    "Наборы",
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
