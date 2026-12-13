// SPDX-License-Identifier: GPL-3.0-or-later
//! AI tools on pictures: pick a subject (Segment Anything 2.1, outlines sharpened by BiRefNet / ToonOut)
//! and find text (PaddleOCR). ONNX Runtime is loaded from the system at run time (onnxruntime-cpu);
//! the models are downloaded once into ~/.local/share/howlpeek/models.

mod models;
mod pixels;
mod subject;
mod text;

use crate::helpers;
use core::pin::Pin;
use cxx_qt::{CxxQtThread, CxxQtType, Threading};
use cxx_qt_lib::QString;
use models::{Res, free_memory, runtime, trim};
use pixels::Image;
use std::path::Path;
use std::sync::Arc;
use subject::{Mode, Part, Pick, Segmenter, Shown, cut_out, free_path, matte, work};

#[cxx_qt::bridge]
pub mod qobject {
    unsafe extern "C++" {
        include!("cxx-qt-lib/qstring.h");
        type QString = cxx_qt_lib::QString;
    }

    extern "RustQt" {
        /// `lines`: found text as JSON `[{text, x, y, w, h, block}]` in picture pixels, empty until read.
        /// `overlay`: revision of `image://aioverlay` (dimming and outline of the picked subject), 0 = none.
        /// `busy`: a model is reading the picture.
        #[qobject]
        #[qml_element]
        #[qproperty(QString, status)]
        #[qproperty(bool, busy)]
        #[qproperty(QString, lines)]
        #[qproperty(i32, overlay)]
        type ImageTools = super::ImageToolsRust;

        /// ONNX Runtime is installed.
        #[qinvokable]
        fn available(self: &ImageTools) -> bool;
        /// Forgets everything about the previous picture.
        #[qinvokable]
        fn reset(self: Pin<&mut ImageTools>);
        /// `picture` is what's shown; `path` the file, which keys the cached result.
        #[qinvokable]
        #[cxx_name = "readText"]
        fn read_text(self: Pin<&mut ImageTools>, picture: &QString, path: &QString);
        #[qinvokable]
        #[cxx_name = "startSubject"]
        fn start_subject(self: Pin<&mut ImageTools>, picture: &QString);
        #[qinvokable]
        #[cxx_name = "stopSubject"]
        fn stop_subject(self: Pin<&mut ImageTools>);
        /// `mode`: "new", "add", "remove" (a click at x, y in picture pixels), "reach" (slider moved) or "undo".
        /// `reach` -8..8: select less or more.
        #[qinvokable]
        fn pick(self: Pin<&mut ImageTools>, x: f64, y: f64, mode: &QString, reach: i32);
        #[qinvokable]
        #[cxx_name = "copySubject"]
        fn copy_subject(self: Pin<&mut ImageTools>);
        /// Saves the cut-out next to `path`.
        #[qinvokable]
        #[cxx_name = "saveSubject"]
        fn save_subject(self: Pin<&mut ImageTools>, path: &QString);
        #[qinvokable]
        #[cxx_name = "copyText"]
        fn copy_text(self: &ImageTools, text: &QString);
    }

    impl cxx_qt::Threading for ImageTools {}
}

const HINT: &str = "Click what to keep · Shift+click adds · Ctrl+click cuts away · Ctrl+Z undoes";

/// "`what`: `error`", the error cut to `max` characters.
fn failed(what: &str, error: &str, max: usize) -> QString {
    QString::from(format!("{what}: {}", error.chars().take(max).collect::<String>()).as_str())
}

// ---------------------------------------------------------------- the QML object

#[derive(Default)]
pub struct ImageToolsRust {
    status: QString,
    busy: bool,
    lines: QString,
    overlay: i32,
    generation: u64, // bumped by reset: results for an older picture are dropped
    reading: bool,
    loading: bool,
    segmenter: Option<Arc<Segmenter>>,
    edges: Option<Arc<Vec<f32>>>,
    parts: Vec<Arc<Part>>,
    history: Vec<Vec<Arc<Part>>>, // earlier `parts`, for Ctrl+Z
    pending: Vec<Pick>, // clicks waiting for the picture to be read, or for the previous click
    working: bool,
    active: bool, // subject picking is on
    bias: f32,
    mask: Option<Vec<f32>>,
}

