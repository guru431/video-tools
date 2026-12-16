#![windows_subsystem = "windows"]
mod bundle;
mod config;
mod jobs;
mod plan;
mod process;
#[cfg(test)]
mod tests;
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
