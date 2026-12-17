use std::{env, fs, path::PathBuf};

fn main() {
    // Share WinForms defaults without executing PowerShell or embedding a working INI.
    let gui = "../FFmpeg_Converter_run_win_v22.ps1";
    println!("cargo:rerun-if-changed={gui}");
    let mut defaults = String::new();
    for line in fs::read_to_string(gui)
        .unwrap()
        .lines()
        .filter(|l| l.starts_with("$_cfg_"))
    {
        let Some((_, args)) = line.split_once("Read-Config ") else {
            continue;
        };
        let fields: Vec<_> = args.split('"').collect();
        assert_eq!(fields.len(), 7, "unexpected Read-Config: {line}");
        defaults.push_str(&format!("[{}]\n{}={}\n", fields[3], fields[1], fields[5]));
    }
    assert!(defaults.contains("format_files_in="));
    fs::write(
        PathBuf::from(env::var_os("OUT_DIR").unwrap()).join("defaults.ini"),
        defaults,
    )
    .unwrap();
}
