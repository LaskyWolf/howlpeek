// SPDX-License-Identifier: GPL-3.0-or-later
//! Backend of the image editor (ImageEditor.qml). Every edit makes a new picture in memory; undo and redo
//! step through them, and nothing touches the file until you save. The picture shown is served to QML
//! as image://editimage/REVISION.

use crate::helpers::{self, Pixels};
use core::pin::Pin;
use cxx_qt::CxxQtType;
use cxx_qt_lib::QString;

#[cxx_qt::bridge]
pub mod qobject {
    unsafe extern "C++" {
        include!("cxx-qt-lib/qstring.h");
        type QString = cxx_qt_lib::QString;
    }

    extern "RustQt" {
        #[qobject]
        #[qml_element]
        #[qproperty(i32, revision)] // changes with the picture shown: the image:// URL ends with it
        #[qproperty(i32, width)]
        #[qproperty(i32, height)]
        #[qproperty(bool, can_undo, cxx_name = "canUndo")]
        #[qproperty(bool, can_redo, cxx_name = "canRedo")]
        #[qproperty(bool, dirty)] // edits since the last save
        type ImageEdit = super::ImageEditRust;

        /// Reads the picture upright; false when Qt can't read it.
        #[qinvokable]
        fn load(self: Pin<&mut ImageEdit>, path: &QString) -> bool;
        #[qinvokable]
        fn undo(self: Pin<&mut ImageEdit>);
        #[qinvokable]
        fn redo(self: Pin<&mut ImageEdit>);
        /// Quarter turns: 1 clockwise, -1 counterclockwise.
        #[qinvokable]
        fn rotate(self: Pin<&mut ImageEdit>, quarters: i32);
        #[qinvokable]
        fn mirror(self: Pin<&mut ImageEdit>);
        #[qinvokable]
        fn flip(self: Pin<&mut ImageEdit>);
        #[qinvokable]
        fn crop(self: Pin<&mut ImageEdit>, x: i32, y: i32, width: i32, height: i32);
        #[qinvokable]
        fn straighten(self: Pin<&mut ImageEdit>, degrees: f64);
        #[qinvokable]
        fn resize(self: Pin<&mut ImageEdit>, width: i32, height: i32);
        /// Shows the adjustment on a small copy, without making it an edit: for a slider being dragged.
        #[qinvokable]
        #[cxx_name = "previewAdjust"]
        fn preview_adjust(self: Pin<&mut ImageEdit>, brightness: f64, contrast: f64, saturation: f64, gamma: f64);
        #[qinvokable]
        fn adjust(self: Pin<&mut ImageEdit>, brightness: f64, contrast: f64, saturation: f64, gamma: f64);
        /// Shows the current picture again, after a preview.
        #[qinvokable]
        #[cxx_name = "showCurrent"]
        fn show_current(self: Pin<&mut ImageEdit>);
        /// Takes the red out of eyes inside the ellipse fitting this rectangle.
        #[qinvokable]
        #[cxx_name = "redEye"]
        fn red_eye(self: Pin<&mut ImageEdit>, x: i32, y: i32, width: i32, height: i32);
        #[qinvokable]
        fn annotate(self: Pin<&mut ImageEdit>, json: &QString);
        /// Saves the picture as `path`; the error, or "".
        #[qinvokable]
        fn save(self: Pin<&mut ImageEdit>, path: &QString) -> QString;
    }
}

const HISTORY: usize = 20; // pictures kept for undo; ponytail: a fixed count, a memory budget if huge photos strain RAM
const PREVIEW_PIXELS: f64 = 1.5e6; // the small copy that slider previews run on

#[derive(Default)]
pub struct ImageEditRust {
    revision: i32,
    width: i32,
    height: i32,
    can_undo: bool,
    can_redo: bool,
    dirty: bool,
    history: Vec<Pixels>,
    index: usize,          // the picture shown, in history
    saved: Option<usize>,  // the picture last saved, None once it fell out of history
    proxy: Option<Pixels>, // the small copy of history[index] for previews
}

