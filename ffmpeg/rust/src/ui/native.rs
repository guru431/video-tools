use super::*;
#[path = "../../../../tools/rust/window.rs"]
mod window;
use std::ptr::null;
pub use window::*;
use windows_sys::Win32::{
    Graphics::Gdi::*,
    System::{Com::*, LibraryLoader::*},
    UI::Controls::Dialogs::*,
};
const CLASS: &str = "VideoConverterR22";

unsafe extern "system" fn proc(h: HWND, msg: u32, w: usize, l: isize) -> isize {
    unsafe {
        match msg {
            WM_COMMAND => {
                let code = (w >> 16) as u32;
                // CBN_SELCHANGE and LBN_SELCHANGE share the same notification value.
                if matches!(code, BN_CLICKED | CBN_SELCHANGE | EN_CHANGE) {
                    PostMessageW(h, ACTION, w & 65535, code as isize);
                }
            }
            WM_CLOSE => {
                PostMessageW(h, CLOSED, 0, 0);
            }
            WM_VSCROLL | WM_HSCROLL if l == 0 => scroll(
                h,
                if msg == WM_VSCROLL { SB_VERT } else { SB_HORZ },
                (w & 65535) as i32,
                (w >> 16) as i32,
            ),
            WM_MOUSEWHEEL => scroll(
                h,
                SB_VERT,
                if (w >> 16) as i16 > 0 {
                    SB_LINEUP
                } else {
                    SB_LINEDOWN
                },
                0,
            ),
            WM_DRAWITEM if w == START as usize && l != 0 => {
                let d = &*(l as *const DRAWITEMSTRUCT);
                let dc = d.hDC;
                let mut r = d.rcItem;
                let disabled = d.itemState & ODS_DISABLED != 0;
                SetDCBrushColor(
                    dc,
                    if disabled {
                        0xdddedd
                    } else if d.itemState & ODS_SELECTED != 0 {
                        0x496c0d
                    } else {
                        0x537814
                    },
                );
                FillRect(dc, &r, GetStockObject(DC_BRUSH));
                let old = SelectObject(dc, SendMessageW(d.hwndItem, WM_GETFONT, 0, 0) as _);
                SetBkMode(dc, TRANSPARENT as i32);
                SetTextColor(dc, if disabled { 0x777777 } else { 0xffffff });
                DrawTextW(
                    dc,
                    wide(&text(d.hwndItem)).as_ptr(),
                    -1,
                    &mut r,
                    DT_CENTER | DT_VCENTER | DT_SINGLELINE,
                );
                if d.itemState & ODS_FOCUS != 0 {
                    DrawFocusRect(dc, &r);
                }
                SelectObject(dc, old);
                return 1;
            }
            _ => return DefWindowProcW(h, msg, w, l),
        }
    }
    0
}

pub fn init(base: &Path) -> Result<()> {
    unsafe {
        CoInitializeEx(null(), COINIT_APARTMENTTHREADED as u32);
        InitCommonControls();
        let instance = GetModuleHandleW(null());
        let mut icon = LoadIconW(instance, 1 as _);
        if icon.is_null() {
            icon = LoadImageW(
                null_mut(),
                wide(&string(&base.join("converter.ico"))).as_ptr(),
                IMAGE_ICON,
                0,
                0,
                LR_LOADFROMFILE | LR_DEFAULTSIZE,
            );
        }
        let class = wide(CLASS);
        let wc = WNDCLASSW {
            lpfnWndProc: Some(proc),
            hInstance: instance,
            hIcon: icon,
            hCursor: LoadCursorW(null_mut(), IDC_ARROW),
            hbrBackground: GetSysColorBrush(COLOR_BTNFACE),
            lpszClassName: class.as_ptr(),
            ..Default::default()
        };
        ensure!(RegisterClassW(&wc) != 0, "Не удалось зарегистрировать окно");
    }
    Ok(())
}

