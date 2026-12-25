use crate::{
    config::{Config, valid},
    http::{Client, Response},
    media::{self, Clip, Subtitle, args},
    run::Work,
    state::{atomic, size},
};
use anyhow::{Context, Result, bail, ensure};
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::{
    collections::BTreeMap,
    env,
    fs::{self, File},
    io::{Read, Write},
    path::{Path, PathBuf},
    sync::atomic::AtomicBool,
    time::{Instant, UNIX_EPOCH},
};

fn family(c: &Config) -> Result<&'static str> {
    Ok(match c.flag("video.codec") {
        Some("libx264" | "h264_nvenc" | "h264_qsv") => "h264",
        Some("libx265" | "hevc_nvenc" | "hevc_qsv") => "hevc",
        Some("libsvtav1" | "av1_nvenc" | "av1_qsv") => "av1",
        _ => bail!("Для службы включите видеокодек H.264, HEVC или AV1"),
    })
}
fn id(s: &str) -> bool {
    !s.is_empty()
        && s.bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
}
fn number(v: &str) -> Result<String> {
    ensure!(valid("^[0-9]+$", v), "Ожидается целое число");
    Ok(v.parse::<u64>()?.to_string())
}
fn quote(s: &str) -> String {
    // The script clients encode every control character as a lowercase Unicode escape.
    let mut out = String::from("\"");
    for ch in s.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\0'..='\x1f' => out.push_str(&format!("\\u{:04x}", ch as u32)),
            _ => out.push(ch),
        }
    }
    out.push('"');
    out
}

