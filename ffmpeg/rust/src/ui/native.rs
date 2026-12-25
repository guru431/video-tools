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
    Graphics::{Gdi::*, GdiPlus as gp},
    System::{Com::*, LibraryLoader::*},
    UI::Controls::Dialogs::*,
};
const CLASS: &str = "VideoConverterR22";
pub const COLLAPSED: &str = "Дополнительные настройки (нажмите, чтобы развернуть)";
const EXPANDED: &str = "Дополнительные настройки (нажмите, чтобы свернуть)";
const SS_OWNERDRAW: u32 = 0x0d;
const SS_NOTIFY: u32 = 0x100;
pub const SEGOE: usize = 2;
pub const SMALL_UI: usize = 3;
pub const LARGE: usize = 4;
pub const START_FONT: usize = 5;
pub const STOP_FONT: usize = 6;
pub const MONO: usize = 7;
pub const BATCH_CLEAR: i32 = 13;
pub const BATCH_ALL: i32 = 14;
pub const BATCH_ACCEPT: i32 = 15;
pub const BATCH_LIST: i32 = 17;
const GRIP: i32 = 18;
const SANS: &str = "Microsoft Sans Serif";
const FORM_FONTS: &[(&str, i32, i32)] = &[
    (SANS, -11, 400),
    (SANS, -11, 700),
    ("Segoe UI", -12, 400),
    ("Segoe UI", -11, 400),
    (SANS, -12, 400),
    (SANS, -13, 700),
    (SANS, -15, 700),
    ("Consolas", -11, 400),
];

pub struct Graphics(usize);
impl Drop for Graphics {
    fn drop(&mut self) {
        unsafe { gp::GdiplusShutdown(self.0) }
    }
}

// WinForms' compatible text rendering uses GDI+ in point units. Native
// edits, combo boxes and the group captions use ordinary GDI instead.
fn draw_text(dc: HDC, id: i32, s: &[u16], r: RECT, ink: u32, horizontal: i32, vertical: i32) {
    if s.len() <= 1 {
        return;
    }
    let (face, size, style) = match id {
        VERSION | SELECTION | FILES | BROWSE_SRC | BROWSE_DST | RESULTS => ("Segoe UI", 9., 0),
        i if i == LABEL + DEST => ("Segoe UI", 9., 0),
        DOWNLOAD => (
            "Segoe UI",
            9.,
            if ink == 0xe16941 {
                gp::FontStyleUnderline
            } else {
                0
            },
        ),
        UPDATE => ("Segoe UI", 8., 0),
        START => (SANS, 10., gp::FontStyleBold),
        STOP => (SANS, 11., gp::FontStyleBold),
        DOCTOR | COMMAND_LABEL | STATUS => (SANS, 8., 0),
        CURRENT | TOTAL => (SANS, 9., 0),
        _ => (SANS, 8.25, 0),
    };
    let rect = gp::RectF {
        X: r.left as f32,
        Y: r.top as f32,
        Width: (r.right - r.left) as f32,
        Height: (r.bottom - r.top) as f32,
    };
    let argb = 0xff000000 | (ink & 255) << 16 | (ink & 0xff00) | ((ink >> 16) & 255);
    unsafe {
        let mut g = null_mut();
        let mut family = null_mut();
        let mut font = null_mut();
        let mut brush = null_mut();
        let mut fmt = null_mut();
        if gp::GdipCreateFromHDC(dc, &mut g) == 0
            && gp::GdipCreateFontFamilyFromName(wide(face).as_ptr(), null_mut(), &mut family) == 0
            && gp::GdipCreateFont(family, size, style, gp::UnitPoint, &mut font) == 0
            && gp::GdipCreateSolidFill(argb, &mut brush) == 0
            && gp::GdipCreateStringFormat(gp::StringFormatFlagsNoWrap, 0, &mut fmt) == 0
        {
            gp::GdipSetStringFormatAlign(fmt, horizontal);
            gp::GdipSetStringFormatLineAlign(fmt, vertical);
            gp::GdipDrawString(g, s.as_ptr(), -1, font, &rect, fmt, brush.cast());
        }
        if !fmt.is_null() {
            gp::GdipDeleteStringFormat(fmt);
        }
        if !brush.is_null() {
            gp::GdipDeleteBrush(brush.cast());
        }
        if !font.is_null() {
            gp::GdipDeleteFont(font);
        }
        if !family.is_null() {
            gp::GdipDeleteFontFamily(family);
        }
        if !g.is_null() {
            gp::GdipDeleteGraphics(g);
        }
    }
}

