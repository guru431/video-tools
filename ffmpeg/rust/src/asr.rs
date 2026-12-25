use crate::{
    config::{clock, valid},
    http::Client,
    media::{self, Info, args, pair, string},
    run::Work,
    state::{Stage, append, size},
};
use anyhow::{Context, Result, bail, ensure};
use serde_json::Value;
use std::{
    collections::HashSet,
    env, fs,
    io::Write,
    path::{Path, PathBuf},
};

fn date() -> String {
    env::var("FFCONV_ASR_NOW").unwrap_or_else(|_| crate::timestamp()[..16].to_owned())
}
fn clean(v: &Value) -> String {
    v.as_str()
        .unwrap_or("")
        .replace('\0', "")
        .replace(['\t', '\r', '\n'], " ")
        .trim_matches(' ')
        .into()
}
fn numeric(v: &Value) -> Option<f64> {
    v.as_f64().or_else(|| v.as_str()?.parse().ok())
}
fn integer(v: &Value) -> Option<u64> {
    let raw = v.to_string();
    let n = raw.trim_matches('"').split('.').next()?;
    if n.len() > 15 || !n.bytes().all(|b| b.is_ascii_digit()) {
        None
    } else {
        n.parse().ok()
    }
}

fn decode(text: &str) -> Result<Value> {
    let s = text.trim_start_matches('\u{feff}');
    if let Ok(value) = serde_json::from_str(s) {
        return Ok(value);
    }
    // Preserve paired surrogate escapes and repair isolated UTF-16 halves from legacy servers.
    let mut fixed = String::new();
    let mut rest = s;
    while let Some((before, after)) = rest.split_once('\\') {
        fixed.push_str(before);
        let code = |s: &str| u16::from_str_radix(s.strip_prefix('u')?.get(..4)?, 16).ok();
        if let Some(first @ 0xd800..=0xdfff) = code(after) {
            if first <= 0xdbff
                && matches!(
                    after[5..].strip_prefix('\\').and_then(code),
                    Some(0xdc00..=0xdfff)
                )
            {
                fixed.push('\\');
                fixed.push_str(&after[..11]);
                rest = &after[11..]
            } else {
                fixed.push('\u{fffd}');
                rest = &after[5..]
            }
        } else {
            fixed.push('\\');
            let Some(ch) = after.chars().next() else {
                bail!("Незавершённый JSON")
            };
            fixed.push(ch);
            rest = &after[ch.len_utf8()..]
        }
    }
    fixed.push_str(rest);
    Ok(serde_json::from_str(&fixed)?)
}

