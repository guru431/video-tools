use anyhow::{Result, ensure};
use std::{
    env,
    ffi::OsStr,
    os::windows::ffi::OsStrExt,
    path::{Path, PathBuf},
    ptr::null_mut,
};
use windows_sys::Win32::Storage::FileSystem::{
    GetDiskFreeSpaceExW, GetFileVersionInfoSizeW, GetFileVersionInfoW, VS_FFI_SIGNATURE,
    VS_FIXEDFILEINFO, VerQueryValueW,
};

pub const NAMES: [&str; 5] = [
    "yt-dlp.exe",
    "deno.exe",
    "ffmpeg.exe",
    "ffprobe.exe",
    "vot-cli-live.exe",
];
pub const DLP: usize = 0;
pub const DENO: usize = 1;
pub const FFMPEG: usize = 2;
pub const PROBE: usize = 3;
pub const VOT: usize = 4;

#[derive(Clone)]
pub struct Tools {
    pub base: PathBuf,
    pub paths: [PathBuf; NAMES.len()],
}

impl Tools {
    pub fn load(base: PathBuf) -> Self {
        Self::resolve(base, &env::var_os("PATH").unwrap_or_default())
    }

    pub fn resolve(base: PathBuf, path: &OsStr) -> Self {
        let dirs: Vec<_> = env::split_paths(path).filter(|p| p.is_absolute()).collect();
        let paths = NAMES.map(|name| {
            let local = base.join(name);
            if local.is_file() {
                return local;
            }
            // Keep an absolute path even for a missing tool. Never launch a
            // similarly named program from the caller's working directory.
            dirs.iter()
                .map(|dir| dir.join(name))
                .find(|file| file.is_file())
                .unwrap_or(local)
        });
        Self { base, paths }
    }

    // Opening the window must not run a program found beside the GUI or on PATH.
    pub fn yt_dlp_version(&self) -> Option<String> {
        let path: Vec<u16> = self.paths[DLP]
            .as_os_str()
            .encode_wide()
            .chain([0])
            .collect();
        let info = unsafe {
            let size = GetFileVersionInfoSizeW(path.as_ptr(), null_mut());
            if size == 0 {
                return None;
            }
            let mut data = vec![0u8; size as usize];
            if GetFileVersionInfoW(path.as_ptr(), 0, size, data.as_mut_ptr().cast()) == 0 {
                return None;
            }
            let mut ptr = null_mut();
            let mut len = 0;
            if VerQueryValueW(
                data.as_ptr().cast(),
                windows_sys::core::w!("\\"),
                &mut ptr,
                &mut len,
            ) == 0
                || ptr.is_null()
                || len < size_of::<VS_FIXEDFILEINFO>() as u32
            {
                return None;
            }
            ptr.cast::<VS_FIXEDFILEINFO>().read_unaligned()
        };
        if info.dwSignature != VS_FFI_SIGNATURE as u32 {
            return None;
        }
        // yt-dlp release tags keep the leading zeroes in the month and day.
        let (ms, ls) = (info.dwFileVersionMS, info.dwFileVersionLS);
        let mut version = format!("{}.{:02}.{:02}", ms >> 16, ms & 0xffff, ls >> 16);
        let revision = ls & 0xffff;
        if revision != 0 {
            version.push_str(&format!(".{revision}"));
        }
        Some(version)
    }

    pub fn preflight(&self, translate: bool, dual: bool) -> Result<()> {
        for (i, reason) in [
            (DLP, "загрузка невозможна"),
            (VOT, "нет AI-перевода"),
            (FFMPEG, "нет сведения дорожек"),
            (PROBE, "не работает режим «2 дорожки»"),
        ] {
            if i == DLP || (translate && (i != PROBE || dual)) {
                ensure!(
                    self.paths[i].is_file(),
                    "{} не найден — {reason}. Положите файл рядом с программой или добавьте его каталог в PATH.",
                    NAMES[i]
                );
            }
        }
        Ok(())
    }

    pub fn report(&self) -> String {
        let issues = [
            "загрузка невозможна",
            "YouTube требует JS-рантайм",
            "нет склейки и перевода",
            "нет режима «2 дорожки»",
            "нет AI-перевода",
        ];
        let mut lines = vec![format!("Каталог: {}\n", self.base.display())];
        for (i, file) in self.paths.iter().enumerate() {
            let status = if file.is_file() {
                format!("есть — {}", file.display())
            } else {
                format!("НЕТ — {}", issues[i])
            };
            lines.push(format!("{}: {status}", NAMES[i]));
        }
        lines.join("\n")
    }
}

pub fn storage(folder: &Path) -> String {
    [("TEMP", env::temp_dir()), ("Назначение", folder.to_owned())]
        .map(|(name, path)| {
            let parent = path.ancestors().find(|p| p.is_dir()).unwrap_or(&path);
            let mut bytes = 0;
            let ok = unsafe {
                GetDiskFreeSpaceExW(
                    crate::wide(&parent.to_string_lossy()).as_ptr(),
                    &mut bytes,
                    null_mut(),
                    null_mut(),
                )
            };
            let mb = bytes / (1024 * 1024);
            let note = if ok == 0 {
                "свободное место неизвестно".into()
            } else {
                format!(
                    "свободно {mb} МиБ{}",
                    if mb < 256 {
                        " — мало места"
                    } else {
                        ""
                    }
                )
            };
            format!("{name}: {} — {note}", path.display())
        })
        .join("\n")
}
