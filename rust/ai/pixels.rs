// SPDX-License-Identifier: GPL-3.0-or-later
//! Pictures and masks as plain arrays: scaling, blurring and connected areas.

use super::models::Res;
use crate::helpers;

/// 0xAARRGGBB pixels, row by row, not premultiplied.
pub(super) struct Image {
    pub(super) w: usize,
    pub(super) h: usize,
    pub(super) px: Vec<u32>,
}

impl Image {
    pub(super) fn read(path: &str) -> Res<Image> {
        Image::from(helpers::read_image(path)).ok_or_else(|| "can't read the picture".into())
    }

    fn from(p: helpers::Pixels) -> Option<Image> {
        (p.width > 0 && p.height > 0).then(|| Image { w: p.width as usize, h: p.height as usize, px: p.data })
    }

    pub(super) fn scaled(&self, w: usize, h: usize) -> Image {
        Image::from(helpers::scale_pixels(self.w as i32, self.h as i32, &self.px, w as i32, h as i32)).expect("scaled")
    }

    pub(super) fn crop(&self, x: usize, y: usize, w: usize, h: usize) -> Image {
        let px = (y..y + h).flat_map(|row| self.px[row * self.w + x..row * self.w + x + w].iter().copied()).collect();
        Image { w, h, px }
    }

    /// Turned a quarter to the left.
    pub(super) fn rotated_left(&self) -> Image {
        let mut px = vec![0; self.px.len()];
        for y in 0..self.h {
            for x in 0..self.w {
                px[(self.w - 1 - x) * self.h + y] = self.px[y * self.w + x];
            }
        }
        Image { w: self.h, h: self.w, px }
    }

    /// Brightness 0..1, like Qt's grayscale conversion.
    pub(super) fn gray(&self) -> Vec<f32> {
        self.px.iter().map(|p| ((p >> 16 & 255) * 11 + (p >> 8 & 255) * 16 + (p & 255) * 5) as f32 / 32.0 / 255.0).collect()
    }
}

const MEAN: [f32; 3] = [0.485, 0.456, 0.406];
const STD: [f32; 3] = [0.229, 0.224, 0.225];

pub(super) fn imagenet(channel: usize, v: f32) -> f32 {
    (v / 255.0 - MEAN[channel]) / STD[channel]
}

/// The 3×H×W planes models read, R G B (or B G R): each 0..255 value mapped by `f(channel in RGB order, value)`.
pub(super) fn planes(image: &Image, bgr: bool, f: impl Fn(usize, f32) -> f32) -> Vec<f32> {
    let n = image.px.len();
    let mut out = vec![0.0; 3 * n];
    for (i, p) in image.px.iter().enumerate() {
        for c in 0..3 {
            out[if bgr { 2 - c } else { c } * n + i] = f(c, (p >> (16 - 8 * c) & 255) as f32);
        }
    }
    out
}

/// Bilinear resize of a w×h map to `to_w`×`to_h`.
pub(super) fn upscale(a: &[f32], w: usize, h: usize, to_w: usize, to_h: usize) -> Vec<f32> {
    let taps = |n: usize, to: usize| -> Vec<(usize, usize, f32)> {
        (0..to)
            .map(|i| {
                let s = ((i as f32 + 0.5) * n as f32 / to as f32 - 0.5).clamp(0.0, (n - 1) as f32);
                let i0 = s as usize;
                (i0, (i0 + 1).min(n - 1), s - i0 as f32)
            })
            .collect()
    };
    let (xs, ys) = (taps(w, to_w), taps(h, to_h));
    let mut out = Vec::with_capacity(to_w * to_h);
    for &(y0, y1, fy) in &ys {
        for &(x0, x1, fx) in &xs {
            let top = a[y0 * w + x0] * (1.0 - fx) + a[y0 * w + x1] * fx;
            let bottom = a[y1 * w + x0] * (1.0 - fx) + a[y1 * w + x1] * fx;
            out.push(top * (1.0 - fy) + bottom * fy);
        }
    }
    out
}

/// Each value replaced by the average of the (2r+1)² square around it, edges repeated (running sums: fast).
pub(super) fn box_blur(a: &[f32], w: usize, h: usize, r: usize) -> Vec<f32> {
    let size = (2 * r + 1) as f64;
    let clamp = |i: isize, n: usize| i.clamp(0, n as isize - 1) as usize;
    let mut rows = vec![0f32; w * h];
    for y in 0..h {
        let row = &a[y * w..(y + 1) * w];
        let at = |i: isize| row[clamp(i, w)] as f64;
        let mut sum: f64 = (-(r as isize)..=r as isize).map(at).sum();
        for x in 0..w {
            rows[y * w + x] = (sum / size) as f32;
            sum += at(x as isize + r as isize + 1) - at(x as isize - r as isize);
        }
    }
    let mut sums = vec![0f64; w];
    for dy in -(r as isize)..=r as isize {
        let row = clamp(dy, h) * w;
        sums.iter_mut().zip(&rows[row..row + w]).for_each(|(s, v)| *s += *v as f64);
    }
    let mut out = vec![0f32; w * h];
    for y in 0..h {
        let (add, sub) = (clamp(y as isize + r as isize + 1, h) * w, clamp(y as isize - r as isize, h) * w);
        for x in 0..w {
            out[y * w + x] = (sums[x] / size) as f32;
            sums[x] += rows[add + x] as f64 - rows[sub + x] as f64;
        }
    }
    out
}

