use super::*;
use std::ptr::null;
pub use video_common::window::*;
pub struct Window(video_common::window::Window);
impl std::ops::Deref for Window {
    type Target = video_common::window::Window;
    fn deref(&self) -> &Self::Target {
        &self.0
    }
}
impl std::ops::DerefMut for Window {
    fn deref_mut(&mut self) -> &mut Self::Target {
        &mut self.0
    }
}
use windows_sys::Win32::{
    Graphics::Gdi::*,
    System::{Com::*, DataExchange::*, LibraryLoader::*, Memory::*},
    UI::Controls::Dialogs::*,
};
pub const MENU: u32 = WM_APP + 2;
pub const MONO: usize = 2;
pub const SMALL: usize = 3;
pub const CMD_FONT: usize = 4;
const CLASS: &str = "VideoDownloaderR22";
const EM_SETCHARFORMAT: u32 = WM_USER + 68;
const EM_SETBKGNDCOLOR: u32 = WM_USER + 67;

#[repr(C)]
struct CharFormat {
    size: u32,
    mask: u32,
    effects: u32,
    height: i32,
    offset: i32,
    color: u32,
    charset: u8,
    family: u8,
    face: [u16; 32],
}

unsafe extern "system" fn window_proc(h: HWND, msg: u32, w: usize, l: isize) -> isize {
    // Commands are handled by the outer message loop, never inside a reentrant
    // Win32 call holding a mutable borrow of application state.
    unsafe {
        match msg {
            WM_COMMAND => {
                let code = (w >> 16) as u32;
                if code == BN_CLICKED || code == CBN_SELCHANGE || code == LBN_SELCHANGE {
                    PostMessageW(h, ACTION, w & 65535, l);
                }
            }
            WM_CLOSE => {
                PostMessageW(h, CLOSED, 0, 0);
            }
            WM_CONTEXTMENU if w != 0 && GetDlgCtrlID(w as HWND) == QUEUE => {
                PostMessageW(h, MENU, w, l);
            }
            WM_SETCURSOR
                if w != 0
                    && GetDlgCtrlID(w as HWND) == LINK
                    && GetWindowLongPtrW(w as HWND, GWLP_USERDATA) == LINK_BLUE as isize =>
            {
                SetCursor(LoadCursorW(null_mut(), IDC_HAND));
                return 1;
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
            WM_CTLCOLORSTATIC | WM_CTLCOLOREDIT => {
                let id = GetDlgCtrlID(l as HWND);
                let dc = w as HDC;
                if l == GetWindowLongPtrW(h, GWLP_USERDATA) && l != 0 {
                    SetDCBrushColor(dc, 0xe1e4ff);
                    SetBkColor(dc, 0xe1e4ff);
                    return GetStockObject(DC_BRUSH) as isize;
                }
                if id == COMMAND {
                    SetBkColor(dc, WHITE);
                    return GetStockObject(WHITE_BRUSH) as isize;
                }
                let color = match id {
                    VERSION => GRAY,
                    STATUS => 0x808080,
                    WARN => 0x2222b2,
                    LINK => GetWindowLongPtrW(l as HWND, GWLP_USERDATA) as u32,
                    _ => return DefWindowProcW(h, msg, w, l),
                };
                SetTextColor(dc, color);
                SetBkMode(dc, TRANSPARENT as i32);
                return GetSysColorBrush(COLOR_BTNFACE) as isize;
            }
            WM_DRAWITEM if w == START as usize && l != 0 => {
                let d = &*(l as *const DRAWITEMSTRUCT);
                let dc = d.hDC;
                let mut r = d.rcItem;
                let pressed = d.itemState & ODS_SELECTED != 0;
                let disabled = d.itemState & ODS_DISABLED != 0;
                DrawEdge(
                    dc,
                    &mut r,
                    if pressed { EDGE_SUNKEN } else { EDGE_RAISED },
                    BF_RECT | BF_ADJUST,
                );
                SetDCBrushColor(dc, if disabled { 0xeeeeee } else { GREEN });
                FillRect(dc, &r, GetStockObject(DC_BRUSH));
                let font = SelectObject(dc, SendMessageW(d.hwndItem, WM_GETFONT, 0, 0) as _);
                SetBkMode(dc, TRANSPARENT as i32);
                SetTextColor(dc, if disabled { GRAY } else { 0 });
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
                SelectObject(dc, font);
                return 1;
            }
            WM_NOTIFY if l != 0 && (*(l as *const NMHDR)).code == UDN_DELTAPOS => {
                let spin = &*(l as *const NMUPDOWN);
                let edit = SendMessageW(spin.hdr.hwndFrom, UDM_GETBUDDY, 0, 0) as HWND;
                let n = text(edit)
                    .replace(',', ".")
                    .parse::<f64>()
                    .unwrap_or_default();
                set(
                    edit,
                    &format!("{:.2}", (n - spin.iDelta as f64 * 0.05).max(0.)),
                );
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
        ensure!(
            video_common::load_system_dll("Msftedit.dll"),
            "Не удалось открыть Msftedit.dll"
        );
        let instance = GetModuleHandleW(null());
        let local = base.join("downloader.ico");
        let mut icon = null_mut();
        if local.is_file() {
            icon = LoadImageW(
                null_mut(),
                wide(&local.to_string_lossy()).as_ptr(),
                IMAGE_ICON,
                0,
                0,
                LR_LOADFROMFILE | LR_DEFAULTSIZE,
            );
        }
        if icon.is_null() {
            icon = LoadIconW(instance, 1 as _);
        }
        let class = wide(CLASS);
        let wc = WNDCLASSW {
            lpfnWndProc: Some(window_proc),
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
    pub fn new(parent: HWND, title: &str) -> Result<Self> {
        unsafe {
            let main = parent.is_null();
            let style = WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX;
            let mut work = RECT::default();
            SystemParametersInfoW(SPI_GETWORKAREA, 0, (&mut work as *mut RECT).cast(), 0);
            let mut center = work;
            let (width, height) = if main {
                let h = 807.min(work.bottom - work.top);
                let w = 830
                    + if h < 795 {
                        GetSystemMetrics(SM_CXVSCROLL)
                    } else {
                        0
                    };
                (w.min(work.right - work.left), h)
            } else {
                if IsIconic(parent) == 0 {
                    GetWindowRect(parent, &mut center);
                }
                let mut r = RECT {
                    right: 390,
                    bottom: 136,
                    ..Default::default()
                };
                AdjustWindowRect(&mut r, style, 0);
                (r.right - r.left, r.bottom - r.top)
            };
            let x = (center.left + center.right - width) / 2;
            let y = (center.top + center.bottom - height) / 2;
            let h = CreateWindowExW(
                0,
                wide(CLASS).as_ptr(),
                wide(title).as_ptr(),
                style,
                x,
                y,
                width,
                height,
                parent,
                null_mut(),
                GetModuleHandleW(null()),
                null(),
            );
            ensure!(
                !h.is_null(),
                "CreateWindow: {}",
                std::io::Error::last_os_error()
            );
            if main {
                for _ in 0..2 {
                    for (bar, extent) in [(SB_VERT, 757), (SB_HORZ, 812)] {
                        let mut rect = RECT::default();
                        GetClientRect(h, &mut rect);
                        let page = if bar == SB_VERT {
                            rect.bottom
                        } else {
                            rect.right
                        };
                        let info = SCROLLINFO {
                            cbSize: size_of::<SCROLLINFO>() as _,
                            fMask: SIF_PAGE | SIF_RANGE,
                            nMax: extent - 1,
                            nPage: page as u32,
                            ..Default::default()
                        };
                        SetScrollInfo(h, bar, &info, 1);
                    }
                }
            }
            Ok(Window(video_common::window::Window::from_handle(
                h,
                "Microsoft Sans Serif",
            )))
        }
    }
    pub fn title(&self, value: &str) {
        set(self.h, value)
    }
    pub fn highlight(&self, id: i32) {
        unsafe {
            let field = if id > 0 { self.id(id) } else { null_mut() };
            let old = SetWindowLongPtrW(self.h, GWLP_USERDATA, field as isize);
            if old != 0 {
                InvalidateRect(old as HWND, null(), 1);
            }
            if !field.is_null() {
                InvalidateRect(field, null(), 1);
                SetFocus(field);
            }
        }
    }
    pub fn edit(&self, id: i32, value: &str, x: i32, y: i32, w: i32) {
        let flags = ES_AUTOHSCROLL | if id == PASS { ES_PASSWORD } else { 0 };
        self.child(
            id,
            "EDIT",
            value,
            [x, y, w, 23],
            WS_TABSTOP | flags as u32,
            REG,
        );
    }
    pub fn check(&self, id: i32, label: &str, on: bool, rect: [i32; 4]) {
        self.child(
            id,
            "BUTTON",
            label,
            rect,
            WS_TABSTOP | BS_AUTOCHECKBOX as u32,
            REG,
        );
        self.send(id, BM_SETCHECK, on as usize, 0);
    }
    pub fn combo(&self, id: i32, items: &[&str], selected: usize, x: i32, y: i32, w: i32) {
        self.child(
            id,
            "COMBOBOX",
            "",
            [x, y, w, 240],
            WS_TABSTOP | WS_VSCROLL | CBS_DROPDOWNLIST as u32,
            REG,
        );
        for item in items {
            self.send(id, CB_ADDSTRING, 0, wide(item).as_ptr() as _);
        }
        self.send(id, CB_SETCURSEL, selected, 0);
    }
    pub fn choice(&self, id: i32, items: &[&str], value: &str, x: i32, y: i32, w: i32) {
        let mut options = items.to_vec();
        let index = if value.is_empty() {
            0
        } else {
            items
                .iter()
                .position(|v| v.eq_ignore_ascii_case(value))
                .unwrap_or_else(|| {
                    options.push(value);
                    items.len()
                })
        };
        self.combo(id, &options, index, x, y, w);
    }
    pub fn log_box(&self) {
        self.child(
            LOG,
            "RICHEDIT50W",
            "",
            [20, 440, 780, 220],
            WS_VSCROLL | WS_TABSTOP | (ES_MULTILINE | ES_READONLY | ES_AUTOVSCROLL) as u32,
            MONO,
        );
        self.send(LOG, EM_SETBKGNDCOLOR, 0, 0x1e1e1e);
        self.send(LOG, EM_SETLIMITTEXT, 0x7ffffffe, 0);
    }
    pub fn append(&self, line: &str, color: u32) {
        let fmt = CharFormat {
            size: size_of::<CharFormat>() as _,
            mask: 0x40000000,
            effects: 0,
            height: 0,
            offset: 0,
            color,
            charset: 0,
            family: 0,
            face: [0; 32],
        };
        // A text selection made while copying a log line must not redirect
        // later output into the middle of the log.
        self.send(LOG, EM_SETSEL, i32::MAX as usize, -1);
        self.send(LOG, EM_SETCHARFORMAT, 1, &fmt as *const _ as _);
        self.send(
            LOG,
            EM_REPLACESEL,
            0,
            wide(&format!("{line}\r\n")).as_ptr() as _,
        );
        self.send(LOG, EM_SCROLLCARET, 0, 0);
        self.send(LOG, WM_VSCROLL, SB_BOTTOM as usize, 0);
    }
    pub fn link(&self, label: &str, color: u32) {
        unsafe {
            SetWindowLongPtrW(self.id(LINK), GWLP_USERDATA, color as isize);
        }
        self.set(LINK, label);
    }
    pub fn clipboard(&self) -> String {
        unsafe {
            if OpenClipboard(self.h) == 0 {
                return String::new();
            }
            let handle = GetClipboardData(13);
            let mut s = String::new();
            if !handle.is_null() {
                let p = GlobalLock(handle);
                if !p.is_null() {
                    let buf = std::slice::from_raw_parts(p as *const u16, GlobalSize(handle) / 2);
                    s = String::from_utf16_lossy(buf.split(|c| *c == 0).next().unwrap_or(&[]));
                    GlobalUnlock(handle);
                }
            }
            CloseClipboard();
            s
        }
    }

    pub fn browse_file(&self) {
        unsafe {
            let filter = wide("Cookies (*.txt)\0*.txt\0All (*.*)\0*.*\0");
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
            if GetOpenFileNameW(&mut ofn) != 0 {
                self.set(
                    COOKIE_PATH,
                    String::from_utf16_lossy(&buf).trim_end_matches('\0'),
                )
            }
        }
    }
    pub fn browse_folder(&self) {
        self.choose_folder(FOLDER, None)
    }
    pub fn popup(&self, pos: isize, retry: bool, files: &[PathBuf]) -> usize {
        unsafe {
            let mut point = POINT {
                x: pos as i16 as i32,
                y: (pos >> 16) as i16 as i32,
            };
            if pos == -1 {
                GetCursorPos(&mut point);
            }
            let menu = CreatePopupMenu();
            if retry {
                AppendMenuW(
                    menu,
                    MF_STRING,
                    1,
                    wide("Загрузить этот ролик без проверки архива").as_ptr(),
                );
            }
            for (i, p) in files.iter().enumerate() {
                let name = p
                    .file_name()
                    .unwrap_or_default()
                    .to_string_lossy()
                    .replace('&', "&&");
                AppendMenuW(
                    menu,
                    MF_STRING,
                    i + 2,
                    wide(&format!("Показать в папке: {name}")).as_ptr(),
                );
            }
            let selected = TrackPopupMenu(
                menu,
                TPM_RETURNCMD | TPM_RIGHTBUTTON,
                point.x,
                point.y,
                0,
                self.h,
                null(),
            ) as usize;
            DestroyMenu(menu);
            selected
        }
    }
    pub fn hit(&self, pos: isize) -> isize {
        if pos == -1 {
            return self.send(QUEUE, LB_GETCURSEL, 0, 0);
        }
        let mut p = POINT {
            x: pos as i16 as i32,
            y: (pos >> 16) as i16 as i32,
        };
        unsafe {
            ScreenToClient(self.id(QUEUE), &mut p);
        }
        let index = self.send(
            QUEUE,
            LB_ITEMFROMPOINT,
            0,
            (p.y as isize) << 16 | p.x as isize,
        );
        let mut r = RECT::default();
        if index >> 16 != 0
            || self.send(QUEUE, LB_GETITEMRECT, index as usize, &mut r as *mut _ as _) < 0
            || p.y >= r.bottom
        {
            return -1;
        }
        index
    }
}
