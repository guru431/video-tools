use crate::wide;
use std::{ffi::c_void, ptr::null_mut};
use windows_sys::{
    Win32::{Foundation::HWND, System::Com::*, UI::Shell::*},
    core::GUID,
};

// IFileOpenDialog inherits IModalWindow and IFileDialog. Keep the unused
// slots in SDK order, using only the prefix through IFileDialog::GetResult.
type Ptr = *mut c_void;
#[repr(C)]
struct Unknown {
    query: Ptr,
    add_ref: Ptr,
    release: unsafe extern "system" fn(Ptr) -> u32,
}
#[repr(C)]
struct Dialog {
    unknown: Unknown,
    show: unsafe extern "system" fn(Ptr, HWND) -> i32,
    file_types_and_events: [Ptr; 5],
    options: unsafe extern "system" fn(Ptr, u32) -> i32,
    get_options_and_default: [Ptr; 2],
    set_folder: unsafe extern "system" fn(Ptr, Ptr) -> i32,
    folder_selection_and_name: [Ptr; 4],
    title: unsafe extern "system" fn(Ptr, *const u16) -> i32,
    labels: [Ptr; 2],
    result: unsafe extern "system" fn(Ptr, *mut Ptr) -> i32,
}
#[repr(C)]
struct Item {
    unknown: Unknown,
    bind_and_parent: [Ptr; 2],
    display: unsafe extern "system" fn(Ptr, SIGDN, *mut *mut u16) -> i32,
}

struct ComPtr(Ptr);
impl Drop for ComPtr {
    fn drop(&mut self) {
        unsafe {
            ((**self.0.cast::<*const Unknown>()).release)(self.0);
        }
    }
}

// None means initialization failed and the classic browser can be used.
// Some("") means the user cancelled the modern picker.
pub(super) fn choose(owner: HWND, initial: &str, title: Option<&str>) -> Option<String> {
    const DIALOG: GUID = GUID::from_u128(0xd57c7288_d4ad_4768_be02_9d969532d960);
    const ITEM: GUID = GUID::from_u128(0x43826d1e_e718_42ee_bc55_a1e261c37bfe);
    unsafe {
        let mut p = null_mut();
        if CoCreateInstance(
            &FileOpenDialog,
            null_mut(),
            CLSCTX_INPROC_SERVER,
            &DIALOG,
            &mut p,
        ) < 0
        {
            return None;
        }
        let dialog = ComPtr(p);
        let v = &**dialog.0.cast::<*const Dialog>();
        if (v.options)(p, FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM | FOS_NOCHANGEDIR) < 0 {
            return None;
        }
        if let Some(label) = title {
            (v.title)(p, wide(label).as_ptr());
        }
        let mut entry = null_mut();
        if !initial.is_empty()
            && SHCreateItemFromParsingName(wide(initial).as_ptr(), null_mut(), &ITEM, &mut entry)
                >= 0
        {
            let item = ComPtr(entry);
            (v.set_folder)(p, item.0);
        }
        if (v.show)(p, owner) < 0 {
            return Some(String::new());
        }
        if (v.result)(p, &mut entry) < 0 {
            return None;
        }
        let item = ComPtr(entry);
        let mut name = null_mut();
        if ((**item.0.cast::<*const Item>()).display)(item.0, SIGDN_FILESYSPATH, &mut name) < 0 {
            return None;
        }
        let mut len = 0;
        while *name.add(len) != 0 {
            len += 1
        }
        let path = String::from_utf16_lossy(std::slice::from_raw_parts(name, len));
        CoTaskMemFree(name.cast());
        Some(path)
    }
}
