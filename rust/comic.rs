// SPDX-License-Identifier: GPL-3.0-or-later
//! Backend of the comic reader: the pictures of a .cbz / .cbr / .cb7 / .cbt, or of a folder, in reading order
//! with their sizes. An archive is unpacked once into the cache on a worker thread.

use crate::{browse, convert, helpers};
use core::pin::Pin;
use cxx_qt::{CxxQtType, Threading};
use cxx_qt_lib::QString;
use std::cmp::Ordering;
use std::path::{Path, PathBuf};

#[cxx_qt::bridge]
pub mod qobject {
    unsafe extern "C++" {
        include!("cxx-qt-lib/qstring.h");
        type QString = cxx_qt_lib::QString;
    }

    extern "RustQt" {
        #[qobject]
        #[qml_element]
        #[qproperty(QString, pages)] // JSON [[file url, width, height], …]
        #[qproperty(bool, loading)]
        #[qproperty(QString, error)]
        type Comic = super::ComicRust;

        #[qinvokable]
        fn load(self: Pin<&mut Comic>, path: &QString);
    }

    impl cxx_qt::Threading for Comic {}
}

const PICTURES: &[&str] = &["jpg", "jpeg", "png", "webp", "gif", "avif", "bmp", "jxl"];

#[derive(Default)]
pub struct ComicRust {
    pages: QString,
    loading: bool,
    error: QString,
    generation: u64,
    job: Option<convert::Job>, // dropping it stops the unpacking
}

/// A comic book archive, by its suffix: .cbz, .cbr, .cb7, .cbt.
pub fn is_comic(path: &Path) -> bool {
    path.extension().is_some_and(|e| ["cbz", "cbr", "cb7", "cbt"].contains(&e.to_string_lossy().to_lowercase().as_str()))
}

fn is_picture(name: &str) -> bool {
    let name = name.to_lowercase();
    let leaf = name.rsplit('/').next().unwrap_or(&name);
    !leaf.starts_with('.') && PICTURES.iter().any(|ext| leaf.ends_with(&format!(".{ext}")))
}

/// "page 9" before "page 10": runs of digits compare as numbers, the rest ignoring case.
fn natural(a: &str, b: &str) -> Ordering {
    let (mut a, mut b) = (a.chars().peekable(), b.chars().peekable());
    loop {
        match (a.peek().copied(), b.peek().copied()) {
            (None, None) => return Ordering::Equal,
            (None, _) => return Ordering::Less,
            (_, None) => return Ordering::Greater,
            (Some(x), Some(y)) if x.is_ascii_digit() && y.is_ascii_digit() => {
                let number = |it: &mut std::iter::Peekable<std::str::Chars>| {
                    let mut digits = String::new();
                    while let Some(c) = it.next_if(char::is_ascii_digit) {
                        digits.push(c);
                    }
                    digits.trim_start_matches('0').to_string()
                };
                let (m, n) = (number(&mut a), number(&mut b));
                let order = m.len().cmp(&n.len()).then_with(|| m.cmp(&n));
                if order != Ordering::Equal {
                    return order;
                }
            }
            (Some(x), Some(y)) => {
                let order = x.to_lowercase().cmp(y.to_lowercase());
                if order != Ordering::Equal {
                    return order;
                }
                a.next();
                b.next();
            }
        }
    }
}

/// The pictures under `dir` (into subfolders when `deep`), in reading order.
fn pictures(dir: &Path, deep: bool) -> Vec<PathBuf> {
    fn walk(dir: &Path, deep: bool, out: &mut Vec<PathBuf>) {
        for entry in std::fs::read_dir(dir).into_iter().flatten().flatten() {
            let path = entry.path();
            if path.is_dir() {
                if deep {
                    walk(&path, deep, out);
                }
            } else if is_picture(&path.to_string_lossy()) {
                out.push(path);
            }
        }
    }
    let mut out = Vec::new();
    walk(dir, deep, &mut out);
    out.sort_by(|a, b| natural(&a.strip_prefix(dir).unwrap_or(a).to_string_lossy(), &b.strip_prefix(dir).unwrap_or(b).to_string_lossy()));
    out
}

/// [[url, width, height], …] for the reader; pictures Qt can't measure are left out.
fn pages_json(files: &[PathBuf]) -> String {
    let pages: Vec<serde_json::Value> = files
        .iter()
        .filter_map(|f| {
            let header = helpers::image_header(&f.to_string_lossy());
            (header.width > 0 && header.height > 0)
                .then(|| serde_json::json!([format!("file://{}", f.to_string_lossy()), header.width, header.height]))
        })
        .collect();
    serde_json::Value::Array(pages).to_string()
}

impl qobject::Comic {
    fn load(mut self: Pin<&mut Self>, path: &QString) {
        let path = PathBuf::from(path.to_string());
        let generation = self.rust().generation + 1;
        let mut rust = self.as_mut().rust_mut();
        rust.generation = generation;
        rust.job = None;
        self.as_mut().set_pages(QString::from("[]"));
        self.as_mut().set_error(QString::default());
        self.as_mut().set_loading(true);
        let thread = self.qt_thread();
        let finish = move |pages: Option<String>| {
            let _ = thread.queue(move |mut comic| {
                if comic.rust().generation != generation {
                    return; // another file came in meanwhile
                }
                comic.as_mut().set_loading(false);
                match pages.filter(|p| p != "[]") {
                    Some(pages) => comic.as_mut().set_pages(QString::from(pages.as_str())),
                    None => comic.as_mut().set_error(QString::from("There are no pictures to read in it.")),
                }
            });
        };
        if path.is_dir() {
            std::thread::spawn(move || finish(Some(pages_json(&pictures(&path, false)))));
            return;
        }
        let Some(key) = convert::cache_key(&path) else {
            return finish(None);
        };
        let source = path.clone();
        let job = convert::start(
            convert::cache_dir().join(format!("{key}.comic")),
            move |part, runner| browse::extract(&source, part, is_picture, runner),
            move |dir| finish(dir.map(|dir| pages_json(&pictures(&dir, true)))),
        );
        self.as_mut().rust_mut().job = Some(job);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_pages_in_order() {
        let mut names = vec!["p10.jpg", "p9.jpg", "P2.png", "p1.jpg"];
        names.sort_by(|a, b| natural(a, b));
        assert_eq!(names, ["p1.jpg", "P2.png", "p9.jpg", "p10.jpg"]);
        assert_eq!(natural("ch2/001", "ch10/001"), Ordering::Less);
        assert!(is_picture("Vol 1/003.JPG") && !is_picture("__MACOSX/._003.jpg") && !is_picture("ComicInfo.xml"));
        assert!(is_comic(Path::new("x.CBZ")) && !is_comic(Path::new("x.zip")));
    }
}