// Owner-drawn labels and buttons need a screen-compatible bitmap to retain
// subpixel smoothing when Windows asks them to paint to an offscreen DC.
fn draw_buffered_text(
    dc: HDC,
    id: i32,
    s: &[u16],
    r: RECT,
    ink: u32,
    horizontal: i32,
    vertical: i32,
) {
    if s.len() <= 1 {
        return;
    }
    unsafe {
        let w = r.right - r.left;
        let h = r.bottom - r.top;
        let screen = GetDC(null_mut());
        let memory = CreateCompatibleDC(screen);
        let bitmap = CreateCompatibleBitmap(screen, w, h);
        ReleaseDC(null_mut(), screen);
        let previous = SelectObject(memory, bitmap);
        if !previous.is_null() && BitBlt(memory, 0, 0, w, h, dc, r.left, r.top, SRCCOPY) != 0 {
            let rect = RECT {
                left: 0,
                top: 0,
                right: w,
                bottom: h,
            };
            draw_text(memory, id, s, rect, ink, horizontal, vertical);
            BitBlt(dc, r.left, r.top, w, h, memory, 0, 0, SRCCOPY);
        } else {
            draw_text(dc, id, s, r, ink, horizontal, vertical);
        }
        if !previous.is_null() {
            SelectObject(memory, previous);
        }
        DeleteObject(bitmap);
        DeleteDC(memory);
    }
}

// CheckedListBox has independent checks and a single highlighted row.
fn draw_file(d: &DRAWITEMSTRUCT) {
    if d.itemID == u32::MAX {
        return;
    }
    unsafe {
        let h = d.hwndItem;
        let dc = d.hDC;
        let mut r = d.rcItem;
        let idx = d.itemID as usize;
        let len = SendMessageW(h, LB_GETTEXTLEN, idx, 0);
        if len < 0 {
            return;
        }
        let mut s = vec![0u16; len as usize + 1];
        SendMessageW(h, LB_GETTEXT, idx, s.as_mut_ptr() as _);
        FillRect(dc, &r, GetSysColorBrush(COLOR_WINDOW));
        let checked = d.itemState & ODS_SELECTED != 0;
        let theme = OpenThemeData(h, wide("BUTTON").as_ptr());
        let mut box_rect = RECT {
            left: r.left + 1,
            top: r.top + 1,
            right: r.left + 14,
            bottom: r.top + 14,
        };
        if theme != 0 {
            let state = if checked {
                CBS_CHECKEDNORMAL
            } else {
                CBS_UNCHECKEDNORMAL
            };
            // WinForms composites the checkbox glyph twice, including its translucent edges.
            for _ in 0..2 {
                DrawThemeBackground(theme, dc, BP_CHECKBOX, state, &box_rect, null());
            }
            CloseThemeData(theme);
        } else {
            DrawFrameControl(
                dc,
                &mut box_rect,
                DFC_BUTTON,
                DFCS_BUTTONCHECK | if checked { DFCS_CHECKED } else { 0 },
            );
        }
        let active = GetWindowLongPtrW(h, GWLP_USERDATA) == idx as isize + 1;
        r.left += 16;
        if active {
            FillRect(dc, &r, GetSysColorBrush(COLOR_HIGHLIGHT));
        }
        let ink = GetSysColor(if active {
            COLOR_HIGHLIGHTTEXT
        } else {
            COLOR_WINDOWTEXT
        });
        draw_text(dc, 10, &s, r, ink, 0, 0);
        if active && d.itemState & ODS_FOCUS != 0 && d.itemState & ODS_NOFOCUSRECT == 0 {
            DrawFocusRect(dc, &r);
        }
    }
}