impl Clone for Pixels {
    fn clone(&self) -> Self {
        Pixels { width: self.width, height: self.height, data: self.data.clone() }
    }
}

fn picture(width: usize, height: usize, data: Vec<u32>) -> Pixels {
    Pixels { width: width as i32, height: height as i32, data }
}

/// Quarter turns clockwise, 1 to 3.
fn rotated(p: &Pixels, quarters: i32) -> Pixels {
    let (w, h) = (p.width as usize, p.height as usize);
    let mut out = Vec::with_capacity(p.data.len());
    match quarters.rem_euclid(4) {
        1 => (0..w).for_each(|x| (0..h).rev().for_each(|y| out.push(p.data[y * w + x]))),
        2 => out.extend(p.data.iter().rev()),
        3 => (0..w).rev().for_each(|x| (0..h).for_each(|y| out.push(p.data[y * w + x]))),
        _ => return p.clone(),
    }
    if quarters.rem_euclid(2) == 1 { picture(h, w, out) } else { picture(w, h, out) }
}

fn mirrored(p: &Pixels) -> Pixels {
    let w = p.width as usize;
    picture(w, p.height as usize, p.data.chunks(w).flat_map(|row| row.iter().rev().copied()).collect())
}

fn flipped(p: &Pixels) -> Pixels {
    let w = p.width as usize;
    picture(w, p.height as usize, p.data.chunks(w).rev().flatten().copied().collect())
}

fn cropped(p: &Pixels, x: i32, y: i32, width: i32, height: i32) -> Option<Pixels> {
    let (x, y) = (x.clamp(0, p.width - 1) as usize, y.clamp(0, p.height - 1) as usize);
    let width = (width as usize).min(p.width as usize - x);
    let height = (height as usize).min(p.height as usize - y);
    if width == 0 || height == 0 {
        return None;
    }
    let w = p.width as usize;
    Some(picture(width, height, (y..y + height).flat_map(|row| p.data[row * w + x..row * w + x + width].iter().copied()).collect()))
}

/// Brightness, contrast and saturation from -1 to 1, 0 changing nothing; gamma around 1.
fn adjusted(p: &Pixels, brightness: f64, contrast: f64, saturation: f64, gamma: f64) -> Pixels {
    let slope = ((contrast.clamp(-0.99, 0.99) + 1.0) * std::f64::consts::FRAC_PI_4).tan();
    // the same curve for every channel, worked out once
    let curve: Vec<f64> = (0..256)
        .map(|v| {
            let v = (v as f64 / 255.0).powf(1.0 / gamma.max(0.05)) * 255.0;
            (v - 128.0) * slope + 128.0 + brightness * 255.0
        })
        .collect();
    let data = p
        .data
        .iter()
        .map(|&argb| {
            let [b, g, r, a] = argb.to_le_bytes();
            let (r, g, b) = (curve[r as usize], curve[g as usize], curve[b as usize]);
            let luma = 0.299 * r + 0.587 * g + 0.114 * b;
            let mix = |c: f64| (luma + (c - luma) * (1.0 + saturation)).round().clamp(0.0, 255.0) as u8;
            u32::from_le_bytes([mix(b), mix(g), mix(r), a])
        })
        .collect();
    Pixels { width: p.width, height: p.height, data }
}

/// Inside the ellipse fitting the rectangle, a pixel much redder than it is green and blue loses its red.
fn without_red_eye(p: &Pixels, x: i32, y: i32, width: i32, height: i32) -> Pixels {
    let mut out = p.clone();
    let (cx, cy, rx, ry) = (x as f64 + width as f64 / 2.0, y as f64 + height as f64 / 2.0, width as f64 / 2.0, height as f64 / 2.0);
    if width < 1 || height < 1 {
        return out;
    }
    for py in y.max(0)..(y + height).min(p.height) {
        for px in x.max(0)..(x + width).min(p.width) {
            let (dx, dy) = ((px as f64 + 0.5 - cx) / rx, (py as f64 + 0.5 - cy) / ry);
            if dx * dx + dy * dy > 1.0 {
                continue;
            }
            let i = (py * p.width + px) as usize;
            let [b, g, r, a] = out.data[i].to_le_bytes();
            let rest = (g as u16 + b as u16) / 2;
            if r > 60 && r as u16 > rest * 3 / 2 {
                out.data[i] = u32::from_le_bytes([b, g, rest as u8, a]);
            }
        }
    }
    out
}

