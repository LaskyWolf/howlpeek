// SPDX-License-Identifier: GPL-3.0-or-later
//! Finding text in a picture with PaddleOCR: the detector marks where text is, the recognizer reads each line.

use super::models::{Model, Res, ensure_model, err, run, session, tensor};
use super::pixels::{Image, components, imagenet, planes};
use serde_json::Value;
use std::path::Path;

const OCR_SIDE: f64 = 1280.0; // longest side the text detector sees, in pixels

/// A found line: text and its box in picture pixels.
type Line = (String, [i32; 4]);

/// An area of the detector's "text here" map: (mean score, pixel count, x0, y0, x1, y1 with the ends excluded).
type Blob = (f32, usize, usize, usize, usize, usize);

/// True when `lo < v < hi`.
fn between(v: f64, lo: f64, hi: f64) -> bool {
    lo < v && v < hi
}

/// The areas of the detector's "text here" map.
fn blobs(map: &[f32], w: usize, h: usize) -> Vec<Blob> {
    let (labels, count) = components(&map.iter().map(|&v| v > 0.3).collect::<Vec<_>>(), w, h);
    let mut out = vec![(0f32, 0usize, usize::MAX, usize::MAX, 0usize, 0usize); count as usize];
    for (i, &label) in labels.iter().enumerate().filter(|(_, l)| **l > 0) {
        let b = &mut out[label as usize - 1];
        let (x, y) = (i % w, i / w);
        *b = (b.0 + map[i], b.1 + 1, b.2.min(x), b.3.min(y), b.4.max(x + 1), b.5.max(y + 1));
    }
    out.iter_mut().for_each(|b| b.0 /= b.1 as f32);
    out
}

/// Greedy CTC decoding of steps × classes odds: the best class per step, blanks (0) and repeats dropped.
/// The kept classes, and how sure the model was of them on average.
fn ctc(odds: &[f32], classes: usize) -> (Vec<usize>, f32) {
    let best: Vec<(usize, f32)> = odds
        .chunks(classes)
        .map(|step| step.iter().copied().enumerate().fold((0, f32::MIN), |b, (i, v)| if v > b.1 { (i, v) } else { b }))
        .collect();
    let kept: Vec<(usize, f32)> = best.iter().enumerate().filter(|(t, b)| b.0 != 0 && (*t == 0 || best[t - 1].0 != b.0)).map(|(_, b)| *b).collect();
    let sure = kept.iter().map(|k| k.1).sum::<f32>() / kept.len().max(1) as f32;
    (kept.into_iter().map(|k| k.0).collect(), sure)
}

/// `rect` of `image` scaled to 48 px tall (turned on its side first when `vertical`), as the BGR planes,
/// values -1..1, that PaddleOCR's recognizer reads. Returns (width, planes).
fn rec_input(image: &Image, [x, y, w, h]: [usize; 4], vertical: bool) -> (usize, Vec<f32>) {
    let mut crop = image.crop(x, y, w, h);
    if vertical {
        crop = crop.rotated_left();
    }
    let width = ((crop.w as f64 * 48.0 / crop.h.max(1) as f64).round() as usize).clamp(8, 3200);
    (width, planes(&crop.scaled(width, 48), true, |_, v| v / 127.5 - 1.0))
}

/// The recognizer's classes as text: 0 is the CTC blank, and a space follows the dictionary's characters.
fn dictionary(dict: &str) -> Vec<&str> {
    let mut chars: Vec<&str> = std::iter::once("").chain(dict.split('\n')).collect();
    chars.pop();
    chars.push(" ");
    chars
}

/// The size the detector reads the picture at: at most 1280 px long, sides a multiple of 32.
fn detector_size(image: &Image) -> (usize, usize) {
    let (width, height) = (image.w as f64, image.h as f64);
    let scale = (OCR_SIDE / width.max(height)).min(1.0);
    let side = |s: f64| ((s * scale / 32.0).round() as usize * 32).max(32);
    (side(width), side(height))
}

/// A found area's box in picture pixels, [x, y, w, h]; None for faint or tiny areas: texture, not text.
/// `dw`×`dh` is the size the detector read the picture at.
// ponytail: straight boxes around each found line; strongly slanted text gets a loose box.
// Upgrade path: rotated rectangles (minimum-area box) and a straightened crop.
fn line_rect((score, size, x0, y0, x1, y1): Blob, image: &Image, dw: usize, dh: usize) -> Option<[usize; 4]> {
    if score < 0.6 || size < 12 {
        return None;
    }
    let (width, height) = (image.w as f64, image.h as f64);
    let (sx, sy) = (dw as f64 / width, dh as f64 / height);
    // the detector marks a line's shrunken core: grow it back by area × 1.5 / perimeter, as PaddleOCR does
    let grow = size as f64 * 1.5 / (2.0 * ((y1 - y0) + (x1 - x0)) as f64);
    let left = ((x0 as f64 - grow) / sx).max(0.0).round();
    let top = ((y0 as f64 - grow) / sy).max(0.0).round();
    let right = ((x1 as f64 + grow) / sx).min(width).round();
    let bottom = ((y1 as f64 + grow) / sy).min(height).round();
    let (x, y) = ((left as usize).min(image.w - 1), (top as usize).min(image.h - 1));
    let (w, h) = (((right - left) as usize).max(1), ((bottom - top) as usize).max(1));
    Some([x, y, w.min(image.w - x), h.min(image.h - y)])
}

