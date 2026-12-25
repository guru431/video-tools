#![windows_subsystem = "windows"]
mod config;
mod jobs;
mod plan;
use video_common::{process, wide};
#[cfg(test)]
mod tests;
mod tools;
mod translate;
mod ui;
mod update;

fn main() {
    if let Err(e) = ui::run() {
        ui::error(&format!("{e:#}"));
    }
}
