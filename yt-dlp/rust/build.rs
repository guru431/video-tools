// Read only the preset data. No script is executed or shipped with the Rust GUI.
fn main() {
    let source = "../Downloading_from_YouTube_v22.ps1";
    println!("cargo:rerun-if-changed={source}");
    let script = std::fs::read_to_string(source).unwrap();
    let mut groups = Vec::new();
    let mut data = script.split_once("$formatPresets = @{").unwrap().1;
    while let Some((line, tail)) = data.trim_start().split_once('\n') {
        if line.starts_with('}') {
            break;
        }
        let name = line.split('"').nth(1).unwrap();
        let (values, rest) = tail.split_once(')').unwrap();
        groups.push((name, values));
        data = rest;
    }
    assert_eq!(groups.len(), 7);
    groups.insert(
        0,
        (
            "auto",
            data.split_once("$simpleBest = @(")
                .unwrap()
                .1
                .split_once(')')
                .unwrap()
                .0,
        ),
    );
    let names: Vec<_> = groups.iter().map(|g| g.0).collect();
    let presets: Vec<_> = groups
        .iter()
        .map(|g| {
            let values: Vec<_> = g.1.split('"').skip(1).step_by(2).collect();
            assert_eq!(values.len(), 7, "unexpected preset {}", g.0);
            values
        })
        .collect();
    let path = std::path::PathBuf::from(std::env::var_os("OUT_DIR").unwrap()).join("formats.rs");
    std::fs::write(path, format!(
        "pub const FORMATS: [&str;8] = {names:?};\npub const PRESETS: [[&str;7];8] = {presets:?};"
    )).unwrap();
}