impl qobject::ImageEdit {
    fn current(&self) -> Option<&Pixels> {
        self.rust().history.get(self.rust().index)
    }

    /// Shows `p` without making it an edit.
    fn show(mut self: Pin<&mut Self>, p: &Pixels) {
        helpers::set_edit_image(p.width, p.height, &p.data);
        let revision = self.rust().revision + 1;
        self.as_mut().set_revision(revision);
    }

    /// Shows history[index] and updates everything that follows from where we are in history.
    fn refresh(mut self: Pin<&mut Self>) {
        let Some(p) = self.current().cloned() else { return };
        let rust = self.as_mut().rust_mut();
        let (index, len, saved) = (rust.index, rust.history.len(), rust.saved);
        rust.get_mut().proxy = None;
        self.as_mut().set_width(p.width);
        self.as_mut().set_height(p.height);
        self.as_mut().set_can_undo(index > 0);
        self.as_mut().set_can_redo(index + 1 < len);
        self.as_mut().set_dirty(saved != Some(index));
        self.show(&p);
    }

    /// Makes `p` the newest edit: the redo steps after the current picture are dropped.
    fn push(mut self: Pin<&mut Self>, p: Option<Pixels>) {
        let Some(p) = p.filter(|p| p.width > 0 && p.height > 0) else { return };
        let mut rust = self.as_mut().rust_mut();
        let rust = rust.as_mut().get_mut();
        rust.history.truncate(rust.index + 1);
        rust.history.push(p);
        if rust.history.len() > HISTORY {
            rust.history.remove(0);
            rust.saved = rust.saved.and_then(|s| s.checked_sub(1));
        }
        rust.index = rust.history.len() - 1;
        self.refresh();
    }

    fn edit(self: Pin<&mut Self>, change: impl FnOnce(&Pixels) -> Option<Pixels>) {
        let next = self.current().and_then(change);
        self.push(next);
    }

    fn load(mut self: Pin<&mut Self>, path: &QString) -> bool {
        let p = helpers::read_image(&path.to_string());
        if p.width <= 0 || p.height <= 0 {
            return false;
        }
        let mut rust = self.as_mut().rust_mut();
        let rust = rust.as_mut().get_mut();
        rust.history = vec![p];
        rust.index = 0;
        rust.saved = Some(0);
        self.refresh();
        true
    }

    fn undo(mut self: Pin<&mut Self>) {
        if self.rust().index > 0 {
            self.as_mut().rust_mut().get_mut().index -= 1;
            self.refresh();
        }
    }

    fn redo(mut self: Pin<&mut Self>) {
        if self.rust().index + 1 < self.rust().history.len() {
            self.as_mut().rust_mut().get_mut().index += 1;
            self.refresh();
        }
    }

    fn rotate(self: Pin<&mut Self>, quarters: i32) {
        self.edit(|p| Some(rotated(p, quarters)));
    }

    fn mirror(self: Pin<&mut Self>) {
        self.edit(|p| Some(mirrored(p)));
    }

    fn flip(self: Pin<&mut Self>) {
        self.edit(|p| Some(flipped(p)));
    }

    fn crop(self: Pin<&mut Self>, x: i32, y: i32, width: i32, height: i32) {
        self.edit(|p| cropped(p, x, y, width, height));
    }

    fn straighten(self: Pin<&mut Self>, degrees: f64) {
        if degrees.abs() < 0.01 {
            return;
        }
        self.edit(|p| Some(helpers::straighten_pixels(p.width, p.height, &p.data, degrees)));
    }