impl Window {
    pub fn new(parent: HWND, title: &str, width: i32, height: i32) -> Result<Self> {
        unsafe {
            let style = WS_CAPTION | WS_SYSMENU | if parent.is_null() { WS_MINIMIZEBOX } else { 0 };
            let mut work = RECT::default();
            SystemParametersInfoW(SPI_GETWORKAREA, 0, (&mut work as *mut RECT).cast(), 0);
            let mut bounds = RECT {
                right: width,
                bottom: height,
                ..Default::default()
            };
            AdjustWindowRect(&mut bounds, style, 0);
            let mut xsize = bounds.right - bounds.left;
            let ysize = (bounds.bottom - bounds.top).min(work.bottom - work.top);
            if ysize < bounds.bottom - bounds.top {
                xsize += GetSystemMetrics(SM_CXVSCROLL)
            }
            xsize = xsize.min(work.right - work.left);
            let h = CreateWindowExW(
                0,
                wide(CLASS).as_ptr(),
                wide(title).as_ptr(),
                style,
                (work.left + work.right - xsize) / 2,
                (work.top + work.bottom - ysize) / 2,
                xsize,
                ysize,
                parent,
                null_mut(),
                GetModuleHandleW(null()),
                null(),
            );
            ensure!(
                !h.is_null(),
                "Не удалось открыть окно: {}",
                std::io::Error::last_os_error()
            );
            for _ in 0..2 {
                for (bar, extent) in [(SB_VERT, height), (SB_HORZ, width)] {
                    let mut r = RECT::default();
                    GetClientRect(h, &mut r);
                    let si = SCROLLINFO {
                        cbSize: size_of::<SCROLLINFO>() as _,
                        fMask: SIF_PAGE | SIF_RANGE,
                        nMax: extent - 1,
                        nPage: if bar == SB_VERT { r.bottom } else { r.right } as _,
                        ..Default::default()
                    };
                    SetScrollInfo(h, bar, &si, 1);
                }
            }
            Ok(Self::from_handle(h, "Segoe UI"))
        }
    }
    pub fn text(&self, id: i32, s: &str, x: i32, y: i32, w: i32) {
        const SS_NOPREFIX: u32 = 0x80;
        const SS_ENDELLIPSIS: u32 = 0x4000;
        self.child(
            id,
            "STATIC",
            s,
            [x, y, w, 20],
            SS_NOPREFIX | SS_ENDELLIPSIS,
            REG,
        );
    }
    pub fn group(&self, label: &str, rect: [i32; 4]) {
        self.child(0, "BUTTON", label, rect, BS_GROUPBOX as u32, BOLD);
    }
    pub fn edit(&self, id: i32, s: &str, x: i32, y: i32, w: i32) {
        let flags = ES_AUTOHSCROLL
            | if matches!(id, KEY | ASR_KEY) {
                ES_PASSWORD
            } else {
                0
            };
        self.child(id, "EDIT", s, [x, y, w, 23], WS_TABSTOP | flags as u32, REG);
    }
    pub fn mark(&self, id: i32, on: bool) {
        self.send(id, BM_SETCHECK, on as usize, 0);
    }
    pub fn check(&self, id: i32, s: &str, on: bool, x: i32, y: i32, w: i32) {
        self.child(
            id,
            "BUTTON",
            s,
            [x, y, w, 22],
            WS_TABSTOP | BS_AUTOCHECKBOX as u32,
            REG,
        );
        self.mark(id, on)
    }
    pub fn choose(&self, id: i32, value: &str) {
        let text = wide(value);
        let mut idx = self.send(id, CB_FINDSTRINGEXACT, usize::MAX, text.as_ptr() as _);
        if idx < 0 {
            idx = self.send(id, CB_ADDSTRING, 0, text.as_ptr() as _)
        }
        self.send(id, CB_SETCURSEL, idx as usize, 0);
        self.send(id, CB_SETEDITSEL, 0, -1);
    }
    pub fn items(&self, id: i32, items: &[&str], v: &str) {
        self.send(id, CB_RESETCONTENT, 0, 0);
        for s in items {
            self.send(id, CB_ADDSTRING, 0, wide(s).as_ptr() as _);
        }
        let value = items
            .iter()
            .find(|s| s.split_ascii_whitespace().next() == Some(v))
            .copied()
            .unwrap_or(v);
        self.choose(id, value)
    }
    #[allow(clippy::too_many_arguments)]
    pub fn combo(&self, id: i32, items: &[&str], v: &str, edit: bool, x: i32, y: i32, w: i32) {
        let style = if edit {
            CBS_DROPDOWN | CBS_AUTOHSCROLL
        } else {
            CBS_DROPDOWNLIST
        };
        self.child(
            id,
            "COMBOBOX",
            "",
            [x, y, w, 240],
            WS_TABSTOP | WS_VSCROLL | style as u32,
            REG,
        );
        self.items(id, items, v);
        self.send(id, CB_SETDROPPEDWIDTH, w.max(160) as usize, 0);
    }
    pub fn select_file(&self, filter: &str) -> Option<PathBuf> {
        unsafe {
            let filter = wide(filter);
            let mut buf = vec![0u16; 32768];
            let mut ofn = OPENFILENAMEW {
                lStructSize: size_of::<OPENFILENAMEW>() as _,
                hwndOwner: self.h,
                lpstrFilter: filter.as_ptr(),
                lpstrFile: buf.as_mut_ptr(),
                nMaxFile: buf.len() as _,
                Flags: OFN_FILEMUSTEXIST | OFN_NOCHANGEDIR,
                ..Default::default()
            };
            (GetOpenFileNameW(&mut ofn) != 0)
                .then(|| PathBuf::from(String::from_utf16_lossy(&buf).trim_end_matches('\0')))
        }
    }
    pub fn modal(
        &self,
        parent: &Window,
        mut handle: impl FnMut(i32) -> Result<bool>,
    ) -> Result<()> {
        unsafe {
            EnableWindow(parent.h, 0);
            self.show();
            let mut msg = MSG::default();
            while GetMessageW(&mut msg, null_mut(), 0, 0) > 0 {
                if msg.hwnd == self.h && msg.message == CLOSED {
                    break;
                }
                if msg.hwnd == self.h && msg.message == ACTION {
                    if msg.wParam == IDCANCEL as usize {
                        break;
                    }
                    match handle(msg.wParam as i32) {
                        Ok(true) => break,
                        Ok(false) => (),
                        Err(e) => {
                            self.alert(TITLE, &format!("{e:#}"), MB_ICONWARNING);
                        }
                    }
                } else if IsDialogMessageW(self.h, &msg) == 0 {
                    TranslateMessage(&msg);
                    DispatchMessageW(&msg);
                }
            }
            EnableWindow(parent.h, 1);
            SetActiveWindow(parent.h);
        }
        Ok(())
    }
}