pub(super) fn to_f32(inside: &[bool]) -> Vec<f32> {
    inside.iter().map(|&b| b as u8 as f32).collect()
}

/// A mask grown (or shrunk) by `steps` pixels.
pub(super) fn grow(inside: &[bool], w: usize, h: usize, steps: usize, shrink: bool) -> Vec<bool> {
    box_blur(&to_f32(inside), w, h, steps).iter().map(|&v| if shrink { v >= 1.0 } else { v > 0.0 }).collect()
}

/// Connected areas (4 neighbours), numbered from 1 in reading order; 0 = outside. And how many.
pub(super) fn components(mask: &[bool], w: usize, h: usize) -> (Vec<u32>, u32) {
    let mut labels = vec![0u32; mask.len()];
    let mut count = 0;
    for start in 0..mask.len() {
        if mask[start] && labels[start] == 0 {
            count += 1;
            flood(mask, &mut labels, start, count, w, h);
        }
    }
    (labels, count)
}

/// Gives `label` to every pixel of `mask` connected to `start`.
fn flood(mask: &[bool], labels: &mut [u32], start: usize, label: u32, w: usize, h: usize) {
    labels[start] = label;
    let mut stack = vec![start];
    while let Some(i) = stack.pop() {
        let (x, y) = (i % w, i / w);
        for (ok, j) in [(x > 0, i.wrapping_sub(1)), (x + 1 < w, i + 1), (y > 0, i.wrapping_sub(w)), (y + 1 < h, i + w)] {
            if ok && mask[j] && labels[j] == 0 {
                labels[j] = label;
                stack.push(j);
            }
        }
    }
}

/// Smallest (x0, y0, x1, y1) holding every value above 0.5, both ends included.
pub(super) fn bounds(mask: &[f32], w: usize) -> Option<(usize, usize, usize, usize)> {
    mask.iter().enumerate().filter(|(_, v)| **v > 0.5).fold(None, |b, (i, _)| {
        let (x, y) = (i % w, i / w);
        Some(b.map_or((x, y, x, y), |(x0, y0, x1, y1)| (x0.min(x), y0.min(y), x1.max(x), y1.max(y))))
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn planes_normalise_and_swap_channels() {
        let image = Image { w: 2, h: 1, px: vec![0xff_ff_00_00, 0xff_00_00_ff] }; // red, blue
        let rgb = planes(&image, false, |_, v| v / 255.0);
        assert_eq!(rgb, [1.0, 0.0, 0.0, 0.0, 0.0, 1.0]);
        let bgr = planes(&image, true, |_, v| v / 127.5 - 1.0);
        assert_eq!(bgr, [-1.0, 1.0, -1.0, -1.0, 1.0, -1.0]);
        assert!((imagenet(0, 255.0) - (1.0 - 0.485) / 0.229).abs() < 1e-6);
    }

    #[test]
    fn upscale_and_box_blur_keep_flat_maps_flat() {
        let up = upscale(&[0.0, 1.0], 2, 1, 4, 2);
        assert_eq!(up, [0.0, 0.25, 0.75, 1.0, 0.0, 0.25, 0.75, 1.0]);
        assert!(box_blur(&[0.5; 30], 6, 5, 2).iter().all(|v| (*v - 0.5).abs() < 1e-6));
        let dot: Vec<bool> = (0..25).map(|i| i == 12).collect();
        assert_eq!(grow(&dot, 5, 5, 1, false).iter().filter(|v| **v).count(), 9); // a 3×3 square
        assert_eq!(grow(&grow(&dot, 5, 5, 1, false), 5, 5, 1, true), dot);
    }

    #[test]
    fn components_number_areas_in_reading_order() {
        // two areas: an L in the top left and a dot at the bottom right
        let mask = [true, true, false, true, false, false, false, false, true];
        let (labels, count) = components(&mask, 3, 3);
        assert_eq!(count, 2);
        assert_eq!(labels, [1, 1, 0, 1, 0, 0, 0, 0, 2]);
    }

    #[test]
    fn mask_bounds() {
        let mut mask = vec![0.0; 20];
        mask[6] = 1.0; // x 1, y 1
        mask[13] = 0.9; // x 3, y 2
        assert_eq!(bounds(&mask, 5), Some((1, 1, 3, 2)));
        assert_eq!(bounds(&[0.2; 4], 2), None);
    }

    #[test]
    fn rotated_left_turns_a_quarter() {
        let image = Image { w: 3, h: 2, px: vec![1, 2, 3, 4, 5, 6] };
        let turned = image.rotated_left();
        assert_eq!((turned.w, turned.h, turned.px), (2, 3, vec![3, 6, 2, 5, 1, 4]));
    }
}