impl Drop for ImageToolsRust {
    fn drop(&mut self) {
        self.segmenter = None;
        free_memory();
    }
}

type Thread = CxxQtThread<qobject::ImageTools>;

/// Runs `f` on the GUI thread, unless the picture changed meanwhile.
fn queue(thread: &Thread, generation: u64, f: impl FnOnce(Pin<&mut qobject::ImageTools>) + Send + 'static) {
    let _ = thread.queue(move |tools| {
        if tools.rust().generation == generation {
            f(tools);
        }
    });
}

/// Status text from a worker thread, shown while the picture is still the same.
fn reporter(thread: Thread, generation: u64) -> impl Fn(String) + Send + Sync + 'static {
    move |text| queue(&thread, generation, move |tools| tools.set_status(QString::from(text.as_str())))
}

/// Reads the picture for subject picking, then has the edge model study it. Worker thread.
fn load_subject(picture: &str, thread: Thread, generation: u64) {
    let report = reporter(thread.clone(), generation);
    let result = Image::read(picture).and_then(|image| Segmenter::new(image, &report)).map(Arc::new);
    let segmenter = result.as_ref().ok().cloned();
    queue(&thread, generation, move |tools| tools.segmenter_ready(result));
    // Meanwhile the edge model studies the picture; the outline sharpens when it's done
    let Some(segmenter) = segmenter else { return };
    let edges = matte(&segmenter.image, &report);
    drop(segmenter);
    trim(); // the edge model is up to 1 GB
    queue(&thread, generation, move |tools| tools.edges_ready(edges));
}

impl qobject::ImageTools {
    fn available(&self) -> bool {
        runtime().is_ok()
    }

    fn reset(mut self: Pin<&mut Self>) {
        let rust = self.as_mut().rust_mut().get_mut();
        rust.generation += 1;
        (rust.reading, rust.loading, rust.working, rust.active) = (false, false, false, false);
        (rust.segmenter, rust.edges, rust.mask) = (None, None, None);
        rust.parts.clear();
        rust.history.clear();
        rust.pending.clear();
        trim();
        self.as_mut().set_status(QString::default());
        self.as_mut().set_busy(false);
        self.as_mut().set_lines(QString::default());
        self.as_mut().set_overlay(0);
    }

    fn update_busy(mut self: Pin<&mut Self>) {
        let busy = self.rust().reading || self.rust().loading;
        self.as_mut().set_busy(busy);
    }

    fn read_text(mut self: Pin<&mut Self>, picture: &QString, path: &QString) {
        if !self.lines().is_empty() || self.rust().reading {
            return; // already read, or reading
        }
        self.as_mut().rust_mut().reading = true;
        self.as_mut().update_busy();
        self.as_mut().set_status(QString::from("Finding text…"));
        let (picture, path, thread, generation) = (picture.to_string(), path.to_string(), self.qt_thread(), self.rust().generation);
        std::thread::spawn(move || {
            let result = text::read_lines(&picture, &path, &reporter(thread.clone(), generation));
            queue(&thread, generation, move |tools| tools.text_read(result));
        });
    }

    fn text_read(mut self: Pin<&mut Self>, result: Res<String>) {
        self.as_mut().rust_mut().reading = false;
        self.as_mut().update_busy();
        let json = match result {
            Ok(json) => json,
            Err(e) => return self.set_status(failed("Text finding failed", &e, 100)),
        };
        let count = json.matches("\"block\"").count();
        self.as_mut().set_lines(QString::from(json.as_str()));
        let status = if count > 0 { format!("{count} lines found · click one to copy it") } else { "No text found".into() };
        self.as_mut().set_status(QString::from(status.as_str()));
    }