pub fn transcript(source: &str, date: &str, data: &Value) -> Result<String> {
    let mut chunks = vec![];
    if let Some(items) = data["chunks"].as_array().filter(|v| !v.is_empty()) {
        for item in items {
            let offset = item["offset_seconds"]
                .as_u64()
                .or_else(|| item["offset_seconds"].as_str()?.parse().ok())
                .context("Неверное смещение ASR")?;
            chunks.push((offset, &item["response"]))
        }
    } else {
        chunks.push((0, data))
    }
    let n = chunks.len();
    let mut bad = vec![];
    let mut warnings = vec![];
    let mut speakers = vec![];
    let mut lines: Vec<String> = vec![];
    let mut low = 0;
    let mut first = vec![];
    let mut off = false;
    let mut ver = "?";
    let total = |k: &str| {
        chunks
            .iter()
            .try_fold(0., |acc, (_, r)| Some(acc + numeric(&r[k])?))
            .map_or("?".into(), |s| clock(s as u64))
    };
    for (i, (offset, r)) in chunks.iter().enumerate() {
        let tag = if n > 1 {
            format!("ч.{}: ", i + 1)
        } else {
            String::new()
        };
        if ver == "?"
            && let Some(s) = r["asr_ver"].as_str().filter(|s| !s.is_empty())
        {
            ver = s
        }
        if let Some(stages) = r["stages"].as_object() {
            for (name, stage) in stages {
                let status = stage["status"].as_str().unwrap_or("?");
                if name == "diarize" && status == "not_requested" {
                    off = true
                } else if status != "ok" {
                    bad.push(format!("{tag}{name}={status}"))
                }
            }
        }
        if let Some(items) = r["warnings"].as_array() {
            for item in items.iter().filter(|v| !v.is_null()) {
                warnings.push(format!("# Предупреждение: {tag}{}", clean(item)))
            }
        }
        let mut seen = HashSet::new();
        let mut current = "";
        let mut since = 0.;
        for segment in r["segments"].as_array().context("Нет массива segments")? {
            let text = clean(&segment["text"]);
            if text.is_empty() {
                continue;
            }
            let speaker = segment["speaker"]
                .as_str()
                .filter(|s| !s.is_empty())
                .unwrap_or("SPEAKER_?");
            if speaker != "SPEAKER_?" {
                seen.insert(speaker);
            }
            let start = (*offset as f64) + numeric(&segment["start"]).unwrap_or(0.);
            if numeric(&segment["confidence"]).is_some_and(|v| v < 0.6) {
                low += 1;
                if first.len() < 3 {
                    first.push(clock(start as u64))
                }
            }
            if current == speaker && speaker != "SPEAKER_?" && start - since < 60. {
                lines.last_mut().unwrap().push_str(&format!(" {text}"));
            } else {
                lines.push(format!("[{}] {speaker}: {text}", clock(start as u64)));
                current = speaker;
                since = start
            }
        }
        speakers.push(seen.len().to_string());
    }
    let mut header = vec![
        format!("# Расшифровка: {source}"),
        format!("# Дата: {date}"),
        format!("# Модель: {ver}"),
        format!(
            "# Длительность записи: {}, обработка: {}",
            total("audio_seconds"),
            total("processing_seconds")
        ),
    ];
    if n == 1 {
        header.push(format!("# Говорящих: {}", speakers[0]))
    } else {
        header.push(format!("# Говорящих по частям: {}", speakers.join(", ")));
        header.push(format!(
            "# Частей: {n} по ≈{} — метки говорящих в разных частях независимы",
            clock(chunks[1].0)
        ))
    }
    let tail = if low > 0 {
        format!("; первые: {}", first.join(", "))
    } else {
        String::new()
    };
    header.push(format!(
        "# Сомнительных сегментов (confidence < 0.6): {low}{tail}"
    ));
    if off {
        header.push("# Разметка говорящих отключена".into())
    }
    if !bad.is_empty() {
        header.push(format!("# Этапы с ошибкой: {}", bad.join(", ")))
    }
    header.extend(warnings);
    header.push(String::new());
    header.extend(lines);
    Ok(header.join("\n") + "\n")
}
pub fn restore(path: &Path) -> Result<PathBuf> {
    let path = std::path::absolute(path)?;
    let name = path.file_name().context("Укажите файл")?.to_string_lossy();
    ensure!(
        name.to_lowercase().ends_with(".asr.json"),
        "Ожидается файл .asr.json"
    );
    let stem = &name[..name.len() - 9];
    let target = path.with_file_name(format!("{stem}.txt"));
    ensure!(
        !target.exists(),
        "Файл уже существует: {}",
        target.display()
    );
    let text = transcript(stem, &date(), &decode(&fs::read_to_string(&path)?)?)?;
    let mut tmp = tempfile::NamedTempFile::new_in(path.parent().unwrap())?;
    tmp.write_all(text.as_bytes())?;
    tmp.persist_noclobber(&target)?;
    Ok(target)
}

