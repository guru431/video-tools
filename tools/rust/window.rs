use crate::wide;
use std::ptr::{null, null_mut};
use windows_sys::Win32::{
    Foundation::*,
    Graphics::Gdi::*,
    System::{Com::*, LibraryLoader::*},
    UI::{Controls::*, Input::KeyboardAndMouse::*, Shell::*, WindowsAndMessaging::*},
};

pub const ACTION: u32 = WM_APP + 1;
pub const CLOSED: u32 = WM_APP + 3;
pub const REG: usize = 0;
pub const BOLD: usize = 1;

pub fn text(hwnd: HWND) -> String {
    unsafe {
        let mut buf = vec![0; GetWindowTextLengthW(hwnd) as usize + 1];
        let n = GetWindowTextW(hwnd, buf.as_mut_ptr(), buf.len() as i32);
        String::from_utf16_lossy(&buf[..n as usize])
    }
}
pub fn set(hwnd: HWND, s: &str) {
    unsafe {
        SetWindowTextW(hwnd, wide(s).as_ptr());
    }
}

pub fn scroll(h: HWND, bar: i32, code: i32, pos: i32) {
    unsafe {
        let mut si = SCROLLINFO {
            cbSize: size_of::<SCROLLINFO>() as _,
            fMask: SIF_ALL,
            ..Default::default()
        };
        if GetScrollInfo(h, bar, &mut si) == 0 {
            return;
        }
        let old = si.nPos;
        si.nPos = match code {
            SB_LINEUP => old - 24,
            SB_LINEDOWN => old + 24,
            SB_PAGEUP => old - si.nPage as i32,
            SB_PAGEDOWN => old + si.nPage as i32,
            SB_THUMBTRACK | SB_THUMBPOSITION => pos,
            SB_TOP => 0,
            SB_BOTTOM => si.nMax,
            _ => return,
        };
        si.fMask = SIF_POS;
        let delta = old - SetScrollInfo(h, bar, &si, 1);
        let (x, y) = if bar == SB_VERT {
            (0, delta)
        } else {
            (delta, 0)
        };
        ScrollWindow(h, x, y, null(), null());
    }
}

