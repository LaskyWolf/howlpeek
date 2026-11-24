// SPDX-License-Identifier: GPL-3.0-or-later
//! HowlPeek window. It stays running hidden after you close it, waiting for the next file
//! from the `howlpeek` launcher. A separate program, so the launcher never loads Qt.

mod ai;
mod app;
mod browse;
mod comic;
mod edit;
mod embedded;
mod convert;
mod desktop;
mod details;
mod files;
mod helpers;
mod media;
mod office;
mod model;
mod pdfedit;
mod sheet;
mod socket;
mod text;
mod tools;

use cxx_qt_lib::{QQmlApplicationEngine, QUrl};

/// The app was called QuickPeek: moves its settings, downloaded AI models and cache to the new names once,
/// so nothing is downloaded or set again. A folder that already exists under the new name is left alone.
fn move_old_folders() {
    let home = std::path::PathBuf::from(std::env::var_os("HOME").unwrap_or_default());
    let config = std::env::var_os("XDG_CONFIG_HOME").map(Into::into).unwrap_or_else(|| home.join(".config"));
    for base in [config.clone(), home.join(".local/share"), browse::cache_home()] {
        let (old, new) = (base.join("quickpeek"), base.join("howlpeek"));
        if old.is_dir() && !new.exists() {
            let _ = std::fs::rename(&old, &new);
        }
    }
    let conf = config.join("howlpeek");
    if !conf.join("howlpeek.conf").exists() {
        let _ = std::fs::rename(conf.join("quickpeek.conf"), conf.join("howlpeek.conf"));
    }
}

fn main() {
    move_old_folders();
    helpers::create_app(std::env::args().collect());
    let mut engine = QQmlApplicationEngine::new();
    if let Some(mut engine) = engine.as_mut() {
        helpers::block_network(engine.as_mut());
        helpers::add_pdf_pages(engine.as_mut());
        helpers::add_ai_overlay(engine.as_mut());
        helpers::add_edit_image(engine.as_mut());
        engine.load(&QUrl::from("qrc:/qt/qml/com/howlpeek/qml/Main.qml"));
    }
    // Exit without tearing anything down: worker threads (ffmpeg's decoders too) may still be running,
    // and exit() would free the C library's state under them. The window only quits on `howlpeek --quit`.
    let code = helpers::exec_app();
    unsafe extern "C" {
        fn _exit(code: i32) -> !;
    }
    unsafe { _exit(code) }
}