pub fn window(v: &Value) -> Option<u64> {
    let timeout = integer(&v["job_timeout_sec"])?;
    let cpu = v["device"]
        .as_str()
        .unwrap_or("")
        .eq_ignore_ascii_case("cpu");
    let seconds = integer(&v["max_seconds"])?.min(timeout * 10 / if cpu { 6 } else { 1 });
    (seconds >= 2).then_some(seconds)
}
pub fn plan(duration: u64, window: u64) -> Vec<(u64, u64)> {
    if duration <= window {
        return vec![(0, duration)];
    }
    let n = duration.div_ceil(window / 2);
    let length = duration.div_ceil(n);
    (0..n)
        .map(|i| i * length)
        .take_while(|&s| s < duration)
        .map(|s| (s, length.min(duration - s)))
        .collect()
}
pub struct Asr {
    client: Client,
    window: u64,
    bytes: u64,
    timeout: u64,
    tries: u64,
    wait: u64,
    track: usize,
}
impl Asr {
    pub fn connect(w: &Work) -> Result<Self> {
        let c = &w.c;
        let endpoints: Vec<_> = c
            .get("asr.endpoint")
            .split_whitespace()
            .map(|s| s.trim_end_matches('/'))
            .collect();
        ensure!(
            !endpoints.is_empty() && endpoints.iter().all(|s| valid(r"^https?://\S+$", s)),
            "Укажите адрес сервера распознавания (http или https)"
        );
        let language = c.get("asr.language");
        ensure!(
            valid("^[A-Za-z0-9_-]{1,32}$", language),
            "Укажите язык записи"
        );
        ensure!(
            matches!(c.get("asr.diarize"), "yes" | "no"),
            "diarize — yes или no"
        );
        let num = c.get("asr.num_speakers");
        ensure!(
            num.is_empty() || valid("^0*([1-9]|[1-4][0-9]|50)$", num),
            "Число говорящих — 1–50 или пусто"
        );
        let track = c.get("asr.audio_track").parse()?;
        let setting = |key: &str, default: u64| -> Result<u64> {
            let s = env::var(key).unwrap_or_default();
            if s.is_empty() {
                return Ok(default);
            }
            ensure!(valid("^[0-9]{1,6}$", &s), "Проверьте {key}");
            Ok(s.parse()?)
        };
        let tries = setting("ASR_RETRIES", 5)?;
        let wait = setting("ASR_RETRY_WAIT", 60)?;
        let mut client = Client::new(w, "asr")?;
        let mut failures = vec![];
        for endpoint in endpoints {
            if endpoint.starts_with("http://") {
                w.log("Открытый HTTP: ключ и звук передаются без шифрования.");
            }
            client.base = endpoint.into();
            let r = client.request(&w.stop, "/speech/limits", &[], None, 15)?;
            ensure!(
                r.rc != 90,
                "Сертификат не соответствует pinned_pubkey (curl 90)"
            );
            ensure!(
                !matches!(r.code, 401 | 403),
                "Сервер ASR отклонил ключ ({})",
                r.status()
            );
            if let Ok(v) = r.json()
                && let Some(window) = window(&v)
            {
                if let Some(langs) = v["languages"].as_array() {
                    ensure!(
                        langs.is_empty() || langs.iter().any(|l| l == language),
                        "Сервер ASR не поддерживает {language}"
                    )
                }
                w.log(&format!(
                    "Распознавание — {}, {}, до {window} с",
                    v["asr_ver"], v["device"]
                ));
                if c.on("asr.diarize")
                    && v["diarization"]
                        .to_string()
                        .trim_matches('"')
                        .eq_ignore_ascii_case("false")
                {
                    w.log("Сервер не поддерживает разметку говорящих")
                }
                return Ok(Self {
                    client,
                    window,
                    bytes: integer(&v["max_bytes"]).unwrap_or(0),
                    timeout: integer(&v["job_timeout_sec"]).unwrap(),
                    track,
                    tries,
                    wait,
                });
            }
            failures.push(r.status());
        }
        bail!(
            "Нет доступных серверов ASR с корректным /speech/limits ({})",
            failures.join(", ")
        )
    }
    fn recognize(&self, w: &Work, bytes: u64) -> Result<String> {
        let c = &w.c;
        let mut a = args(&[
            "-F",
            "file=@part.flac;type=audio/flac",
            "--form-string",
            "model=whisperx",
            "--form-string",
            &format!("language={}", c.get("asr.language")),
            "--form-string",
            &format!("diarize={}", c.on("asr.diarize")),
        ]);
        let num = c.get("asr.num_speakers");
        if !num.is_empty() {
            pair(&mut a, "--form-string", &format!("num_speakers={num}"))
        }
        let timeout = self.timeout + 300 + bytes.div_ceil(125000);
        if c.dry() {
            w.command(format!(
                "POST /speech/transcriptions {} (таймаут {timeout} с)",
                a.join(" ")
            ));
            return Ok(String::new());
        }
        for i in 0..=self.tries {
            let r = self
                .client
                .request(&w.stop, "/speech/transcriptions", &a, None, timeout)?;
            if r.ok() {
                ensure!(
                    decode(&r.body)?["segments"].is_array(),
                    "В ответе ASR нет массива segments"
                );
                return Ok(r.body);
            }
            if r.rc == 0 && r.code == 503 && i < self.tries {
                w.log(&format!("Очередь ASR занята. Повтор через {} с", self.wait));
                w.sleep(self.wait)?;
                continue;
            }
            w.fatal
                .set(r.rc != 26 && (r.rc != 0 || !matches!(r.code, 400 | 413 | 422)));
            let reason = match (r.rc, r.code) {
                (90, _) => "Сертификат не совпал с закреплённым ключом",
                (28, _) | (_, 504) => "Истекло время ожидания. Задача ещё может выполняться",
                (_, 401 | 403) => "Ключ не принят",
                (_, 503) => "Очередь заполнена",
                _ => "Ошибка распознавания",
            };
            bail!("{reason} ({})", r.status())
        }
        unreachable!()
    }
    pub fn file(&self, w: &Work, input: &Path, stem: &Path) -> Result<Option<Vec<PathBuf>>> {
        let txt = append(stem, ".txt");
        let json = append(stem, ".asr.json");
        w.guard.check(&txt)?;
        w.guard.check(&json)?;
        if !w.c.overwrite() {
            if txt.is_file() && json.is_file() {
                return Ok(None);
            }
            ensure!(
                !txt.exists() && !json.exists(),
                "Неполная пара ASR. Для восстановления TXT используйте --asr-restore"
            )
        }
        let info = Info::probe(&w.c, input, &w.stop)?;
        ensure!(
            info.tracks.len() >= self.track,
            "Нет звуковой дорожки №{}",
            self.track
        );
        ensure!(info.duration > 0., "Неизвестна длительность");
        let parts = plan(info.duration as u64 + 1, self.window);
        let n = parts.len();
        let flac = self.client.dir.path().join("part.flac");
        let mut responses = vec![];
        for (i, &(start, len)) in parts.iter().enumerate() {
            w.check()?;
            let mut a = args(&["-v", "error"]);
            if n > 1 {
                pair(&mut a, "-ss", &start.to_string());
                if i + 1 < n {
                    pair(&mut a, "-t", &len.to_string())
                }
            }
            a.extend(args(&[
                "-i",
                &string(input),
                "-map",
                &format!("0:a:{}", self.track - 1),
                "-vn",
                "-ac",
                "1",
                "-ar",
                "16000",
                "-c:a",
                "flac",
                &string(&flac),
            ]));
            media::ffmpeg(w, &a, 0.)?;
            let bytes = if w.c.dry() { len * 32000 } else { size(&flac) };
            ensure!(
                bytes > 0 && (w.c.dry() || self.bytes == 0 || bytes <= self.bytes),
                "Проверьте размер звука — {bytes} байт, предел {}",
                self.bytes
            );
            w.progress(
                &format!("Распознавание, часть {}/{n}", i + 1),
                (i * 100 / n) as u32,
            );
            let r = self.recognize(w, bytes);
            if !w.c.dry() {
                fs::remove_file(&flac)?
            }
            let raw = r?;
            responses.push(if n == 1 {
                raw
            } else {
                format!(r#"{{"offset_seconds":{start},"response":{raw}}}"#)
            });
        }
        if !w.c.dry() {
            let raw = if n == 1 {
                responses.remove(0)
            } else {
                format!("{{\"chunks\":[{}]}}\n", responses.join(","))
            };
            let text = transcript(
                &input.file_name().unwrap().to_string_lossy(),
                &date(),
                &decode(&raw)?,
            )?;
            let mut stage = Stage::new(stem.parent().unwrap(), false)?;
            fs::write(stage.add(&json, w.c.overwrite()), raw)?;
            fs::write(stage.add(&txt, w.c.overwrite()), text)?;
            stage.commit(w, || Ok(()))?;
        }
        Ok(Some(vec![txt, json]))
    }
}
