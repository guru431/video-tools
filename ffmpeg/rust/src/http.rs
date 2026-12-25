use crate::{
    config::Config,
    process::{command, execute_with_input},
    run::Work,
};
use anyhow::{Result, ensure};
use std::{
    fs,
    path::{Path, PathBuf},
    sync::atomic::AtomicBool,
};
use tempfile::TempDir;

pub struct Client {
    pub base: String,
    pub dir: TempDir,
    bin: PathBuf,
    auth: String,
    pin: String,
}
pub struct Response {
    pub code: u16,
    pub rc: i32,
    pub body: String,
}
impl Response {
    pub fn ok(&self) -> bool {
        self.rc == 0 && self.code == 200
    }
    pub fn status(&self) -> String {
        if self.rc != 0 {
            format!("curl {}", self.rc)
        } else {
            format!("HTTP {}", self.code)
        }
    }
    pub fn retry(&self) -> bool {
        self.rc != 0 || matches!(self.code, 0 | 408 | 429 | 500..=599)
    }
    pub fn json(&self) -> Result<serde_json::Value> {
        ensure!(self.ok(), "{}", self.status());
        Ok(serde_json::from_str(&self.body)?)
    }
}

fn credentials(c: &Config, section: &str, stop: &AtomicBool) -> Result<String> {
    let script = c.get(&format!("{section}.api_key_command"));
    let mut key = c.get(&format!("{section}.api_key")).to_owned();
    if !script.is_empty() {
        // The opt-in v22 credential command is a PowerShell expression, supplied
        // through stdin. Neither it nor the returned value goes into a command line.
        let shell = video_common::system_binary(r"System32\WindowsPowerShell\v1.0\powershell.exe")?;
        let mut cmd = command(&shell);
        cmd.args(["-NoProfile", "-NonInteractive", "-Command", r"$utf8=[Text.UTF8Encoding]::new($false); [Console]::OutputEncoding=$utf8; $s=[IO.StreamReader]::new([Console]::OpenStandardInput(),$utf8).ReadToEnd(); & ([scriptblock]::Create($s))"])
            .current_dir(&c.base);
        key.clear();
        let code = execute_with_input(
            &mut cmd,
            stop,
            60,
            Some(format!("{script}\n").as_bytes()),
            |err, line| {
                if !err && key.is_empty() {
                    key = line.trim().to_owned()
                }
            },
        )?;
        ensure!(code == 0, "[{section}] Ошибка api_key_command");
    }
    ensure!(
        !key.trim().is_empty() && !key.chars().any(|c| c.is_control()),
        "[{section}] Ключ не задан или содержит управляющие символы"
    );
    Ok(format!(
        "header = \"Authorization: Bearer {}\"\n",
        key.replace('\\', r"\\").replace('"', r#"\""#)
    ))
}
impl Client {
    pub fn new(w: &Work, section: &str) -> Result<Self> {
        ensure!(w.c.curl.is_file(), "Для обращения к службе нужен curl.exe");
        let auth = credentials(&w.c, section, &w.stop)?;
        let pin = if section == "asr" {
            w.c.get("asr.pinned_pubkey").into()
        } else {
            String::new()
        };
        Ok(Self {
            base: String::new(),
            dir: tempfile::tempdir()?,
            bin: w.c.curl.clone(),
            auth,
            pin,
        })
    }
    pub fn request(
        &self,
        stop: &AtomicBool,
        path: &str,
        args: &[String],
        dest: Option<&Path>,
        timeout: u64,
    ) -> Result<Response> {
        let out = self.dir.path().join("response");
        if out.try_exists()? {
            fs::remove_file(&out)?;
        }
        let mut cmd = command(&self.bin);
        cmd.current_dir(self.dir.path()).args([
            "-q",
            "--config",
            "-",
            "-sS",
            "--globoff",
            "--proto",
            "=http,https",
            "--connect-timeout",
            if path == "/speech/limits" { "5" } else { "10" },
        ]);
        if dest.is_some() {
            cmd.args(["--speed-limit", "1", "--speed-time", "600"]);
        } else {
            cmd.args(["--max-time", &timeout.to_string()]);
        }
        if !self.pin.is_empty() && self.base.starts_with("https://") {
            cmd.args(["-k", "--pinnedpubkey", &self.pin]);
        }
        cmd.args(args).arg("-o").arg(dest.unwrap_or(&out)).args([
            "-w",
            "%{http_code}",
            "--url",
            &format!("{}{path}", self.base),
        ]);
        let mut code = 0;
        let rc = execute_with_input(&mut cmd, stop, 0, Some(self.auth.as_bytes()), |err, s| {
            if !err {
                code = s.parse().unwrap_or_default()
            }
        })?;
        let body = if dest.is_none() && rc == 0 {
            if (200..300).contains(&code) {
                fs::read_to_string(out)?
            } else {
                String::from_utf8_lossy(&fs::read(out).unwrap_or_default()).into_owned()
            }
        } else {
            String::new()
        };
        Ok(Response { rc, code, body })
    }
}
