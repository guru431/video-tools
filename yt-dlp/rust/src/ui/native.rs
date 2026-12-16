use super::*;
use std::ptr::null;
use windows_sys::Win32::{
    Graphics::Gdi::*,
    System::{Com::*, DataExchange::*, LibraryLoader::*, Memory::*},
    UI::{Controls::Dialogs::*, Shell::*},
};
pub const ACTION: u32 = WM_APP + 1;
pub const MENU: u32 = WM_APP + 2;
pub const CLOSED: u32 = WM_APP + 3;
pub const REG: usize = 0;
pub const BOLD: usize = 1;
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

fn text(hwnd: HWND) -> String {
    unsafe {
        let mut buf = vec![0; GetWindowTextLengthW(hwnd) as usize + 1];
        let n = GetWindowTextW(hwnd, buf.as_mut_ptr(), buf.len() as i32);
        String::from_utf16_lossy(&buf[..n as usize])
    }
}
fn set(hwnd: HWND, s: &str) {
    unsafe {
        SetWindowTextW(hwnd, wide(s).as_ptr());
    }
}

fn scroll(h: HWND, bar: i32, code: i32, pos: i32) {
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
                    &format!("{:.2}", (n - spin.iDelta as f64 * 0.05).clamp(0., 100.)),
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
            !LoadLibraryW(wide("Msftedit.dll").as_ptr()).is_null(),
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

pub struct Window {
    pub h: HWND,
    fonts: [HFONT; 5],
    tips: Vec<Vec<u16>>,
}
impl Drop for Window {
    fn drop(&mut self) {
        unsafe {
            DestroyWindow(self.h);
            for font in self.fonts {
                DeleteObject(font);
            }
        }
    }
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
            let fonts = [
                (-13, 400, false),
                (-13, 700, false),
                (-12, 400, true),
                (-11, 400, false),
                (-11, 400, true),
            ]
            .map(|(height, weight, mono)| {
                let name = if mono {
                    "Consolas"
                } else {
                    "Microsoft Sans Serif"
                };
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
            });
            Ok(Self {
                h,
                fonts,
                tips: Vec::new(),
            })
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
    pub fn title(&self, value: &str) {
        set(self.h, value)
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
    pub fn index(&self, id: i32) -> usize {
        self.send(id, CB_GETCURSEL, 0, 0).max(0) as usize
    }
    pub fn minimized(&self) -> bool {
        unsafe { IsIconic(self.h) != 0 }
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
        unsafe extern "system" fn select(h: HWND, msg: u32, _p: isize, data: isize) -> i32 {
            if msg == BFFM_INITIALIZED {
                unsafe {
                    SendMessageW(h, BFFM_SETSELECTIONW, 1, data);
                }
            }
            0
        }
        unsafe {
            let path = wide(&self.get(FOLDER));
            let info = BROWSEINFOW {
                hwndOwner: self.h,
                ulFlags: BIF_RETURNONLYFSDIRS | BIF_NEWDIALOGSTYLE | BIF_EDITBOX,
                lpfn: Some(select),
                lParam: path.as_ptr() as _,
                ..Default::default()
            };
            let item = SHBrowseForFolderW(&info);
            if !item.is_null() {
                let mut buf = [0u16; 260];
                if SHGetPathFromIDListW(item, buf.as_mut_ptr()) != 0 {
                    self.set(
                        FOLDER,
                        String::from_utf16_lossy(&buf).trim_end_matches('\0'),
                    );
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