// Field order is part of the v22 SH/PS1 client contract.
pub fn job(c: &Config, upload: &str, clip: Clip, sub: &str, dry: bool) -> Result<String> {
    let mut fields = Vec::new();
    let op = if clip.start > 0 || clip.length.is_some() {
        if let Some(len) = clip.length {
            fields.push(format!(r#""end":{}"#, clip.start + len))
        }
        fields.push(format!(r#""start":{},"reencode":true"#, clip.start));
        "cut"
    } else {
        "transcode"
    };
    fields.push(format!(r#""codec":"{}""#, family(c)?));
    if let Some(q) = c.flag("video.quality") {
        fields.push(format!(r#""quality":{}"#, number(q)?))
    } else if let Some(b) = c.flag("video.bitrate") {
        fields.push(format!(
            r#""bitrate":{},"bitrate_cap_source":true"#,
            b.parse::<u32>()? as u64 * 1000
        ))
    }
    if let Some(r) = c.flag("video.resolution") {
        fields.push(format!(r#""resolution":{}"#, quote(r)))
    }
    fields.push(format!(r#""keep_aspect":{}"#, c.keep()));
    if let Some(f) = c.flag("video.framerate") {
        fields.push(format!(
            r#""fps":{}"#,
            number(f).context("Службе нужно целое число кадров/с")?
        ))
    }
    if let Some(r @ ("1" | "2")) = c.flag("video.rotation") {
        fields.push(format!(r#""rotate":{r}"#))
    }
    if let Some(v) = c.flag("speed.playback_speed")
        && v != "1.0"
    {
        let clean = v.trim_start_matches('0');
        fields.push(format!(
            r#""speed":{}{clean}"#,
            if clean.starts_with('.') { "0" } else { "" }
        ))
    }
    if !sub.is_empty()
        && let Some(s) = c.flag("video.subtitles")
    {
        fields.push(format!(r#""subtitles":{}"#, quote(s)));
        let style = c.get("other.subtitles_style");
        if !style.is_empty() {
            fields.push(format!(r#""subtitle_style":{}"#, quote(style)))
        }
    }
    fields.push(format!(
        r#""container":{},"threads":{}"#,
        quote(c.container()),
        number(c.threads())?
    ));
    for k in ["preset", "tune", "rc"] {
        if let Some(v) = c.flag(&format!("gpu.{k}")) {
            fields.push(format!(r#""{k}":{}"#, quote(v)))
        }
    }
    let mut audio = vec![format!(
        r#""codec":{}"#,
        quote(c.flag("audio.codec").unwrap_or("copy"))
    )];
    if c.flag("audio.codec").is_some() {
        for (k, name) in [
            ("audio.bitrate", "bitrate"),
            ("audio.channels", "channels"),
            ("audio.sampling_rate", "rate"),
        ] {
            if let Some(v) = c.flag(k) {
                audio.push(format!(r#""{name}":{}"#, number(v)?))
            }
        }
        if let Some(n) = c.flag("audio.normalize")
            && n != "none"
        {
            audio.push(format!(r#""normalize":{}"#, quote(n)))
        }
    }
    fields.push(format!(r#""audio":{{{}}}"#, audio.join(",")));
    if !sub.is_empty() {
        fields.push(format!(r#""subtitle_upload_id":{}"#, quote(sub)))
    }
    let body = format!(
        r#"{{"upload_id":{},"op":"{op}","params":{{{}}},"prefer":{},"wait_timeout":{}{}{}}}"#,
        quote(upload),
        fields.join(","),
        quote(c.get("remote.prefer")),
        number(c.get("remote.wait_timeout"))?,
        if c.overwrite() {
            r#","no_reuse":true"#
        } else {
            ""
        },
        if dry { r#","dry_run":true"# } else { "" }
    );
    serde_json::from_str::<Value>(&body)?;
    Ok(body)
}

pub struct Upload {
    source: PathBuf,
    sidecar: Option<PathBuf>,
    data: BTreeMap<String, String>,
    ready: bool,
    pub duration: f64,
    subtitle: String,
}
impl Upload {
    pub fn new(c: &Config, p: &Path, path: &Path, sig: &str) -> Result<Self> {
        let mut data = BTreeMap::new();
        let mut sidecar = None;
        if c.remote() && !c.dry() {
            let endpoint = c.get("remote.endpoint").trim_end_matches('/');
            let time = p
                .metadata()?
                .modified()?
                .duration_since(UNIX_EPOCH)
                .unwrap_or_default()
                .as_secs_f64()
                .round_ties_even() as u64;
            let size = size(p).to_string();
            let mtime = time.to_string();
            if path.is_file() {
                data = match fs::read_to_string(path) {
                    Ok(s) => s,
                    Err(e) if e.kind() == std::io::ErrorKind::InvalidData => String::new(),
                    Err(e) => return Err(e.into()),
                }
                .trim_start_matches('\u{feff}')
                .lines()
                .filter_map(|s| s.split_once('=').map(|(k, v)| (k.to_owned(), v.to_owned())))
                .collect();
                if data.get("endpoint").map(String::as_str) != Some(endpoint)
                    || data.get("size") != Some(&size)
                    || data.get("mtime").is_some_and(|t| t != &mtime)
                    || !data.get("upload_id").is_some_and(|s| id(s))
                {
                    data.clear()
                }
            }
            let signature = sig.to_owned();
            if data.get("sig") != Some(&signature) {
                data.retain(|k, _| !k.starts_with("job."))
            }
            data.insert("sig".into(), signature);
            data.insert("size".into(), size);
            data.insert("endpoint".into(), endpoint.into());
            data.insert("mtime".into(), mtime);
            sidecar = Some(path.into());
        }
        Ok(Self {
            source: p.into(),
            sidecar,
            data,
            ready: false,
            duration: 0.,
            subtitle: String::new(),
        })
    }
    fn save(&self) -> Result<()> {
        if let Some(path) = &self.sidecar {
            let text = self
                .data
                .iter()
                .map(|(k, v)| format!("{k}={v}\n"))
                .collect::<String>();
            atomic(path, text.as_bytes())?
        }
        Ok(())
    }
    fn get(&self, key: &str) -> &str {
        self.data.get(key).map_or("", String::as_str)
    }
    fn set(&mut self, k: &str, v: &str) -> Result<()> {
        self.data.insert(k.into(), v.into());
        self.save()
    }
}
fn env_number(key: &str, default: u64, min: u64) -> u64 {
    env::var(key)
        .ok()
        .filter(|s| s.bytes().all(|b| b.is_ascii_digit()))
        .and_then(|s| s.parse::<u64>().ok())
        .filter(|&n| (min..=i32::MAX as u64).contains(&n))
        .unwrap_or(default)
}
pub struct Remote {
    client: Client,
    chunk: u64,
    wait: u64,
    stall: u64,
}
impl Remote {
    pub fn connect(w: &Work) -> Result<Self> {
        let c = &w.c;
        let endpoint = c.get("remote.endpoint").trim_end_matches('/');
        ensure!(
            valid(r"^https?://\S+$", endpoint),
            "Задайте [remote] endpoint (http или https)"
        );
        if !valid(r"/v[0-9]+$", endpoint) {
            w.log("В адресе нет версии API (/v1). Возможна ошибка 404")
        }
        ensure!(
            matches!(c.get("remote.on_failure"), "abort" | "local"),
            "on_failure — abort или local"
        );
        ensure!(
            matches!(c.get("remote.prefer"), "auto" | "cpu" | "gpu"),
            "prefer — auto, cpu или gpu"
        );
        let wait = c
            .get("remote.wait_timeout")
            .parse::<u32>()
            .context("Проверьте wait_timeout")? as u64;
        let stall = c
            .get("remote.stall_timeout")
            .parse::<u32>()
            .context("Проверьте stall_timeout")? as u64;
        job(
            c,
            "",
            Clip {
                start: 0,
                length: None,
            },
            "",
            false,
        )?;
        let mut client = Client::new(w, "remote")?;
        client.base = endpoint.into();
        let caps = client
            .request(&w.stop, "/capabilities", &[], None, 60)?
            .json()
            .context("/capabilities")?;
        ensure!(caps.is_object(), "Неверный ответ /capabilities");
        let family = family(c)?;
        if let Some(enc) = caps.get("encoders") {
            let mut list = vec![];
            if let Some(map) = enc.as_object() {
                for v in map.values() {
                    if let Some(a) = v.as_array() {
                        list.extend(a)
                    }
                }
            } else if let Some(a) = enc.as_array() {
                list.extend(a)
            }
            let token = match family {
                "h264" => "x264",
                "hevc" => "x265",
                _ => "av1",
            };
            ensure!(
                list.iter()
                    .any(|e: &&Value| e.as_str().is_some_and(|n| n == family
                        || n.starts_with(&format!("{family}_"))
                        || n.contains(token))),
                "Служба не объявила энкодер {family}"
            );
        }
        if let Some(limit) = caps["limits"]["wait_timeout_max_s"].as_u64() {
            ensure!(
                limit == 0 || wait <= limit,
                "wait_timeout превышает предел {limit} с"
            )
        }
        if let Some(containers) = caps["ops"]["transcode"]["values"]["container"].as_array() {
            ensure!(
                containers.is_empty() || containers.iter().any(|v| v == c.container()),
                "Служба не поддерживает контейнер {}",
                c.container()
            )
        }
        if let Some(v) = caps.get("args_version")
            && v.to_string().trim_matches('"')
                != env::var("REMOTE_KNOWN_ARGS_VERSION").unwrap_or_else(|_| "2".into())
        {
            w.log(&format!(
                "Служба объявила args_version={v}, проверьте совместимость"
            ))
        }
        if matches!(c.flag("video.rotation"), Some("0" | "3")) {
            w.log("Служба поддерживает поворот 1 и 2. Отражение не применяется")
        }
        if c.flag("gpu.hw_accel") == Some("intel") {
            w.log("На сервере нет Intel QSV, служба может выбрать CPU")
        }
        if !c.ff.is_file() {
            w.log("Без локального FFmpeg длительность запрашивается у службы, проверка ограничена размером файла")
        }
        let chunk = caps["limits"]["chunk_size"]
            .as_u64()
            .or_else(|| caps["chunk_size"].as_u64())
            .filter(|&n| n > 0)
            .unwrap_or(33554432);
        Ok(Self {
            client,
            chunk,
            wait,
            stall: if stall == 0 { 900 } else { stall },
        })
    }
    fn request(&self, w: &Work, path: &str, a: &[String], dest: Option<&Path>) -> Result<Response> {
        let tries = env_number("REMOTE_HTTP_RETRIES", 4, 1);
        let mut wait = env_number("REMOTE_RETRY_SECONDS", 3, 0).min(60);
        for n in 1..=tries {
            let r = self.client.request(&w.stop, path, a, dest, 60)?;
            if !r.retry() || n == tries || path == "/jobs" && (r.code == 0 || r.rc != 0) {
                return Ok(r);
            }
            w.log(&format!("{} — повтор через {wait} с", r.status()));
            w.sleep(wait)?;
            wait = (wait * 2).min(60)
        }
        unreachable!()
    }
    fn post(&self, w: &Work, path: &str, body: &str) -> Result<Value> {
        let mut a = args(&["-X", "POST"]);
        if !body.is_empty() {
            a.extend(args(&[
                "-H",
                "Content-Type: application/json",
                "--data-binary",
                body,
            ]))
        }
        self.request(w, path, &a, None)?
            .json()
            .with_context(|| format!("POST {path}"))
    }
    pub fn send(&self, w: &Work, path: &Path, u: &mut Upload) -> Result<()> {
        if u.ready {
            return Ok(());
        }
        let total = size(path);
        ensure!(total > 0, "Файл пуст");
        let mut uid = u.get("upload_id").to_owned();
        let mut offset = 0;
        let mut chunk = self.chunk;
        if id(&uid) {
            let status = self.request(w, &format!("/uploads/{uid}"), &[], None)?;
            if let Some(received) = status
                .json()
                .ok()
                .and_then(|v| v["received"].as_u64())
                .filter(|&n| n <= total)
            {
                offset = received
            } else {
                uid.clear()
            }
        }
        if uid.is_empty() {
            let v = self.post(w, "/uploads", "")?;
            uid = v["upload_id"].as_str().unwrap_or("").into();
            ensure!(id(&uid), "Служба не вернула корректный upload_id");
            chunk = v["chunk_size"].as_u64().filter(|&n| n > 0).unwrap_or(chunk);
            u.data.remove("complete");
            u.set("upload_id", &uid)?;
        }
        let endpoint = format!("/uploads/{uid}");
        if offset != total || u.get("complete") != "yes" {
            let mut file = File::open(path)?;
            let mut sha = Sha256::new();
            let mut buf = vec![0; 1024 * 1024];
            let mut pos = 0;
            while pos < total {
                let end = if pos < offset {
                    offset
                } else {
                    pos.saturating_add(chunk).min(total)
                };
                let begin = pos;
                let block = self.client.dir.path().join("block");
                let mut out = if pos >= offset {
                    Some(File::create(&block)?)
                } else {
                    None
                };
                while pos < end {
                    w.check()?;
                    let n = (end - pos).min(buf.len() as u64) as usize;
                    file.read_exact(&mut buf[..n])?;
                    sha.update(&buf[..n]);
                    if let Some(f) = &mut out {
                        f.write_all(&buf[..n])?
                    }
                    pos += n as u64;
                }
                if out.is_some() {
                    drop(out);
                    let mut begin = begin;
                    let mut tries = env_number("REMOTE_UPLOAD_RETRIES", 3, 1);
                    loop {
                        let a = args(&[
                            "-X",
                            "PATCH",
                            "-H",
                            "Content-Type: application/octet-stream",
                            "-H",
                            &format!("Content-Range: bytes {begin}-{}/{total}", end - 1),
                            "--data-binary",
                            "@block",
                        ]);
                        let r = self.client.request(&w.stop, &endpoint, &a, None, 600)?;
                        if r.ok() {
                            break;
                        }
                        ensure!(r.retry() || r.code == 409, "Отправка блока: {}", r.status());
                        let status = self.request(w, &endpoint, &[], None)?;
                        let received = status.json()?["received"]
                            .as_u64()
                            .filter(|n| (begin..=end).contains(n))
                            .context("Некорректное смещение загрузки")?;
                        if received == end {
                            break;
                        }
                        tries -= 1;
                        ensure!(tries > 0, "Отправка блока: {}", r.status());
                        if received > begin {
                            use std::io::{Seek, SeekFrom};
                            file.seek(SeekFrom::Start(received))?;
                            let copied = std::io::copy(
                                &mut (&mut file).take(end - received),
                                &mut File::create(&block)?,
                            )?;
                            ensure!(copied == end - received, "Неполный блок загрузки");
                            begin = received;
                        }
                        w.sleep(env_number("REMOTE_RETRY_SECONDS", 3, 0).min(60))?;
                    }
                    fs::remove_file(block)?;
                }
                w.progress("Отправка", (pos as f64 / total as f64 * 100.) as u32);
            }
            let body = format!(r#"{{"size":{total},"sha256":"{:x}"}}"#, sha.finalize());
            let r = self.client.request(
                &w.stop,
                &format!("{endpoint}/complete"),
                &args(&[
                    "-H",
                    "Content-Type: application/json",
                    "--data-binary",
                    &body,
                ]),
                None,
                1800,
            )?;
            if !r.ok() {
                if !r.retry() && r.code != 409 {
                    if let Some(p) = &u.sidecar {
                        let _ = fs::remove_file(p);
                    }
                    bail!("Подтверждение отправки: {}", r.status())
                }
                let probe =
                    self.client
                        .request(&w.stop, &format!("{endpoint}/probe"), &[], None, 60);
                if r.code == 409
                    && !probe.as_ref().is_ok_and(|p| p.ok())
                    && let Some(p) = &u.sidecar
                {
                    fs::remove_file(p)?;
                }
                let probe = probe?;
                ensure!(probe.ok(), "Подтверждение отправки: {}", r.status());
                u.duration = probe.json()?["duration"].as_f64().unwrap_or_default()
            } else {
                u.duration = r
                    .json()
                    .ok()
                    .and_then(|v| v["duration"].as_f64())
                    .unwrap_or_default()
            }
            u.set("complete", "yes")?;
        }
        if u.duration == 0. {
            let probe =
                self.client
                    .request(&w.stop, &format!("{endpoint}/probe"), &[], None, 60)?;
            u.duration = probe
                .json()
                .ok()
                .and_then(|v| v["duration"].as_f64())
                .unwrap_or_default()
        }
        u.ready = true;
        Ok(())
    }
    fn poll(&self, w: &Work, path: &str) -> Result<()> {
        let mut last = Instant::now();
        let mut prev = String::new();
        let mut limit = self.stall;
        let mut fails = 0;
        let poll = env_number("REMOTE_POLL_SECONDS", 2, 0).min(60);
        loop {
            w.check()?;
            ensure!(
                last.elapsed().as_secs() < limit,
                "Задача не продвигается {limit} с"
            );
            let r = self.client.request(&w.stop, path, &[], None, 60)?;
            if !r.ok() {
                fails += 1;
                ensure!(
                    r.retry() && fails < env_number("REMOTE_POLL_MAX_FAILS", 5, 1),
                    "Ошибка опроса: {}",
                    r.status()
                );
                w.sleep(poll * fails)?;
                continue;
            }
            fails = 0;
            let Ok(v) = r.json() else {
                w.sleep(poll)?;
                continue;
            };
            let state = v["state"].as_str().unwrap_or("");
            let sig = format!("{state}|{}", v["progress"]);
            if prev != sig {
                last = Instant::now();
                prev = sig
            }
            let mut phase = "Кодирование".to_owned();
            limit = self.stall;
            match state {
                "done" => return Ok(()),
                "failed" | "cancelled" => bail!("Служба завершила задачу: {state}"),
                "waiting_gpu" => {
                    limit += self.wait;
                    phase = format!(
                        "Ожидание карты: {} с, не хватает {} МиБ",
                        v["waiting_seconds"], v["missing_mib"]
                    )
                }
                _ => (),
            }
            w.progress(&phase, v["progress"].as_f64().unwrap_or_default() as u32);
            w.sleep(poll)?
        }
    }
    fn receive(&self, w: &Work, jid: &str, tmp: &Path) -> Result<()> {
        let path = format!("/jobs/{jid}");
        if let Err(e) = self.poll(w, &path) {
            let _ = self.client.request(
                &AtomicBool::new(false),
                &path,
                &args(&["-X", "DELETE"]),
                None,
                10,
            );
            return Err(e);
        }
        let outputs = self
            .client
            .request(&w.stop, &format!("{path}/outputs"), &[], None, 60)?
            .json()
            .unwrap_or_default();
        w.progress("Скачивание", 0);
        let r = self.request(w, &format!("{path}/result"), &[], Some(tmp))?;
        ensure!(
            r.ok() && size(tmp) > 0,
            "Ошибка получения результата: {}",
            r.status()
        );
        if outputs["count"] == 1
            && let Some(bytes) = outputs["outputs"][0]["bytes"].as_u64()
        {
            ensure!(
                size(tmp) == bytes,
                "Не совпадает размер скачанного результата"
            )
        } else if w.c.ff.is_file() {
            ensure!(
                media::verify(w, tmp)?,
                "Результат не прошёл проверку FFmpeg"
            )
        }
        Ok(())
    }
    pub fn part(
        &self,
        w: &Work,
        u: &mut Upload,
        clip: Clip,
        index: usize,
        sub: Option<&Subtitle>,
        tmp: &Path,
    ) -> Result<()> {
        if w.c.dry() {
            w.command(format!(
                "POST /jobs {}",
                job(
                    &w.c,
                    "<pending>",
                    clip,
                    if sub.is_some() { "<pending>" } else { "" },
                    true
                )?
            ));
            return Ok(());
        }
        let key = format!("job.{index}");
        let saved = u.get(&key);
        if id(saved)
            && self
                .client
                .request(&w.stop, &format!("/jobs/{saved}"), &[], None, 60)?
                .json()
                .is_ok_and(|v| {
                    !matches!(
                        v["state"].as_str(),
                        None | Some("" | "failed" | "cancelled")
                    )
                })
        {
            w.log("Возобновление сохранённой задачи");
            return self.receive(w, saved, tmp);
        }
        let source = u.source.clone();
        self.send(w, &source, u)?;
        if let Some(s) = sub
            && u.subtitle.is_empty()
        {
            let mut side = Upload {
                source: s.file.clone(),
                sidecar: None,
                data: BTreeMap::new(),
                ready: false,
                duration: 0.,
                subtitle: String::new(),
            };
            self.send(w, &s.file, &mut side)?;
            u.subtitle = side.get("upload_id").into()
        }
        let body = job(&w.c, u.get("upload_id"), clip, &u.subtitle, false)?;
        w.command(format!("POST /jobs {body}"));
        let v = self.post(w, "/jobs", &body)?;
        let jid = v["job_id"].as_str().unwrap_or("");
        ensure!(id(jid), "Служба не вернула корректный job_id");
        if v["reused"] == true {
            w.log("Служба вернула прежний результат")
        }
        u.set(&key, jid)?;
        self.receive(w, jid, tmp)
    }
    pub fn selftest(w: &Work) -> Result<()> {
        ensure!(w.c.on("remote.enabled"), "Включите [remote] enabled = yes");
        let r = Self::connect(w)?;
        let dir = tempfile::tempdir()?;
        let p = dir.path().join("test.mp4");
        media::ffmpeg(
            w,
            &args(&[
                "-f",
                "lavfi",
                "-i",
                "testsrc=size=320x240:rate=25",
                "-f",
                "lavfi",
                "-i",
                "sine=frequency=440",
                "-t",
                "1",
                "-shortest",
                "-pix_fmt",
                "yuv420p",
                &media::string(&p),
            ]),
            1.,
        )?;
        let mut u = Upload::new(&w.c, &p, &dir.path().join("test.upload"), "test")?;
        r.send(w, &p, &mut u)?;
        let clip = Clip {
            start: 0,
            length: None,
        };
        let plan = r.post(w, "/jobs", &job(&w.c, u.get("upload_id"), clip, "", true)?)?;
        w.log(&format!("План службы: {plan}"));
        let target = dir.path().join("result");
        r.part(w, &mut u, clip, 1, None, &target)?;
        ensure!(
            media::verify(w, &target)?,
            "Не удалось декодировать пробный ролик"
        );
        w.log("Самопроверка пройдена");
        Ok(())
    }
}
