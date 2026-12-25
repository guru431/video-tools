#![windows_subsystem = "windows"]
mod asr;
mod config;
mod http;
mod media;
use video_common::{process, wide};
mod remote;
mod run;
mod state;
#[cfg(test)]
mod tests;
mod ui;

use anyhow::{Result, bail};
use config::Config;
use run::{Event, Work};
use std::{
    env,
    path::Path,
    sync::{Arc, atomic::AtomicBool, mpsc},
};

fn timestamp() -> String {
    let mut t = windows_sys::Win32::Foundation::SYSTEMTIME::default();
    unsafe { windows_sys::Win32::System::SystemInformation::GetLocalTime(&mut t) };
    format!(
        "{:04}-{:02}-{:02} {:02}:{:02}:{:02}",
        t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute, t.wSecond
    )
}

fn doctor(c: &Config) -> (String, bool) {
    let asr = c.mode() == config::Mode::Asr;
    let remote = c.remote() && !asr;
    let mut ok = (c.ff.is_file() || remote)
        && (!(asr || remote) || c.curl.is_file())
        && (!asr || !c.get("asr.endpoint").is_empty());
    let mut lines = vec![format!("Каталог приложения: {}", c.base.display())];
    for (path, name, reason) in [
        (
            &c.ff,
            "ffmpeg",
            if c.remote() {
                "тонкий клиент, без локальной проверки результата"
            } else {
                "невозможны локальная конвертация и ASR"
            },
        ),
        (
            &c.curl,
            "curl",
            "недоступны ASR, удалённая служба и проверка обновлений",
        ),
    ] {
        lines.push(if path.is_file() {
            format!("{name}: {}", path.display())
        } else {
            format!("{name}: НЕТ — {reason}")
        });
    }
    for section in ["remote", "asr"] {
        if c.on(&format!("{section}.enabled")) {
            let endpoint = c.get(&format!("{section}.endpoint"));
            let note = if endpoint.is_empty() {
                "не задан"
            } else if section == "remote"
                && !config::valid("/v[0-9]+$", endpoint.trim_end_matches('/'))
            {
                "проверьте версию API (/v1)"
            } else {
                "задан"
            };
            let has_key = ["api_key", "api_key_command"]
                .iter()
                .any(|k| !c.get(&format!("{section}.{k}")).is_empty());
            lines.push(format!(
                "[{section}] Адрес: {note}. Ключ: {}",
                if has_key {
                    "задан"
                } else {
                    "не задан"
                }
            ));
        }
    }
    lines.push(format!(
        "Источник: {}{}\nНазначение: {}",
        c.src().display(),
        if c.src().is_dir() {
            ""
        } else {
            " — папка не найдена"
        },
        c.dest().display()
    ));
    lines.push(state::report(c).unwrap_or_else(|e| {
        ok = false;
        e.to_string()
    }));
    (lines.join("\n"), ok)
}
static CLI_STOP: std::sync::OnceLock<Arc<AtomicBool>> = std::sync::OnceLock::new();
unsafe extern "system" fn interrupt(kind: u32) -> i32 {
    use windows_sys::Win32::System::Console::{CTRL_BREAK_EVENT, CTRL_C_EVENT};
    if matches!(kind, CTRL_C_EVENT | CTRL_BREAK_EVENT)
        && let Some(stop) = CLI_STOP.get()
    {
        stop.store(true, std::sync::atomic::Ordering::Release);
        return 1;
    }
    0
}

fn cli(args: &[String]) -> Result<bool> {
    if let [arg, file] = args
        && arg == "--asr-restore"
    {
        println!("{}", asr::restore(Path::new(file))?.display());
        return Ok(true);
    }
    let mut c = Config::load(env::current_exe()?.parent().unwrap().into())?;
    for warning in &c.warnings {
        eprintln!("{warning}")
    }
    let (tx, rx) = mpsc::channel();
    let stop = Arc::new(AtomicBool::new(false));
    let [arg] = args else {
        bail!("Укажите один режим. Справка — --help")
    };
    match arg.as_str() {
        "-h" | "--help" => {
            println!(
                "Video Converter R v22\nБез аргументов — окно. --run | --dry-run | --doctor | --asr-restore FILE.asr.json | --remote-selftest"
            );
            return Ok(true);
        }
        "--doctor" => {
            let (report, ok) = doctor(&c);
            println!("{report}");
            return Ok(ok);
        }
        "--dry-run" => c.set("other.dry_run", "yes"),
        "--remote-selftest" => {
            c.set("asr.enabled", "no");
            c.set("other.dry_run", "no");
            for (k, _, _) in config::MODES {
                c.set(k, "no")
            }
            c.set("folders.source", ".");
            c.set("folders.destination", ".");
            c.validate()?;
        }
        "--run" => (),
        _ => bail!("Неизвестный параметр. Справка — --help"),
    }
    let _ = CLI_STOP.set(stop.clone());
    unsafe {
        windows_sys::Win32::System::Console::SetConsoleCtrlHandler(Some(interrupt), 1);
    }
    let log = std::thread::spawn(move || {
        for event in rx {
            if let Event::Log(line) = event {
                println!("{line}")
            }
        }
    });
    let work = Work::new(c, stop, tx);
    let result = if arg == "--remote-selftest" {
        let r = remote::Remote::selftest(&work);
        drop(work);
        r.map(|_| true)
    } else {
        work.run().map(|s| s.success())
    };
    let _ = log.join();
    result
}
fn main() {
    let args: Vec<_> = env::args().skip(1).collect();
    if args.is_empty() {
        if let Err(e) = ui::run() {
            ui::error(&format!("{e:#}"));
            std::process::exit(1)
        }
    } else {
        unsafe { windows_sys::Win32::System::Console::AttachConsole(u32::MAX) };
        match cli(&args) {
            Ok(true) => (),
            Ok(false) => std::process::exit(1),
            Err(e) => {
                eprintln!("{e:#}");
                std::process::exit(1)
            }
        }
    }
}