fn draw(d: &DRAWITEMSTRUCT) {
    if d.CtlType == ODT_LISTBOX {
        return draw_file(d);
    }
    unsafe {
        let id = d.CtlID as i32;
        let dc = d.hDC;
        let h = d.hwndItem;
        let old = SelectObject(dc, SendMessageW(h, WM_GETFONT, 0, 0) as _);
        let mut r = d.rcItem;
        let s = wide(&text(h));
        let color = GetWindowLongPtrW(h, GWLP_USERDATA);
        let mut ink = if color == 0 {
            GetSysColor(COLOR_WINDOWTEXT)
        } else {
            (color - 1) as u32
        };
        SetBkMode(dc, TRANSPARENT as i32);
        FillRect(dc, &r, GetSysColorBrush(COLOR_BTNFACE));
        if d.CtlType == ODT_BUTTON {
            let disabled = d.itemState & ODS_DISABLED != 0;
            let state = if disabled {
                PBS_DISABLED
            } else if d.itemState & ODS_SELECTED != 0 {
                PBS_PRESSED
            } else if d.itemState & ODS_FOCUS != 0 {
                PBS_DEFAULTED
            } else {
                PBS_NORMAL
            };
            let theme = OpenThemeData(h, wide("BUTTON").as_ptr());
            if theme != 0 {
                DrawThemeBackground(theme, dc, BP_PUSHBUTTON, state, &r, null());
                CloseThemeData(theme);
            } else {
                DrawFrameControl(dc, &mut r, DFC_BUTTON, DFCS_BUTTONPUSH);
            }
            if id == START {
                let mut inside = r;
                InflateRect(&mut inside, -4, -4);
                SetDCBrushColor(dc, 0x90ee90);
                FillRect(dc, &inside, GetStockObject(DC_BRUSH));
            }
            if id == STOP {
                ink = 0x00008b
            }
            // ButtonBase rounds its centred text box to whole pixels before drawing.
            let dx = i32::from(matches!(
                id,
                START | PROFILE | DOCTOR | 11 | BATCH_CLEAR | BATCH_ALL
            ));
            let dy = if matches!(id, START | STOP | ESTIMATE | PROFILE) {
                -1
            } else {
                0
            };
            OffsetRect(&mut r, dx, dy);
            if disabled {
                let mut shadow = r;
                OffsetRect(&mut shadow, 1, 1);
                draw_buffered_text(dc, id, &s, shadow, GetSysColor(COLOR_BTNHIGHLIGHT), 1, 1);
                ink = GetSysColor(COLOR_BTNSHADOW);
            }
            if d.itemState & ODS_FOCUS != 0 && d.itemState & ODS_NOFOCUSRECT == 0 {
                let mut focus = r;
                InflateRect(&mut focus, -3, -3);
                DrawFocusRect(dc, &focus);
            }
            draw_buffered_text(dc, id, &s, r, ink, 1, 1);
        } else {
            if matches!(id, OPTIONS..=PROGRESS_BOX | MORE) {
                let mut border = r;
                border.top += 6;
                let theme = OpenThemeData(h, wide("BUTTON").as_ptr());
                if theme != 0 {
                    DrawThemeBackground(theme, dc, BP_GROUPBOX, GBS_NORMAL, &border, null());
                    CloseThemeData(theme);
                } else {
                    DrawEdge(dc, &mut border, EDGE_ETCHED, BF_RECT);
                }
                r.left += 9;
                let mut size = SIZE::default();
                GetTextExtentPoint32W(dc, s.as_ptr(), (s.len() - 1) as i32, &mut size);
                let bg = RECT {
                    left: r.left - 2,
                    top: 0,
                    right: r.left + size.cx + 2,
                    bottom: size.cy,
                };
                FillRect(dc, &bg, GetSysColorBrush(COLOR_BTNFACE));
                SetTextColor(dc, ink);
                DrawTextW(
                    dc,
                    s.as_ptr(),
                    -1,
                    &mut r,
                    DT_LEFT | DT_NOPREFIX | DT_SINGLELINE | DT_NOCLIP,
                );
            } else {
                draw_buffered_text(dc, id, &s, r, ink, 0, 0);
            }
        }
        SelectObject(dc, old);
    }
}

