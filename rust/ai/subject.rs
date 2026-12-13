// SPDX-License-Identifier: GPL-3.0-or-later
//! Picking a subject: Segment Anything 2.1 turns clicks into masks, BiRefNet / ToonOut sharpens the outline.

use super::models::{Model, Res, ensure_model, run, sam2_files, session, tensor};
use super::pixels::{Image, bounds, box_blur, components, grow, imagenet, planes, to_f32, upscale};
use std::path::{Path, PathBuf};
use std::sync::Arc;

/// True for drawings and illustrations: large areas of flat or smoothly shaded colour. Photos have grain,
/// so neighbouring pixels almost always differ.
// ponytail: one brightness statistic; a very clean photo (studio, heavy denoise) passes as a drawing.
// Upgrade path: a small classifier model if that ever picks the wrong edge model.
fn looks_drawn(image: &Image) -> bool {
    let s = 512.0 / image.w.max(image.h) as f64;
    let (w, h) = (((image.w as f64 * s).round() as usize).max(2), ((image.h as f64 * s).round() as usize).max(2));
    let gray: Vec<i32> = (0..w * h)
        .map(|i| {
            let p = image.px[(i / w) * image.h / h * image.w + (i % w) * image.w / w]; // nearest pixel: keeps the grain
            ((p >> 16 & 255) * 11 + (p >> 8 & 255) * 16 + (p & 255) * 5) as i32 / 32
        })
        .collect();
    let flat = (0..h - 1)
        .flat_map(|y| (0..w - 1).map(move |x| y * w + x))
        .filter(|&i| (gray[i + 1] - gray[i]).abs() <= 1 && (gray[i + w] - gray[i]).abs() <= 1)
        .count();
    flat as f64 / ((w - 1) * (h - 1)) as f64 > 0.45
}

/// How sure the edge model is that each pixel belongs to the main subject, 0..1, at the picture's size.
/// ToonOut for drawings, BiRefNet for photos. Worker thread.
pub(super) fn matte(image: &Image, report: &dyn Fn(String)) -> Res<Vec<f32>> {
    let model = session(&ensure_model(if looks_drawn(image) { "toonout" } else { "birefnet" }, report)?, false)?; // up to 1 GB: loaded per picture, then freed
    report("Clicks work now · sharpening the edges…".into());
    let input = model.lock().unwrap().inputs()[0].name().to_owned();
    let mut out = run(&model, vec![tensor(&input, vec![1, 3, 1024, 1024], planes(&image.scaled(1024, 1024), false, imagenet))?])?.swap_remove(0).1;
    let (min, max) = out.iter().fold((f32::MAX, f32::MIN), |(a, b), &v| (a.min(v), b.max(v)));
    if min < 0.0 || max > 1.0 {
        out.iter_mut().for_each(|v| *v = 1.0 / (1.0 + (-*v).exp())); // log-odds (BiRefNet) to 0..1; ToonOut answers in 0..1 already
    }
    let (min, max) = out.iter().fold((f32::MAX, f32::MIN), |(a, b), &v| (a.min(v), b.max(v)));
    out.iter_mut().for_each(|v| *v = (*v - min) / (max - min + 1e-8)); // 0 = background, 1 = subject
    Ok(upscale(&out, 1024, 1024, image.w, image.h))
}

/// Segment Anything 2.1: reads a picture once (a few seconds), then turns a click into the mask of the
/// object under it (a few hundredths of a second). Worker threads.
pub(super) struct Segmenter {
    decoder: Model,
    features: Vec<(String, Vec<i64>, Vec<f32>)>,
    pub(super) image: Image,
    guide: Vec<f32>, // full-size brightness, to snap outlines to
}

/// One picked object: its clicks (label 1 = keep here, 0 = not here) and how sure the model is that each pixel
/// belongs to it, as log-odds over the picture squeezed to 256×256. `low` is the model's own answer, `logits`
/// the same with other objects cut out of it.
pub(super) struct Part {
    points: Vec<(f32, f32)>,
    labels: Vec<f32>,
    low: Vec<f32>,
    logits: Vec<f32>,
}

const LOW: usize = 256;

