use std::path::{Path, PathBuf};
use windows_sys::Win32::Storage::FileSystem::GetLongPathNameW;
use windows_sys::Win32::System::{LibraryLoader::*, SystemInformation::GetWindowsDirectoryW};

mod folder;
pub mod ini;
pub mod process;
pub mod window;

pub fn wide(text: &str) -> Vec<u16> {
    text.encode_utf16().chain([0]).collect()
}

pub fn system_binary(name: &str) -> std::io::Result<PathBuf> {
    let mut buf = [0u16; 32768];
    let len = unsafe { GetWindowsDirectoryW(buf.as_mut_ptr(), buf.len() as _) } as usize;
    if len == 0 || len >= buf.len() {
        return Err(std::io::Error::last_os_error());
    }
    Ok(PathBuf::from(String::from_utf16_lossy(&buf[..len])).join(name))
}

pub fn load_system_dll(name: &str) -> bool {
    unsafe {
        !LoadLibraryExW(
            wide(name).as_ptr(),
            std::ptr::null_mut(),
            LOAD_LIBRARY_SEARCH_SYSTEM32,
        )
        .is_null()
    }
}

// The folder picker can return DOS aliases, including for paths longer than MAX_PATH.
pub fn long_path(p: &Path) -> PathBuf {
    let mut buf = vec![0u16; 32768];
    for base in p.ancestors() {
        let n = unsafe {
            GetLongPathNameW(
                wide(&base.to_string_lossy()).as_ptr(),
                buf.as_mut_ptr(),
                buf.len() as u32,
            )
        } as usize;
        if n > 0 && n < buf.len() {
            let mut path = PathBuf::from(String::from_utf16_lossy(&buf[..n]));
            if base != p {
                path.push(p.strip_prefix(base).unwrap());
            }
            return path;
        }
    }
    p.into()
}