/// The text in `rect`, or None when the recognizer isn't sure of it. A tall box is a vertical line of text:
/// it's read turned on its side.
fn read_line(reader: &Model, image: &Image, rect: [usize; 4], chars: &[&str]) -> Res<Option<String>> {
    let vertical = rect[3] as f64 > 1.5 * rect[2] as f64;
    let (cw, crop) = rec_input(image, rect, vertical);
    let (shape, odds) = run(reader, vec![tensor("x", vec![1, 3, 48, cw as i64], crop)?])?.swap_remove(0);
    let (kept, sure) = ctc(&odds, *shape.last().unwrap_or(&1) as usize);
    let text: String = kept.iter().filter_map(|&i| chars.get(i).copied()).collect();
    let text = text.trim();
    Ok((sure >= 0.5 && !text.is_empty()).then(|| text.to_owned()))
}

/// Lines of text in a picture, top to bottom. Worker thread.
fn ocr_lines(image: &Image, report: &dyn Fn(String)) -> Res<Vec<Line>> {
    let detector = session(&ensure_model("ocr_det", report)?, true)?;
    let reader = session(&ensure_model("ocr_rec", report)?, true)?;
    let dict = std::fs::read_to_string(ensure_model("ocr_dict", report)?).map_err(err)?;
    let chars = dictionary(&dict);
    report("Finding text…".into());
    // out of the detector comes a 0..1 "text here" map
    let (dw, dh) = detector_size(image);
    let pixels = planes(&image.scaled(dw, dh), true, imagenet); // PaddleOCR models were trained on BGR pictures
    let map = run(&detector, vec![tensor("x", vec![1, 3, dh as i64, dw as i64], pixels)?])?.swap_remove(0).1;
    let mut lines = Vec::new();
    for rect in blobs(&map, dw, dh).into_iter().filter_map(|blob| line_rect(blob, image, dw, dh)) {
        if let Some(text) = read_line(&reader, image, rect, &chars)? {
            lines.push((text, rect.map(|v| v as i32)));
        }
    }
    lines.sort_by_key(|l| l.1[0]);
    let mut lines = join_words(lines);
    let row = |b: &[i32; 4]| ((b[1] as f64 + b[3] as f64 / 2.0) / 10.0).floor() * 10.0 + b[0] as f64 / 1e5;
    lines.sort_by(|a, b| row(&a.1).total_cmp(&row(&b.1)));
    Ok(lines)
}

/// True when the piece `next` carries on the line `prev` ends with: on the same row, close and about as tall.
fn joins([px, py, pw, ph]: [i32; 4], [x, y, _, h]: [i32; 4]) -> bool {
    let overlap = ((y + h).min(py + ph) - y.max(py)) as f64;
    let gap = (x - (px + pw)) as f64;
    let small = h.min(ph) as f64;
    between(h as f64 / ph as f64, 0.6, 1.6) && overlap > 0.5 * small && between(gap, -0.2 * h as f64, 1.2 * small)
}

/// Pieces on the same row, close together and about as tall, as one line: the detector cuts big
/// headings at wide gaps. `lines` sorted left to right.
fn join_words(lines: Vec<Line>) -> Vec<Line> {
    let mut out: Vec<Line> = Vec::new();
    for (text, [x, y, w, h]) in lines {
        match out.iter_mut().find(|(_, b)| joins(*b, [x, y, w, h])) {
            Some((other, b)) => {
                let (left, top) = (x.min(b[0]), y.min(b[1]));
                *b = [left, top, x + w - left, (y + h).max(b[1] + b[3]) - top];
                *other = format!("{other} {text}");
            }
            None => out.push((text, [x, y, w, h])),
        }
    }
    out
}

/// True when `line` carries on the paragraph whose last line is `above`: about as tall, starting below it
/// within a line's height, and overlapping it sideways.
fn continues(above: [i32; 4], line: [i32; 4]) -> bool {
    let [bx, by, bw, bh] = above.map(|v| v as f64);
    let [x, y, w, h] = line.map(|v| v as f64);
    between(h / bh, 0.6, 1.6) && between(y - (by + bh), -0.3 * h, h) && between(x, bx - w, bx + bw)
}

/// Lines grouped into paragraphs, as each line's paragraph number.
fn text_blocks(lines: &[Line]) -> Vec<usize> {
    let mut blocks: Vec<Vec<usize>> = Vec::new();
    for (i, line) in lines.iter().enumerate() {
        match blocks.iter_mut().find(|block| continues(lines[block[block.len() - 1]].1, line.1)) {
            Some(block) => block.push(i),
            None => blocks.push(vec![i]),
        }
    }
    let mut of = vec![0; lines.len()];
    for (n, block) in blocks.iter().enumerate() {
        block.iter().for_each(|&i| of[i] = n);
    }
    of
}