impl Segmenter {
    pub(super) fn new(image: Image, report: &dyn Fn(String)) -> Res<Segmenter> {
        let [encoder, decoder] = sam2_files(report)?;
        let (encoder, decoder) = (session(&encoder, true)?, session(&decoder, true)?);
        report("Looking at the picture…".into());
        let pixels = planes(&image.scaled(1024, 1024), false, imagenet);
        let names: Vec<String> = encoder.lock().unwrap().outputs().iter().map(|o| o.name().to_owned()).collect();
        let outputs = run(&encoder, vec![tensor("image", vec![1, 3, 1024, 1024], pixels)?])?;
        let features = names.into_iter().zip(outputs).map(|(name, (shape, data))| (name, shape, data)).collect();
        Ok(Segmenter { decoder, features, guide: image.gray(), image })
    }

    /// True when (x, y) in picture pixels is on the picture.
    pub(super) fn contains(&self, x: f64, y: f64) -> bool {
        (0.0..self.image.w as f64).contains(&x) && (0.0..self.image.h as f64).contains(&y)
    }

    fn part(&self, points: Vec<(f32, f32)>, labels: Vec<f32>, previous: Option<&Part>) -> Res<Part> {
        let (sx, sy) = (1024.0 / self.image.w as f32, 1024.0 / self.image.h as f32);
        let mut inputs = self.features.iter().map(|(name, shape, data)| tensor(name, shape.clone(), data.clone())).collect::<Res<Vec<_>>>()?;
        let n = points.len() as i64;
        inputs.push(tensor("point_coords", vec![1, n, 2], points.iter().flat_map(|&(x, y)| [x * sx, y * sy]).collect())?);
        inputs.push(tensor("point_labels", vec![1, n], labels.clone())?);
        inputs.push(tensor("mask_input", vec![1, 1, LOW as i64, LOW as i64], previous.map_or(vec![0.0; LOW * LOW], |p| p.low.clone()))?);
        inputs.push(tensor("has_mask_input", vec![1], vec![previous.map_or(0.0, |_| 1.0)])?);
        let mut outputs = run(&self.decoder, inputs)?;
        let (scores, masks) = (outputs.swap_remove(1).1, outputs.swap_remove(0).1);
        let mask = |i: usize| &masks[i * LOW * LOW..(i + 1) * LOW * LOW];
        let top = scores.iter().copied().fold(f32::MIN, f32::max);
        let best = if points.len() == 1 && previous.is_none() {
            // One plain click: the model offers a small part, a part and the whole object. Take the biggest
            // one it is still fairly sure of: a click on a body usually means the whole figure.
            (0..scores.len()).filter(|&i| scores[i] >= top - 0.2).max_by_key(|&i| mask(i).iter().filter(|v| **v > 0.0).count())
        } else {
            (0..scores.len()).find(|&i| scores[i] == top)
        };
        let low = mask(best.unwrap_or(0)).to_vec();
        Ok(Part { points, labels, logits: low.clone(), low })
    }

    /// `part` reshaped by a "not here" click at `p`. When the click contradicts the part's own clicks (e.g.
    /// Ctrl+click on something added with Shift+click) the object under the click, `cut`, is cut out of it.
    fn without(&self, part: &Part, p: (f32, f32), cut: &mut Option<Vec<f32>>) -> Res<Part> {
        let mut new = self.part([&part.points[..], &[p]].concat(), [&part.labels[..], &[0.0]].concat(), Some(part))?;
        if self.at(&new.logits, p) <= 0.0 {
            return Ok(new);
        }
        if cut.is_none() {
            *cut = Some(self.part(vec![p], vec![1.0], None)?.low);
        }
        let cut = cut.as_ref().expect("set above");
        new.logits.iter_mut().zip(cut).for_each(|(v, c)| *v = v.min(-c));
        Ok(new)
    }

    /// A part's log-odds at a picture pixel.
    fn at(&self, logits: &[f32], (x, y): (f32, f32)) -> f32 {
        let i = |v: f32, n: usize| (((v + 0.5) * LOW as f32 / n as f32) as usize).min(LOW - 1);
        logits[i(y, self.image.h) * LOW + i(x, self.image.w)]
    }
}

#[derive(Clone, Copy, PartialEq)]
pub(super) enum Mode {
    New,
    Add,
    Remove,
    Reach,
    Undo,
}