    fn start_subject(mut self: Pin<&mut Self>, picture: &QString) {
        self.as_mut().rust_mut().active = true;
        if self.rust().segmenter.is_some() {
            return self.set_status(QString::from(HINT));
        }
        if self.rust().loading {
            return;
        }
        self.as_mut().rust_mut().loading = true;
        self.as_mut().update_busy();
        self.as_mut().set_status(QString::from("Starting…"));
        let (picture, thread, generation) = (picture.to_string(), self.qt_thread(), self.rust().generation);
        std::thread::spawn(move || load_subject(&picture, thread, generation));
    }

    fn segmenter_ready(mut self: Pin<&mut Self>, result: Res<Arc<Segmenter>>) {
        self.as_mut().rust_mut().loading = false;
        self.as_mut().update_busy();
        match result {
            Ok(segmenter) => {
                self.as_mut().rust_mut().segmenter = Some(segmenter);
                self.as_mut().set_status(QString::from("Clicks work now · sharpening the edges…"));
                self.as_mut().next_pick();
            }
            Err(e) => self.as_mut().set_status(failed("Subject picking failed", &e, 100)),
        }
    }

    fn edges_ready(mut self: Pin<&mut Self>, edges: Res<Vec<f32>>) {
        let edges = match edges {
            Ok(edges) => edges,
            Err(e) => return self.set_status(failed("Edge sharpening failed, outlines stay rougher", &e, 80)),
        };
        self.as_mut().rust_mut().edges = Some(Arc::new(edges));
        self.as_mut().set_status(QString::from(HINT));
        if !self.rust().parts.is_empty() {
            let bias = self.rust().bias;
            self.as_mut().add_pick(Pick { x: 0.0, y: 0.0, mode: Mode::Reach, bias }); // redraw with sharp edges
        }
    }

    fn clear_subject(mut self: Pin<&mut Self>) {
        let rust = self.as_mut().rust_mut().get_mut();
        rust.parts.clear();
        rust.mask = None;
        self.as_mut().set_overlay(0);
    }

    fn stop_subject(mut self: Pin<&mut Self>) {
        self.as_mut().clear_subject();
        let rust = self.as_mut().rust_mut().get_mut();
        rust.pending.clear();
        rust.history.clear();
        rust.active = false;
        if !rust.reading {
            self.as_mut().set_status(QString::default());
        }
    }

    fn pick(mut self: Pin<&mut Self>, x: f64, y: f64, mode: &QString, reach: i32) {
        let Some(seg) = self.rust().segmenter.clone() else { return }; // still reading the picture: clicks made now are ignored
        let (mode, bias) = (Mode::parse(&mode.to_string()), reach as f32);
        self.as_mut().rust_mut().bias = bias;
        if mode.is_click() && !seg.contains(x, y) {
            return self.click_beside(mode);
        }
        self.as_mut().add_pick(Pick { x: x as f32, y: y as f32, mode, bias });
    }

    /// A new click beside the picture lets go of what's picked.
    fn click_beside(mut self: Pin<&mut Self>, mode: Mode) {
        if mode != Mode::New || self.rust().parts.is_empty() {
            return;
        }
        let parts = self.rust().parts.clone();
        self.as_mut().rust_mut().history.push(parts);
        self.as_mut().clear_subject();
    }

    /// Queues a click or slider move. Only the newest slider move waits, and a click drops it: the click
    /// redraws the mask anyway.
    fn add_pick(mut self: Pin<&mut Self>, pick: Pick) {
        let pending = &mut self.as_mut().rust_mut().get_mut().pending;
        if pick.mode == Mode::Reach || pick.mode.is_click() {
            pending.retain(|p| p.mode != Mode::Reach);
        }
        pending.push(pick);
        self.as_mut().next_pick();
    }