pub struct Window {
    pub h: HWND,
    fonts: Vec<HFONT>,
    tips: Vec<Vec<u16>>,
}
impl Drop for Window {
    fn drop(&mut self) {
        unsafe {
            DestroyWindow(self.h);
            for &font in &self.fonts {
                DeleteObject(font);
            }
        }
    }
}
impl Window {
    pub fn from_handle(h: HWND, face: &str) -> Self {
        Self::with_fonts(
            h,
            &[
                (face, -13, 400),
                (face, -13, 700),
                ("Consolas", -12, 400),
                (face, -11, 400),
                ("Consolas", -11, 400),
            ],
        )
    }
    pub fn with_fonts(h: HWND, fonts: &[(&str, i32, i32)]) -> Self {
        unsafe {
            let fonts = fonts
                .iter()
                .map(|&(name, height, weight)| {
                    CreateFontW(
                        height,
                        0,
                        0,
                        0,
                        weight,
                        0,
                        0,
                        0,
                        DEFAULT_CHARSET as u32,
                        0,
                        0,
                        0,
                        0,
                        wide(name).as_ptr(),
                    )
                })
                .collect();
            Self {
                h,
                fonts,
                tips: Vec::new(),
            }
        }
    }
    pub fn show(&self) {
        unsafe {
            ShowWindow(self.h, SW_SHOW);
            UpdateWindow(self.h);
        }
    }
    pub fn id(&self, id: i32) -> HWND {
        unsafe { GetDlgItem(self.h, id) }
    }
    pub fn get(&self, id: i32) -> String {
        text(self.id(id))
    }
    pub fn set(&self, id: i32, value: &str) {
        set(self.id(id), value)
    }
    pub fn send(&self, id: i32, msg: u32, w: usize, l: isize) -> isize {
        unsafe { SendMessageW(self.id(id), msg, w, l) }
    }
    pub fn focus(&self, id: i32) {
        unsafe {
            SetFocus(self.id(id));
        }
    }
    pub fn enable(&self, id: i32, on: bool) {
        unsafe {
            EnableWindow(self.id(id), on as i32);
        }
    }
    pub fn visible(&self, id: i32, on: bool) {
        unsafe {
            ShowWindow(self.id(id), if on { SW_SHOW } else { SW_HIDE });
        }
    }
    pub fn checked(&self, id: i32) -> bool {
        self.send(id, BM_GETCHECK, 0, 0) == 1
    }
    // Both forms initialize these lists with CB_SETCURSEL. The first entry
    // is the fallback during setup. Read editable or optional values with get().
    pub fn index(&self, id: i32) -> usize {
        self.send(id, CB_GETCURSEL, 0, 0).max(0) as usize
    }
    pub fn minimized(&self) -> bool {
        unsafe { IsIconic(self.h) != 0 }
    }
    pub fn alert(&self, title: &str, body: &str, style: u32) -> bool {
        unsafe { MessageBoxW(self.h, wide(body).as_ptr(), wide(title).as_ptr(), style) == IDYES }
    }
    pub fn child(
        &self,
        id: i32,
        class: &str,
        label: &str,
        [x, y, w, h]: [i32; 4],
        flags: u32,
        font: usize,
    ) -> HWND {
        unsafe {
            let border = if matches!(class, "EDIT" | "LISTBOX" | "RICHEDIT50W") {
                WS_EX_CLIENTEDGE
            } else {
                0
            };
            let child = CreateWindowExW(
                border,
                wide(class).as_ptr(),
                wide(label).as_ptr(),
                WS_CHILD | WS_VISIBLE | flags,
                x,
                y,
                w,
                h,
                self.h,
                id as _,
                GetModuleHandleW(null()),
                null(),
            );
            SendMessageW(child, WM_SETFONT, self.fonts[font] as usize, 1);
            child
        }
    }
    pub fn label(&self, label: &str, x: i32, y: i32, w: i32) {
        self.child(0, "STATIC", label, [x + 2, y, w - 2, 20], 0, REG);
    }
    pub fn button(&self, id: i32, label: &str, rect: [i32; 4]) {
        self.child(id, "BUTTON", label, rect, WS_TABSTOP, REG);
    }
    pub fn tooltips(&mut self, values: &[(i32, &str)]) {
        unsafe {
            let tip = CreateWindowExW(
                WS_EX_TOPMOST,
                wide("tooltips_class32").as_ptr(),
                null(),
                WS_POPUP | TTS_ALWAYSTIP,
                0,
                0,
                0,
                0,
                self.h,
                null_mut(),
                GetModuleHandleW(null()),
                null(),
            );
            SendMessageW(tip, TTM_SETMAXTIPWIDTH, 0, 570);
            for (id, s) in values {
                let mut value = wide(s);
                let info = TTTOOLINFOW {
                    cbSize: size_of::<TTTOOLINFOW>() as _,
                    uFlags: TTF_IDISHWND | TTF_SUBCLASS,
                    hwnd: self.h,
                    uId: self.id(*id) as usize,
                    lpszText: value.as_mut_ptr(),
                    ..Default::default()
                };
                self.tips.push(value);
                SendMessageW(tip, TTM_ADDTOOLW, 0, &info as *const _ as _);
            }
        }
    }
    pub fn choose_folder(&self, field: i32, title: Option<&str>) {
        if let Some(path) = crate::folder::choose(self.h, &self.get(field), title) {
            if !path.is_empty() {
                self.set(
                    field,
                    &crate::long_path(std::path::Path::new(&path)).to_string_lossy(),
                );
            }
            return;
        }
        unsafe extern "system" fn select(h: HWND, msg: u32, _p: isize, data: isize) -> i32 {
            if msg == BFFM_INITIALIZED {
                unsafe {
                    SendMessageW(h, BFFM_SETSELECTIONW, 1, data);
                }
            }
            0
        }
        unsafe {
            let path = wide(&self.get(field));
            let title = title.map(wide);
            let info = BROWSEINFOW {
                hwndOwner: self.h,
                lpszTitle: title.as_ref().map_or(null(), |t| t.as_ptr()),
                ulFlags: BIF_RETURNONLYFSDIRS
                    | BIF_NEWDIALOGSTYLE
                    | if title.is_none() { BIF_EDITBOX } else { 0 },
                lpfn: Some(select),
                lParam: path.as_ptr() as _,
                ..Default::default()
            };
            let item = SHBrowseForFolderW(&info);
            if !item.is_null() {
                let mut buf = [0u16; 260];
                if SHGetPathFromIDListW(item, buf.as_mut_ptr()) != 0 {
                    self.set(field, String::from_utf16_lossy(&buf).trim_end_matches('\0'));
                }
                CoTaskMemFree(item.cast());
            }
        }
    }
    pub fn open(&self, target: &str) {
        unsafe {
            ShellExecuteW(
                self.h,
                wide("open").as_ptr(),
                wide(target).as_ptr(),
                null(),
                null(),
                SW_SHOWNORMAL,
            );
        }
    }
}