impl Mode {
    /// QML's names: "new", "add", "remove", "reach" or "undo".
    pub(super) fn parse(name: &str) -> Mode {
        match name {
            "add" => Mode::Add,
            "remove" => Mode::Remove,
            "reach" => Mode::Reach,
            "undo" => Mode::Undo,
            _ => Mode::New,
        }
    }

    /// A click on the picture, which changes what's picked.
    pub(super) fn is_click(self) -> bool {
        matches!(self, Mode::New | Mode::Add | Mode::Remove)
    }
}

pub(super) struct Pick {
    pub(super) x: f32,
    pub(super) y: f32,
    pub(super) mode: Mode,
    pub(super) bias: f32,
}

/// The mask (0..1 at the picture's size) and its overlay pixels.
pub(super) type Shown = (Vec<f32>, Vec<u32>);

/// The picked objects after `pick`, and what to show of them; nothing when nothing is left picked. Worker thread.
pub(super) fn work(seg: &Segmenter, parts: Vec<Arc<Part>>, pick: &Pick, edges: Option<&[f32]>) -> Res<(Vec<Arc<Part>>, Option<Shown>)> {
    let parts = apply(seg, parts, pick)?;
    let shown = if parts.is_empty() { None } else { render(seg, &parts, pick.bias, edges) };
    Ok((parts, shown))
}

/// The picked objects after a click.
fn apply(seg: &Segmenter, mut parts: Vec<Arc<Part>>, pick: &Pick) -> Res<Vec<Arc<Part>>> {
    let p = (pick.x, pick.y);
    match pick.mode {
        Mode::New => parts = vec![Arc::new(seg.part(vec![p], vec![1.0], None)?)],
        Mode::Add => parts.push(Arc::new(seg.part(vec![p], vec![1.0], None)?)),
        Mode::Remove => parts = remove_at(seg, parts, p)?,
        Mode::Reach | Mode::Undo => {}
    }
    Ok(parts)
}

/// "Not here" for each picked object under the click: the model reshapes that object. Objects left empty go.
fn remove_at(seg: &Segmenter, parts: Vec<Arc<Part>>, p: (f32, f32)) -> Res<Vec<Arc<Part>>> {
    let mut cut = None;
    let mut kept = Vec::with_capacity(parts.len());
    for part in parts {
        let part = if seg.at(&part.logits, p) > 0.0 { Arc::new(seg.without(&part, p, &mut cut)?) } else { part };
        if part.logits.iter().any(|v| *v > 0.0) {
            kept.push(part);
        }
    }
    Ok(kept)
}

/// The parts' log-odds at the picture's size: at each pixel, the part most sure of it.
fn merged(parts: &[Arc<Part>], w: usize, h: usize) -> Vec<f32> {
    let mut low = parts[0].logits.clone();
    for part in &parts[1..] {
        low.iter_mut().zip(&part.logits).for_each(|(a, b)| *a = a.max(*b));
    }
    let mut logits = upscale(&low, LOW, LOW, w, h);
    if parts.len() > 1 {
        // Where two objects touch, both are only half sure at the shared edge: that seam is filled
        let inside: Vec<bool> = logits.iter().map(|v| *v > 0.0).collect();
        let closed = grow(&grow(&inside, w, h, 4, false), w, h, 4, true);
        logits.iter_mut().zip(closed.iter().zip(&inside)).filter(|(_, (c, i))| **c && !**i).for_each(|(v, _)| *v = 4.0);
    }
    logits
}

/// The "keep here" clicks of every part.
fn seeds(parts: &[Arc<Part>]) -> Vec<(f32, f32)> {
    parts.iter().flat_map(|part| part.points.iter().zip(&part.labels).filter(|(_, l)| **l == 1.0).map(|(p, _)| *p)).collect()
}