fn popup(h: HWND, pos: isize) {
    unsafe {
        let menu = CreatePopupMenu();
        if menu.is_null() {
            return;
        }
        for (id, title) in [
            (LOG, "Журнал обработки…\tCtrl+L"),
            (RESTORE, "Восстановить TXT из JSON…"),
            (PATHS, "Пути к FFmpeg и журналу…"),
        ] {
            AppendMenuW(menu, MF_STRING, id as usize, wide(title).as_ptr());
        }
        let (x, y) = if pos == -1 {
            let mut r = RECT::default();
            GetWindowRect(h, &mut r);
            ((r.left + r.right) / 2, (r.top + r.bottom) / 2)
        } else {
            (pos as i16 as i32, (pos >> 16) as i16 as i32)
        };
        let id = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, x, y, 0, h, null());
        DestroyMenu(menu);
        if id != 0 {
            PostMessageW(h, ACTION, id as usize, 0);
        }
    }
}

unsafe extern "system" fn proc(h: HWND, msg: u32, w: usize, l: isize) -> isize {
    unsafe {
        match msg {
            WM_COMMAND => {
                let code = (w >> 16) as u32;
                if code == LBN_SELCHANGE && w & 65535 == BATCH_LIST as usize && l != 0 {
                    let list = l as HWND;
                    SetWindowLongPtrW(
                        list,
                        GWLP_USERDATA,
                        SendMessageW(list, LB_GETCARETINDEX, 0, 0) + 1,
                    );
                    InvalidateRect(list, null(), 0);
                }
                // CBN_SELCHANGE and LBN_SELCHANGE share the same notification value.
                if matches!(code, BN_CLICKED | CBN_SELCHANGE | EN_CHANGE) {
                    PostMessageW(GetAncestor(h, GA_ROOT), ACTION, w & 65535, code as isize);
                }
            }
            WM_CLOSE => {
                PostMessageW(h, CLOSED, 0, 0);
            }
            WM_SIZE if !GetDlgItem(h, GRIP).is_null() => {
                let grip = GetDlgItem(h, GRIP);
                ShowWindow(
                    grip,
                    if w == SIZE_MAXIMIZED as usize {
                        SW_HIDE
                    } else {
                        SW_SHOWNA
                    },
                );
                MoveWindow(
                    grip,
                    (l as u16 as i32) - 15,
                    ((l >> 16) as u16 as i32) - 16,
                    16,
                    16,
                    1,
                );
            }
            WM_VSCROLL | WM_HSCROLL if l == 0 => scroll(
                h,
                if msg == WM_VSCROLL { SB_VERT } else { SB_HORZ },
                (w & 65535) as i32,
                (w >> 16) as i32,
            ),
            WM_MOUSEWHEEL => {
                let panel = GetDlgItem(h, PANEL);
                scroll(
                    if panel.is_null() { h } else { panel },
                    SB_VERT,
                    if (w >> 16) as i16 > 0 {
                        SB_LINEUP
                    } else {
                        SB_LINEDOWN
                    },
                    0,
                );
            }
            WM_NOTIFY if l != 0 && (*(l as *const NMHDR)).code == NM_CUSTOMDRAW => {
                let d = &*(l as *const NMCUSTOMDRAW);
                let hwnd = d.hdr.hwndFrom;
                let id = d.hdr.idFrom as i32;
                if matches!(id,MERGE..=AUDIO|OVERWRITE..=ASPECT|SILENT|REMOTE|ASR|DIAR|KEEP_EXT|SPEED|THREADS)
                {
                    if d.dwDrawStage == CDDS_PREPAINT {
                        return CDRF_NOTIFYPOSTPAINT as isize;
                    }
                    if d.dwDrawStage == CDDS_POSTPAINT {
                        let mut r = d.rc;
                        r.left += 15;
                        FillRect(d.hdc, &r, GetSysColorBrush(COLOR_BTNFACE));
                        OffsetRect(&mut r, 0, -1);
                        let label = wide(&text(hwnd));
                        let mut ink = GetSysColor(COLOR_WINDOWTEXT);
                        if IsWindowEnabled(hwnd) == 0 {
                            let mut shadow = r;
                            OffsetRect(&mut shadow, 1, 1);
                            draw_text(
                                d.hdc,
                                id,
                                &label,
                                shadow,
                                GetSysColor(COLOR_BTNHIGHLIGHT),
                                0,
                                1,
                            );
                            ink = GetSysColor(COLOR_BTNSHADOW);
                        }
                        draw_text(d.hdc, id, &label, r, ink, 0, 1);
                    }
                }
            }
            WM_MEASUREITEM
                if l != 0 && (*(l as *const MEASUREITEMSTRUCT)).CtlType == ODT_LISTBOX =>
            {
                (*(l as *mut MEASUREITEMSTRUCT)).itemHeight = 15;
                return 1;
            }
            WM_DRAWITEM if l != 0 => {
                draw(&*(l as *const DRAWITEMSTRUCT));
                return 1;
            }
            WM_CONTEXTMENU if !GetDlgItem(GetAncestor(h, GA_ROOT), PANEL).is_null() => {
                popup(GetAncestor(h, GA_ROOT), l)
            }
            WM_SETCURSOR
                if w != 0
                    && GetDlgCtrlID(w as HWND) == DOWNLOAD
                    && GetWindowLongPtrW(w as HWND, GWLP_USERDATA) == 0xe16941 + 1 =>
            {
                SetCursor(LoadCursorW(null_mut(), IDC_HAND));
                return 1;
            }
            _ => return DefWindowProcW(h, msg, w, l),
        }
    }
    0
}