fn parse_line(row: &Value) -> Option<Line> {
    let b = row.get(1)?.as_array()?;
    Some((row.get(0)?.as_str()?.to_owned(), [0, 1, 2, 3].map(|i| b.get(i).and_then(|v| v.as_i64()).unwrap_or(0) as i32)))
}

/// The lines read from the same file before, if the cache has them.
fn cached_lines(cached: &Path) -> Option<Vec<Line>> {
    let text = std::fs::read_to_string(cached).ok()?;
    let lines = serde_json::from_str::<Value>(&text).ok()?.as_array()?.iter().map(parse_line).collect::<Option<_>>()?;
    crate::convert::touch(cached);
    Some(lines)
}

/// The lines of text in `picture` as JSON `[{text, x, y, w, h, block}]`. Cached by file key, so each
/// picture is read once. Worker thread.
pub(super) fn read_lines(picture: &str, path: &str, report: &dyn Fn(String)) -> Res<String> {
    let cached = crate::convert::cache_key(Path::new(path)).map(|key| crate::convert::cache_dir().join(format!("{key}.ocr5.json")));
    let lines = match cached.as_deref().and_then(cached_lines) {
        Some(lines) => lines,
        None => {
            let lines = ocr_lines(&Image::read(picture)?, report)?;
            if let Some(cached) = &cached {
                let _ = std::fs::create_dir_all(crate::convert::cache_dir());
                let _ = std::fs::write(cached, serde_json::json!(lines).to_string());
            }
            lines
        }
    };
    let blocks = text_blocks(&lines);
    let rows: Vec<_> = lines
        .iter()
        .zip(blocks)
        .map(|((text, [x, y, w, h]), block)| serde_json::json!({"text": text, "x": x, "y": y, "w": w, "h": h, "block": block}))
        .collect();
    Ok(Value::Array(rows).to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn text_map_blobs() {
        let (w, h) = (8, 4);
        let mut map = vec![0.0; w * h];
        for x in 1..5 {
            map[w + x] = 0.9;
            map[2 * w + x] = 0.7;
        }
        map[3 * w + 7] = 0.5;
        let found = blobs(&map, w, h);
        assert_eq!(found.len(), 2);
        let (score, size, x0, y0, x1, y1) = found[0];
        assert!((score - 0.8).abs() < 1e-6);
        assert_eq!((size, x0, y0, x1, y1), (8, 1, 1, 5, 3));
    }

    #[test]
    fn line_rects_skip_texture_and_stay_inside_the_picture() {
        let image = Image { w: 100, h: 50, px: vec![0; 5000] };
        assert_eq!(line_rect((0.5, 100, 0, 0, 10, 10), &image, 100, 50), None, "faint");
        assert_eq!(line_rect((0.9, 5, 0, 0, 10, 10), &image, 100, 50), None, "tiny");
        let [x, y, w, h] = line_rect((0.9, 400, 90, 40, 100, 50), &image, 100, 50).unwrap();
        assert!(x + w <= 100 && y + h <= 50);
        assert_eq!(detector_size(&Image { w: 2560, h: 100, px: vec![] }), (1280, 64));
    }

    #[test]
    fn ctc_drops_blanks_and_repeats() {
        // classes: 0 blank, 1 "a", 2 "b"; steps: a a blank a b
        let odds = [0.1, 0.9, 0.0, 0.2, 0.8, 0.0, 0.9, 0.1, 0.0, 0.3, 0.7, 0.0, 0.0, 0.4, 0.6];
        let (kept, sure) = ctc(&odds, 3);
        assert_eq!(kept, [1, 1, 2]);
        assert!((sure - (0.9 + 0.7 + 0.6) / 3.0).abs() < 1e-6);
        assert_eq!(ctc(&[1.0, 0.0], 2).0, Vec::<usize>::new());
        assert_eq!(dictionary("a\nb\n"), ["", "a", "b", " "]);
    }

    #[test]
    fn words_join_into_lines_and_lines_into_paragraphs() {
        let lines = join_words(vec![("Hello".into(), [0, 0, 50, 20]), ("world".into(), [60, 2, 50, 20]), ("far".into(), [400, 0, 30, 20])]);
        assert_eq!(lines[0], ("Hello world".to_string(), [0, 0, 110, 22]));
        assert_eq!(lines.len(), 2);
        let para = vec![("one".into(), [0, 0, 100, 20]), ("two".into(), [0, 25, 90, 20]), ("apart".into(), [0, 200, 90, 20])];
        assert_eq!(text_blocks(&para), [0, 0, 1]);
        assert_eq!(parse_line(&serde_json::json!(["hi", [1, 2, 3, 4]])), Some(("hi".into(), [1, 2, 3, 4])));
    }
}