/// The mask of `parts` and its overlay; nothing when the mask is empty. `bias` is the Less/More slider.
fn render(seg: &Segmenter, parts: &[Arc<Part>], bias: f32, edges: Option<&[f32]>) -> Option<Shown> {
    let (w, h) = (seg.image.w, seg.image.h);
    let reach = ((w.max(h) as f32 / 128.0).round() as usize).max(4); // about 2 of the model's 256 px pixels
    let inside: Vec<bool> = merged(parts, w, h).iter().map(|v| v + bias > 0.0).collect();
    let inside = tidy(snap_to_edges(&inside, &seg.guide, w, h, reach), w, h, &seeds(parts));
    let mut mask = box_blur(&to_f32(&inside), w, h, ((w.max(h) as f32 / 1200.0).round() as usize).max(1));
    if let Some(edges) = edges {
        mask = sharpen(&inside, mask, edges, w, h, reach, bias);
    }
    if !mask.iter().any(|v| *v > 0.5) {
        return None;
    }
    let overlay = subject_layers(&mask, w, h);
    Some((mask, overlay))
}

/// The mask's outline moved onto the picture's own edges nearby (guided filter, He et al. 2010).
/// The model draws at 256 px, so on a big picture its outline is blocky and a few pixels off.
fn snap_to_edges(inside: &[bool], guide: &[f32], w: usize, h: usize, r: usize) -> Vec<bool> {
    let p = to_f32(inside);
    let blur = |a: &[f32]| box_blur(a, w, h, r);
    let (mean_i, mean_p) = (blur(guide), blur(&p));
    let corr_ip = blur(&guide.iter().zip(&p).map(|(g, p)| g * p).collect::<Vec<_>>());
    let corr_ii = blur(&guide.iter().map(|g| g * g).collect::<Vec<_>>());
    let a: Vec<f32> = (0..p.len()).map(|i| (corr_ip[i] - mean_i[i] * mean_p[i]) / (corr_ii[i] - mean_i[i] * mean_i[i] + 1e-3)).collect();
    let b: Vec<f32> = (0..p.len()).map(|i| mean_p[i] - a[i] * mean_i[i]).collect();
    let (a, b) = (blur(&a), blur(&b));
    (0..p.len()).map(|i| a[i] * guide[i] + b[i] > 0.5).collect()
}

/// Drops the specks not connected to any click in `seeds` and fills small holes.
fn tidy(inside: Vec<bool>, w: usize, h: usize, seeds: &[(f32, f32)]) -> Vec<bool> {
    let (labels, _) = components(&inside, w, h);
    let keep: Vec<u32> = seeds.iter().map(|&(x, y)| labels[(y as usize).min(h - 1) * w + (x as usize).min(w - 1)]).filter(|l| *l > 0).collect();
    let mut inside = if keep.is_empty() { inside } else { labels.iter().map(|l| keep.contains(l)).collect() };
    let (holes, count) = components(&inside.iter().map(|v| !v).collect::<Vec<_>>(), w, h);
    let mut sizes = vec![0usize; count as usize + 1];
    holes.iter().for_each(|&l| sizes[l as usize] += 1);
    let edge = (0..w).flat_map(|x| [x, (h - 1) * w + x]).chain((0..h).flat_map(|y| [y * w, y * w + w - 1]));
    edge.for_each(|i| sizes[holes[i] as usize] = usize::MAX); // holes touching the border are outside
    for (v, &l) in inside.iter_mut().zip(&holes) {
        if l > 0 && sizes[l as usize] < w * h / 1000 {
            *v = true;
        }
    }
    inside
}

/// `mask` with its outline redrawn by the edge model where the two agree. The edge model draws at 1024 px
/// with soft hair and fur; Segment Anything at 256 px. Where the edge model disagrees (it only knows
/// "main subject", so e.g. a picked pond is background to it) the selection's own outline stays.
/// `bias` is the Less/More slider (-8..8): it moves how sure the edge model must be.
fn sharpen(inside: &[bool], mut mask: Vec<f32>, edges: &[f32], w: usize, h: usize, r: usize, bias: f32) -> Vec<f32> {
    let near = box_blur(&to_f32(inside), w, h, r);
    let agree = box_blur(&edges.iter().zip(inside).map(|(e, i)| ((*e > 0.5) == *i) as u8 as f32).collect::<Vec<_>>(), w, h, 2 * r);
    let middle = 0.5 - bias / 8.0 * 0.4; // More: also keep what the edge model is less sure of
    for i in 0..mask.len() {
        if near[i] > 0.0 && near[i] < 1.0 && agree[i] > 0.8 {
            mask[i] = ((edges[i] - middle) / 0.9 + 0.5).clamp(0.0, 1.0); // its faintest guesses count as fully out: no haze
        }
    }
    mask
}

