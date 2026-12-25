use anyhow::{Context, Result, bail};
use std::{
    io::{BufRead, BufReader, Read, Write},
    os::windows::{io::AsRawHandle, process::CommandExt},
    path::Path,
    process::{Child, Command, Stdio},
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc::{self, RecvTimeoutError},
    },
    thread,
    time::{Duration, Instant},
};
use windows_sys::Win32::{
    Foundation::{CloseHandle, HANDLE},
    System::{JobObjects::*, Threading::CREATE_NO_WINDOW},
};

pub fn command(path: &Path) -> Command {
    let mut cmd = Command::new(path);
    cmd.creation_flags(CREATE_NO_WINDOW).stdin(Stdio::null());
    cmd
}

// Closing the job terminates helpers too, including the second yt-dlp process.
struct Tree(HANDLE);
impl Tree {
    fn attach(child: &Child) -> Self {
        unsafe {
            let job = Self(CreateJobObjectW(std::ptr::null(), std::ptr::null()));
            let mut info = JOBOBJECT_EXTENDED_LIMIT_INFORMATION::default();
            info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
            if !job.0.is_null()
                && SetInformationJobObject(
                    job.0,
                    JobObjectExtendedLimitInformation,
                    (&info as *const JOBOBJECT_EXTENDED_LIMIT_INFORMATION).cast(),
                    size_of_val(&info) as u32,
                ) != 0
                && AssignProcessToJobObject(job.0, child.as_raw_handle()) != 0
            {
                return job;
            }
        }
        Self(std::ptr::null_mut())
    }
    fn stop(&self, child: &mut Child) {
        if self.0.is_null() || unsafe { TerminateJobObject(self.0, 1) } == 0 {
            if let Ok(path) = crate::system_binary(r"System32\taskkill.exe") {
                let _ = command(&path)
                    .args(["/PID", &child.id().to_string(), "/T", "/F"])
                    .output();
            }
            let _ = child.kill();
        }
        let _ = child.wait();
    }
}
impl Drop for Tree {
    fn drop(&mut self) {
        if !self.0.is_null() {
            unsafe {
                CloseHandle(self.0);
            }
        }
    }
}

pub fn execute(
    cmd: &mut Command,
    stop: &AtomicBool,
    timeout: u64,
    line: impl FnMut(bool, &str),
) -> Result<i32> {
    execute_with_input(cmd, stop, timeout, None, line)
}

pub fn execute_with_input(
    cmd: &mut Command,
    stop: &AtomicBool,
    timeout: u64,
    input: Option<&[u8]>,
    mut line: impl FnMut(bool, &str),
) -> Result<i32> {
    if stop.load(Ordering::Acquire) {
        bail!("Остановлено")
    }
    let start = Instant::now();
    if input.is_some() {
        cmd.stdin(Stdio::piped());
    }
    let mut child = cmd
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .with_context(|| {
            format!(
                "Не удалось запустить {}",
                cmd.get_program().to_string_lossy()
            )
        })?;
    let tree = Tree::attach(&child);
    if let Some(data) = input {
        let mut stdin = child.stdin.take().unwrap();
        let data = data.to_owned();
        thread::spawn(move || {
            let _ = stdin.write_all(&data);
        });
    }
    let (tx, rx) = mpsc::sync_channel(256);
    let pipes: [Box<dyn Read + Send>; 2] = [
        Box::new(child.stdout.take().unwrap()),
        Box::new(child.stderr.take().unwrap()),
    ];
    for (n, pipe) in pipes.into_iter().enumerate() {
        let sender = tx.clone();
        thread::spawn(move || {
            for data in BufReader::new(pipe).split(b'\n') {
                if sender.send((n == 1, data)).is_err() {
                    break;
                }
            }
        });
    }
    drop(tx);
    let wait = Duration::from_millis(40);
    let mut exited = None;
    loop {
        if stop.load(Ordering::Acquire)
            || timeout > 0 && start.elapsed() >= Duration::from_secs(timeout)
        {
            if exited.is_none() {
                tree.stop(&mut child)
            }
            if stop.load(Ordering::Acquire) {
                bail!("Остановлено")
            }
            bail!(
                "Превышен таймаут {} ({} с)",
                cmd.get_program().to_string_lossy(),
                timeout
            );
        }
        if exited.is_none()
            && let Some(status) = child.try_wait()?
        {
            exited = Some((status.code().unwrap_or(-1), Instant::now()));
        }
        match rx.recv_timeout(wait) {
            Ok((stderr, Ok(data))) => {
                for part in String::from_utf8_lossy(&data)
                    .split('\r')
                    .filter(|s| !s.trim().is_empty())
                {
                    line(stderr, part)
                }
            }
            Ok((_, Err(e))) => {
                if exited.is_none() {
                    tree.stop(&mut child)
                }
                return Err(e.into());
            }
            Err(RecvTimeoutError::Disconnected) => {
                if let Some((code, _)) = exited {
                    return Ok(code);
                }
                thread::sleep(wait);
            }
            Err(RecvTimeoutError::Timeout) => {}
        }
        if exited.is_some_and(|(_, time)| time.elapsed() > Duration::from_secs(5)) {
            bail!("Поток вывода процесса не закрылся")
        }
    }
}

pub fn display_arg(value: &str) -> String {
    if !value.is_empty() && !value.contains([' ', '\t', '"']) {
        return value.into();
    }
    let mut text = String::from("\"");
    let mut slashes = 0;
    for c in value.chars() {
        if c == '\\' {
            slashes += 1;
            continue;
        }
        text.push_str(&"\\".repeat(if c == '"' { slashes * 2 + 1 } else { slashes }));
        slashes = 0;
        text.push(c);
    }
    text.push_str(&"\\".repeat(slashes * 2));
    text.push('"');
    text
}