    /// Handles the oldest waiting click (or slider move), one at a time, off the GUI thread.
    fn next_pick(mut self: Pin<&mut Self>) {
        let Some((pick, seg)) = self.as_mut().take_pick() else { return };
        let rust = self.as_mut().rust_mut().get_mut();
        rust.working = true;
        let (parts, edges, generation) = (rust.parts.clone(), rust.edges.clone(), rust.generation);
        let thread = self.qt_thread();
        std::thread::spawn(move || {
            let result = work(&seg, parts, &pick, edges.as_deref().map(|e| &e[..]));
            queue(&thread, generation, move |mut tools| {
                tools.as_mut().rust_mut().working = false;
                tools.as_mut().show_subject(result, pick.mode);
                tools.as_mut().next_pick();
            });
        });
    }

    /// The oldest waiting pick to redraw the mask for, unless one is being worked on. Undo is done here.
    fn take_pick(mut self: Pin<&mut Self>) -> Option<(Pick, Arc<Segmenter>)> {
        loop {
            let rust = self.as_mut().rust_mut().get_mut();
            if rust.working || rust.pending.is_empty() {
                return None;
            }
            let seg = rust.segmenter.clone()?;
            let pick = rust.pending.remove(0);
            if pick.mode != Mode::Undo || self.as_mut().undo() {
                return Some((pick, seg));
            }
        }
    }

    /// Goes back to the previous picked objects. False when there is nothing to redraw.
    fn undo(mut self: Pin<&mut Self>) -> bool {
        let rust = self.as_mut().rust_mut().get_mut();
        let Some(parts) = rust.history.pop() else { return false };
        rust.parts = parts;
        if !rust.parts.is_empty() {
            return true;
        }
        self.as_mut().clear_subject();
        false
    }

    fn show_subject(mut self: Pin<&mut Self>, result: Res<(Vec<Arc<Part>>, Option<Shown>)>, mode: Mode) {
        let (parts, shown) = match result {
            Ok(result) => result,
            Err(e) => return self.set_status(failed("Subject picking failed", &e, 100)),
        };
        if !self.rust().active {
            return; // picking was switched off meanwhile
        }
        let rust = self.as_mut().rust_mut().get_mut();
        if mode.is_click() {
            let old = std::mem::take(&mut rust.parts);
            rust.history.push(old); // Ctrl+Z goes back here
            let extra = rust.history.len().saturating_sub(30);
            rust.history.drain(..extra);
        }
        let Some((mask, overlay)) = shown else { return self.clear_subject() };
        let (w, h) = self.rust().segmenter.as_ref().map_or((0, 0), |s| (s.image.w as i32, s.image.h as i32));
        helpers::set_ai_overlay(w, h, &overlay);
        let rust = self.as_mut().rust_mut().get_mut();
        rust.parts = parts;
        rust.mask = Some(mask);
        let revision = *self.overlay() + 1;
        self.as_mut().set_overlay(revision);
        self.as_mut().set_status(QString::from(HINT));
    }

    fn cut(&self) -> Option<(Vec<u32>, usize, usize)> {
        cut_out(&self.rust().segmenter.as_ref()?.image, self.rust().mask.as_ref()?)
    }

    fn copy_subject(mut self: Pin<&mut Self>) {
        if let Some((px, w, h)) = self.cut() {
            helpers::copy_image(w as i32, h as i32, &px);
            self.as_mut().set_status(QString::from("Subject copied"));
        }
    }

    fn save_subject(mut self: Pin<&mut Self>, path: &QString) {
        let Some((px, w, h)) = self.cut() else { return };
        let dst = free_path(Path::new(&path.to_string()));
        let status = if helpers::save_png(&dst.to_string_lossy(), w as i32, h as i32, &px) {
            format!("Saved {}", dst.file_name().unwrap_or_default().to_string_lossy())
        } else {
            "Couldn't write the PNG".into()
        };
        self.as_mut().set_status(QString::from(status.as_str()));
    }

    fn copy_text(&self, text: &QString) {
        helpers::copy_text(&text.to_string());
    }
}