/// Premultiplied pixels over the picture: everything else dimmed, and a light outline around the subject.
// ponytail: one image, no glow and no lift animation. Add a blurred copy of the outline if missed.
fn subject_layers(mask: &[f32], w: usize, h: usize) -> Vec<u32> {
    let inside: Vec<bool> = mask.iter().map(|v| *v > 0.5).collect();
    let shrunk = grow(&inside, w, h, ((w.max(h) as f32 / 450.0).round() as usize).max(2), true); // the outline grows with the picture
    (0..mask.len())
        .map(|i| if inside[i] && !shrunk[i] { 0xd9d9d9d9 } else { (((1.0 - mask[i]) * 150.0) as u32) << 24 })
        .collect()
}

/// The picture with only the masked part visible, cropped to it: premultiplied pixels, width, height.
pub(super) fn cut_out(image: &Image, mask: &[f32]) -> Option<(Vec<u32>, usize, usize)> {
    let (x0, y0, x1, y1) = bounds(mask, image.w)?;
    let mut px = Vec::with_capacity((x1 - x0 + 1) * (y1 - y0 + 1));
    for y in y0..=y1 {
        for x in x0..=x1 {
            let (p, m) = (image.px[y * image.w + x], mask[y * image.w + x]);
            let a = (p >> 24) as f32 / 255.0 * m;
            let c = |shift: u32| (((p >> shift) & 255) as f32 * a).round() as u32;
            px.push(((a * 255.0).round() as u32) << 24 | c(16) << 16 | c(8) << 8 | c(0));
        }
    }
    Some((px, x1 - x0 + 1, y1 - y0 + 1))
}

/// `stem (subject).png` next to the file, or `stem (subject) (2).png`… when taken.
pub(super) fn free_path(path: &Path) -> PathBuf {
    let stem = path.file_stem().map_or(String::new(), |s| s.to_string_lossy().into_owned());
    let folder = path.parent().unwrap_or(Path::new("."));
    (1..)
        .map(|n| folder.join(if n == 1 { format!("{stem} (subject).png") } else { format!("{stem} (subject) ({n}).png") }))
        .find(|p| !p.exists())
        .unwrap()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cut_out_keeps_the_masked_part() {
        let mut mask = vec![0.0; 20];
        mask[6] = 1.0; // x 1, y 1
        mask[13] = 0.9; // x 3, y 2
        let image = Image { w: 5, h: 4, px: vec![0xff_ff_80_00; 20] };
        let (px, w, h) = cut_out(&image, &mask).unwrap();
        assert_eq!((w, h, px[0], px[1]), (3, 2, 0xff_ff_80_00, 0));
    }

    #[test]
    fn tidy_drops_specks_and_fills_holes() {
        // a square around a 2×2 hole, and a stray speck far away
        let (w, h) = (200, 200); // holes under 1/1000 of the picture get filled
        let mut inside = vec![false; w * h];
        for y in 5..15 {
            for x in 5..15 {
                inside[y * w + x] = !(9..11).contains(&x) || !(9..11).contains(&y);
            }
        }
        inside[30 * w + 30] = true;
        let tidied = tidy(inside, w, h, &[(6.0, 6.0)]);
        assert!(tidied[10 * w + 10], "small hole filled");
        assert!(!tidied[30 * w + 30], "speck dropped");
        assert_eq!(tidied.iter().filter(|v| **v).count(), 100);
    }

    #[test]
    fn modes_parse_and_parts_merge() {
        assert!(Mode::parse("remove") == Mode::Remove && Mode::parse("anything") == Mode::New);
        assert!(Mode::parse("add").is_click() && !Mode::parse("reach").is_click());
        let part = |v: f32| Arc::new(Part { points: vec![(1.0, 2.0)], labels: vec![1.0], low: vec![], logits: vec![v; LOW * LOW] });
        let merged = merged(&[part(-1.0), part(2.0)], 4, 4);
        assert!(merged.iter().all(|v| *v == 2.0));
        assert_eq!(seeds(&[part(0.0)]), [(1.0, 2.0)]);
    }
}