fn work_area(h: HWND) -> RECT {
    unsafe {
        let mut info = MONITORINFO {
            cbSize: size_of::<MONITORINFO>() as _,
            ..Default::default()
        };
        if GetMonitorInfoW(MonitorFromWindow(h, MONITOR_DEFAULTTONEAREST), &mut info) != 0 {
            return info.rcWork;
        }
        let mut area = RECT::default();
        SystemParametersInfoW(SPI_GETWORKAREA, 0, (&mut area as *mut RECT).cast(), 0);
        area
    }
}

pub fn panel(top: &Window) -> Result<Window> {
    unsafe {
        let h = CreateWindowExW(
            WS_EX_CONTROLPARENT,
            wide(CLASS).as_ptr(),
            null(),
            WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN | WS_CLIPSIBLINGS,
            10,
            36,
            800,
            957,
            top.h,
            PANEL as _,
            GetModuleHandleW(null()),
            null(),
        );
        ensure!(!h.is_null(), "Не удалось создать панель настроек");
        Ok(Window(video_common::window::Window::with_fonts(
            h, FORM_FONTS,
        )))
    }
}

fn scroll_range(h: HWND, width: i32, height: i32) {
    unsafe {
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
    }
}

pub fn layout(top: &Window, w: &Window, expanded: bool) {
    unsafe {
        let d = if expanded { 80 } else { 0 };
        let area = work_area(top.h);
        let mut r = RECT::default();
        GetWindowRect(top.h, &mut r);
        let height = (1022 + d).min(area.bottom - area.top);
        let width = (820
            + if height < 1022 + d {
                GetSystemMetrics(SM_CXVSCROLL)
            } else {
                0
            })
        .min(area.right - area.left);
        let x = r.left.min(area.right - width).max(area.left);
        let y = r.top.min(area.bottom - height).max(area.top);
        let prev = GetScrollPos(w.h, SB_VERT);
        scroll(w.h, SB_VERT, SB_TOP, 0);
        scroll(w.h, SB_HORZ, SB_LEFT, 0);
        SetWindowPos(
            top.h,
            null_mut(),
            x,
            y,
            width,
            height,
            SWP_NOZORDER | SWP_NOACTIVATE,
        );
        GetClientRect(top.h, &mut r);
        MoveWindow(w.h, 10, 36, r.right - 14, r.bottom - 36, 0);
        w.set(MORE, if expanded { EXPANDED } else { COLLAPSED });
        MoveWindow(w.id(MORE), 10, 702, 770, 18 + d, 0);
        for id in [KEEP_EXT, LABEL + FORMATS, FORMATS, LABEL + STYLE, STYLE] {
            w.visible(id, expanded)
        }
        for (id, base) in [
            (RESULTS, 724),
            (START, 724),
            (STOP, 724),
            (DOCTOR, 724),
            (PROGRESS_BOX, 758),
            (CURRENT, 776),
            (PROGRESS, 796),
            (TOTAL, 818),
            (OVERALL, 838),
            (STATUS, 862),
            (COMMAND_LABEL, 882),
            (COMMAND, 880),
        ] {
            let control = w.id(id);
            GetWindowRect(control, &mut r);
            let mut pt = POINT {
                x: r.left,
                y: r.top,
            };
            ScreenToClient(w.h, &mut pt);
            SetWindowPos(
                control,
                null_mut(),
                pt.x,
                base + d,
                0,
                0,
                SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE,
            );
        }
        scroll_range(w.h, 780, 926 + d);
        if prev > 0 {
            scroll(w.h, SB_VERT, SB_THUMBPOSITION, prev)
        }
        RedrawWindow(
            top.h,
            null(),
            null_mut(),
            RDW_INVALIDATE | RDW_ERASE | RDW_ALLCHILDREN,
        );
    }
}

