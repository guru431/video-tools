#![windows_subsystem = "windows"]
mod config;
mod jobs;
mod plan;
#[path = "../../../tools/rust/process.rs"]
mod process;
#[cfg(test)]
mod tests;
mod tools;
mod translate;
mod ui;
mod update;

fn wide(text: &str) -> Vec<u16> {
    text.encode_utf16().chain([0]).collect()
}

fn main() {
    if let Err(e) = ui::run() {
        ui::error(&format!("{e:#}"));
    }
}