    fn resize(self: Pin<&mut Self>, width: i32, height: i32) {
        if width < 1 || height < 1 {
            return;
        }
        self.edit(|p| Some(helpers::scale_pixels(p.width, p.height, &p.data, width, height)));
    }

    fn preview_adjust(mut self: Pin<&mut Self>, brightness: f64, contrast: f64, saturation: f64, gamma: f64) {
        if self.rust().proxy.is_none() {
            let Some(p) = self.current() else { return };
            let scale = (PREVIEW_PIXELS / (p.width as f64 * p.height as f64)).sqrt().min(1.0);
            let small = if scale < 1.0 {
                helpers::scale_pixels(p.width, p.height, &p.data, (p.width as f64 * scale).max(1.0) as i32, (p.height as f64 * scale).max(1.0) as i32)
            } else {
                p.clone()
            };
            self.as_mut().rust_mut().get_mut().proxy = Some(small);
        }
        let shown = adjusted(self.rust().proxy.as_ref().unwrap(), brightness, contrast, saturation, gamma);
        self.show(&shown);
    }

    fn adjust(self: Pin<&mut Self>, brightness: f64, contrast: f64, saturation: f64, gamma: f64) {
        self.edit(|p| Some(adjusted(p, brightness, contrast, saturation, gamma)));
    }

    fn show_current(mut self: Pin<&mut Self>) {
        if let Some(p) = self.current().cloned() {
            self.as_mut().show(&p);
        }
    }

    fn red_eye(self: Pin<&mut Self>, x: i32, y: i32, width: i32, height: i32) {
        self.edit(|p| Some(without_red_eye(p, x, y, width, height)));
    }

    fn annotate(self: Pin<&mut Self>, json: &QString) {
        let json = json.to_string();
        self.edit(|p| Some(helpers::annotate_pixels(p.width, p.height, &p.data, &json)));
    }

    fn save(mut self: Pin<&mut Self>, path: &QString) -> QString {
        let Some(p) = self.current() else { return QString::from("nothing to save") };
        let error = helpers::save_pixels(&path.to_string(), p.width, p.height, &p.data);
        if error.is_empty() {
            let index = self.rust().index;
            self.as_mut().rust_mut().get_mut().saved = Some(index);
            self.as_mut().set_dirty(false);
        }
        QString::from(error.as_str())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample() -> Pixels {
        picture(3, 2, vec![1, 2, 3, 4, 5, 6]) // 1 2 3 / 4 5 6
    }

    #[test]
    fn turns_mirrors_and_crops() {
        assert_eq!(rotated(&sample(), 1).data, [4, 1, 5, 2, 6, 3]);
        assert_eq!(rotated(&sample(), -1).data, [3, 6, 2, 5, 1, 4]);
        assert_eq!((rotated(&sample(), 1).width, rotated(&sample(), 1).height), (2, 3));
        assert_eq!(rotated(&sample(), 2).data, [6, 5, 4, 3, 2, 1]);
        assert_eq!(mirrored(&sample()).data, [3, 2, 1, 6, 5, 4]);
        assert_eq!(flipped(&sample()).data, [4, 5, 6, 1, 2, 3]);
        assert_eq!(cropped(&sample(), 1, 0, 2, 2).unwrap().data, [2, 3, 5, 6]);
        assert_eq!(cropped(&sample(), 2, 1, 9, 9).unwrap().data, [6]); // clamped to the picture
    }

    #[test]
    fn adjusts_and_removes_red() {
        let grey = picture(1, 1, vec![0xff_80_80_80]);
        assert_eq!(adjusted(&grey, 0.0, 0.0, 0.0, 1.0).data, grey.data); // neutral settings change nothing
        assert!(adjusted(&grey, 0.2, 0.0, 0.0, 1.0).data[0] > grey.data[0]);
        let red = picture(1, 1, vec![0xff_e0_30_30]);
        assert_eq!(without_red_eye(&red, 0, 0, 1, 1).data[0], 0xff_30_30_30);
        assert_eq!(without_red_eye(&grey, 0, 0, 1, 1).data, grey.data); // grey is no red eye
    }
}