pub fn init(base: &Path) -> Result<Graphics> {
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
        let mut token = 0;
        let input = gp::GdiplusStartupInput {
            GdiplusVersion: 1,
            ..Default::default()
        };
        ensure!(
            gp::GdiplusStartup(&mut token, &input, null_mut()) == 0,
            "Не удалось запустить GDI+"
        );
        Ok(Graphics(token))
    }
}

impl Window {
    pub fn new(parent: HWND, title: &str, width: i32, height: i32) -> Result<Self> {
        unsafe {
            let main = parent.is_null();
            let owner = if main {
                null_mut()
            } else {
                GetAncestor(parent, GA_ROOT)
            };
            let work = work_area(owner);
            let mut center = work;
            if !main {
                GetWindowRect(owner, &mut center);
            }
            let profile = title == PROFILE_TITLE;
            let style = WS_CAPTION
                | WS_SYSMENU
                | WS_MINIMIZEBOX
                | WS_CLIPCHILDREN
                | WS_CLIPSIBLINGS
                | if profile {
                    WS_THICKFRAME | WS_MAXIMIZEBOX
                } else {
                    0
                };
            let ex = WS_EX_CONTROLPARENT
                | WS_EX_APPWINDOW
                | if profile { 0 } else { WS_EX_DLGMODALFRAME };
            let mut bounds = RECT {
                right: width,
                bottom: height,
                ..Default::default()
            };
            if !main {
                AdjustWindowRectEx(&mut bounds, style, 0, ex);
            }
            let ysize = (bounds.bottom - bounds.top).min(work.bottom - work.top);
            let xsize = (bounds.right - bounds.left
                + if ysize < bounds.bottom - bounds.top {
                    GetSystemMetrics(SM_CXVSCROLL)
                } else {
                    0
                })
            .min(work.right - work.left);
            let h = CreateWindowExW(
                ex,
                wide(CLASS).as_ptr(),
                wide(title).as_ptr(),
                style,
                ((center.left + center.right - xsize) / 2).clamp(work.left, work.right - xsize),
                ((center.top + center.bottom - ysize) / 2).clamp(work.top, work.bottom - ysize),
                xsize,
                ysize,
                owner,
                null_mut(),
                GetModuleHandleW(null()),
                null(),
            );
            ensure!(
                !h.is_null(),
                "Не удалось открыть окно: {}",
                std::io::Error::last_os_error()
            );
            if !main {
                scroll_range(h, width, height);
            }
            let w = if main || profile || title == BATCH_TITLE {
                Window(video_common::window::Window::with_fonts(h, FORM_FONTS))
            } else {
                Window(video_common::window::Window::from_handle(h, SANS))
            };
            if profile {
                w.child(
                    GRIP,
                    "SCROLLBAR",
                    "",
                    [width - 15, height - 16, 16, 16],
                    SBS_SIZEGRIP as u32,
                    REG,
                );
            }
            Ok(w)
        }
    }
    pub fn caption(&self, id: i32, s: &str, rect: [i32; 4], font: usize) {
        let flags = SS_OWNERDRAW
            | WS_CLIPSIBLINGS
            | if matches!(id, DOWNLOAD | MORE) {
                SS_NOTIFY
            } else {
                0
            };
        self.child(id, "STATIC", s, rect, flags, font);
    }
    pub fn color(&self, id: i32, rgb: u32) {
        unsafe {
            let h = self.id(id);
            if SetWindowLongPtrW(h, GWLP_USERDATA, rgb as isize + 1) != rgb as isize + 1 {
                InvalidateRect(h, null(), 1);
            }
        }
    }
    pub fn group(&self, id: i32, label: &str, y: i32, height: i32) {
        self.caption(id, label, [10, y, 770, height], BOLD);
        unsafe {
            SetWindowPos(
                self.id(id),
                HWND_BOTTOM,
                0,
                0,
                0,
                0,
                SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE,
            );
        }
    }
    pub fn push(&self, id: i32, s: &str, rect: [i32; 4], font: usize) {
        self.child(
            id,
            "BUTTON",
            s,
            rect,
            WS_TABSTOP | BS_OWNERDRAW as u32,
            font,
        );
    }
    pub fn edit(&self, id: i32, s: &str, x: i32, y: i32, w: i32) {
        let flags = ES_AUTOHSCROLL
            | ES_AUTOVSCROLL
            | if matches!(id, KEY | ASR_KEY) {
                ES_PASSWORD
            } else {
                0
            };
        let (height, font) = if matches!(id, SRC | DEST) {
            (23, SEGOE)
        } else {
            (20, REG)
        };
        self.child(
            id,
            "EDIT",
            s,
            [x, y, w, height],
            WS_TABSTOP | flags as u32,
            font,
        );
        if matches!(id, SRC | DEST) {
            self.send(id, EM_SETMARGINS, 3, 0);
        }
    }
    pub fn mark(&self, id: i32, on: bool) {
        self.send(id, BM_SETCHECK, on as usize, 0);
    }
    pub fn check(&self, id: i32, s: &str, on: bool, rect: [i32; 4]) {
        self.child(
            id,
            "BUTTON",
            s,
            rect,
            WS_TABSTOP | BS_AUTOCHECKBOX as u32,
            REG,
        );
        self.mark(id, on);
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
        let value = items.iter().find(|s| {
            s.eq_ignore_ascii_case(v)
                || s.split_ascii_whitespace()
                    .next()
                    .is_some_and(|head| head.eq_ignore_ascii_case(v))
        });
        if v.is_empty() {
            self.send(id, CB_SETCURSEL, usize::MAX, 0);
        } else if let Some(item) = value {
            self.choose(id, item)
        } else if (matches!(id, PRESET | TUNE | RC)
            || [ACODEC, CHANNELS, VCODEC, ROTATE, SUB, CONTAINER].contains(&(id - 1)))
            && !v.contains(' ')
        {
            self.choose(id, &format!("{v} - из config.ini"))
        } else {
            self.choose(id, v)
        }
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
            WS_TABSTOP | WS_VSCROLL | CBS_AUTOHSCROLL as u32 | style as u32,
            REG,
        );
        self.items(id, items, v);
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
            let owner = GetAncestor(parent.h, GA_ROOT);
            EnableWindow(owner, 0);
            self.show();
            self.focus(if self.id(BATCH_LIST).is_null() {
                10
            } else {
                BATCH_LIST
            });
            let mut msg = MSG::default();
            while GetMessageW(&mut msg, null_mut(), 0, 0) > 0 {
                if msg.hwnd == self.h && msg.message == CLOSED {
                    break;
                }
                if msg.hwnd == self.h && msg.message == WM_TIMER {
                    let _ = handle(0);
                } else if msg.hwnd == self.h && msg.message == ACTION {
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
            EnableWindow(owner, 1);
            SetActiveWindow(owner);
        }
        Ok(())
    }
}
