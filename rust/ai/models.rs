// SPDX-License-Identifier: GPL-3.0-or-later
//! The AI models: downloaded once into ~/.local/share/howlpeek/models, run with ONNX Runtime.

use ort::environment::Environment;
use ort::session::{Session, SessionInputValue};
use ort::value::Tensor;
use std::borrow::Cow;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock};

pub(super) type Res<T> = Result<T, String>;

pub(super) fn err(e: impl std::fmt::Display) -> String {
    e.to_string()
}

/// name, file, url, size in bytes. Downloaded the first time a tool is used.
const MODELS: &[(&str, &str, &str, u64)] = &[
    // Segment Anything 2.1 (Hiera Base+), zipped: the encoder reads a picture once, the decoder turns each click into a mask
    ("sam2", "sam2.1_hiera_base_plus_20260221.zip", "https://huggingface.co/vietanhdev/segment-anything-2.1-onnx-models/resolve/main/sam2.1_hiera_base_plus_20260221.zip", 271998747),
    // BiRefNet retrained on anime and illustrations (ToonOut): outlines of drawn subjects
    ("toonout", "birefnet-toonout.onnx", "https://huggingface.co/sprited/birefnet-toonout-onnx/resolve/main/birefnet-toonout.onnx", 974344828),
    ("birefnet", "BiRefNet-general-bb_swin_v1_tiny-epoch_232.onnx", "https://github.com/danielgatis/rembg/releases/download/v0.0.0/BiRefNet-general-bb_swin_v1_tiny-epoch_232.onnx", 224005088),
    // PaddleOCR PP-OCRv5 (Apache-2.0): the detector finds lines of text, the recognizer reads Latin-script lines
    ("ocr_det", "ppocrv5-det.onnx", "https://huggingface.co/monkt/paddleocr-onnx/resolve/main/detection/v5/det.onnx", 88030804),
    ("ocr_rec", "ppocrv5-latin-rec.onnx", "https://huggingface.co/monkt/paddleocr-onnx/resolve/main/languages/latin/rec.onnx", 7862832),
    ("ocr_dict", "ppocrv5-latin-dict.txt", "https://huggingface.co/monkt/paddleocr-onnx/resolve/main/languages/latin/dict.txt", 1634),
];
const SAM2_FILES: [&str; 2] = ["sam2.1_hiera_base_plus.encoder.onnx", "sam2.1_hiera_base_plus.decoder.onnx"];

/// Not in the cache: cleaning the cache must never delete these.
fn models_dir() -> PathBuf {
    PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(".local/share/howlpeek/models")
}

/// Path to a model file, downloading it first if needed. Worker thread.
pub(super) fn ensure_model(name: &str, report: &dyn Fn(String)) -> Res<PathBuf> {
    // ponytail: one lock for every model, so a second tool waits for the first one's download. Per-model locks if that bites.
    static LOCK: Mutex<()> = Mutex::new(());
    let &(_, file, url, size) = MODELS.iter().find(|m| m.0 == name).expect("known model");
    let path = models_dir().join(file);
    let _lock = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    if std::fs::metadata(&path).is_ok_and(|m| m.len() == size) {
        return Ok(path);
    }
    std::fs::create_dir_all(models_dir()).map_err(err)?;
    let part = path.with_file_name(format!("{file}.part")); // renamed when complete: a cut download is never used
    if let Err(e) = download(url, &part, size, report) {
        let _ = std::fs::remove_file(&part);
        return Err(e);
    }
    std::fs::rename(&part, &path).map_err(err)?;
    Ok(path)
}

/// Writes `url`, `size` bytes long, to `to`, reporting how far it got.
fn download(url: &str, to: &Path, size: u64, report: &dyn Fn(String)) -> Res<()> {
    let agent: ureq::Agent = ureq::Agent::config_builder()
        .timeout_connect(Some(std::time::Duration::from_secs(30)))
        .timeout_recv_response(Some(std::time::Duration::from_secs(30)))
        .build()
        .into();
    let mut body = agent.get(url).call().map_err(err)?.into_body().into_reader();
    let mut out = std::fs::File::create(to).map_err(err)?;
    let (mut buffer, mut done, mut shown) = (vec![0; 1 << 20], 0u64, u64::MAX);
    loop {
        let n = body.read(&mut buffer).map_err(err)?;
        if n == 0 || done > size {
            break;
        }
        out.write_all(&buffer[..n]).map_err(err)?;
        done += n as u64;
        if done * 100 / size != shown {
            shown = done * 100 / size;
            report(format!("Downloading the AI model, once: {shown}% of {} MB", size >> 20));
        }
    }
    if done != size {
        return Err("the model download was cut off; try again".into());
    }
    Ok(())
}

/// The Segment Anything 2.1 encoder and decoder, downloaded and unpacked once. Worker thread.
pub(super) fn sam2_files(report: &dyn Fn(String)) -> Res<[PathBuf; 2]> {
    static LOCK: Mutex<()> = Mutex::new(());
    let paths = SAM2_FILES.map(|name| models_dir().join(name));
    let _lock = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    if paths.iter().all(|p| p.exists()) {
        return Ok(paths);
    }
    let archive = ensure_model("sam2", report)?;
    report("Unpacking the AI model, once…".into());
    let mut zip = zip::ZipArchive::new(std::fs::File::open(&archive).map_err(err)?).map_err(err)?;
    for (path, name) in paths.iter().zip(SAM2_FILES) {
        let part = path.with_file_name(format!("{name}.part"));
        std::io::copy(&mut zip.by_name(name).map_err(err)?, &mut std::fs::File::create(&part).map_err(err)?).map_err(err)?;
        std::fs::rename(&part, path).map_err(err)?;
    }
    let _ = std::fs::remove_file(&archive); // unpacked: the archive is not needed any more
    Ok(paths)
}

pub(super) fn runtime() -> Res<&'static Environment> {
    static RUNTIME: OnceLock<Res<Environment>> = OnceLock::new();
    RUNTIME
        .get_or_init(|| {
            // Qt switches C number formatting to the system locale; ONNX Runtime under a decimal-comma locale
            // (it_IT, de_DE...) misreads some models and the text detector then finds nothing.
            unsafe extern "C" {
                fn setlocale(category: i32, locale: *const std::ffi::c_char) -> *mut std::ffi::c_char;
            }
            const LC_NUMERIC: i32 = 1; // glibc
            unsafe { setlocale(LC_NUMERIC, c"C".as_ptr()) };
            ort::init_from("libonnxruntime.so.1").map_err(err)?.with_name("howlpeek").build().map_err(err)
        })
        .as_ref()
        .map_err(Clone::clone)
}

pub(super) type Model = Arc<Mutex<Session>>;
static SESSIONS: Mutex<Vec<(PathBuf, Model)>> = Mutex::new(Vec::new());

/// An ONNX Runtime session for a model file. `keep`: cached for the next picture.
pub(super) fn session(path: &Path, keep: bool) -> Res<Model> {
    if let Some((_, model)) = SESSIONS.lock().unwrap().iter().find(|(p, _)| p == path) {
        return Ok(model.clone());
    }
    let cores = std::thread::available_parallelism().map_or(2, |n| n.get());
    let model = Session::builder(runtime()?)
        .map_err(err)?
        .with_execution_providers([ort::ep::CPU::default().build()]) // no memory arena: memory goes back after each run
        .map_err(err)?
        .with_intra_op_spinning(false) // no busy-waiting when idle
        .map_err(err)?
        .with_intra_threads((cores / 2).max(1)) // half the cores: the PC stays responsive
        .map_err(err)?
        .commit_from_file(path)
        .map_err(err)?;
    let model = Arc::new(Mutex::new(model));
    if keep {
        SESSIONS.lock().unwrap().push((path.to_owned(), model.clone()));
    }
    Ok(model)
}

/// Unloads the models and hands freed memory back to the system: the window stays running hidden.
pub(super) fn free_memory() {
    SESSIONS.lock().unwrap().clear();
    trim();
}

/// Hands freed memory back to the system: glibc keeps freed big blocks for itself otherwise.
pub(super) fn trim() {
    unsafe extern "C" {
        fn malloc_trim(pad: usize) -> i32;
    }
    unsafe { malloc_trim(0) };
}

/// One output of a run, as (shape, values).
pub(super) fn run(model: &Model, inputs: Vec<(Cow<'static, str>, SessionInputValue<'static>)>) -> Res<Vec<(Vec<i64>, Vec<f32>)>> {
    let mut model = model.lock().unwrap();
    let outputs = model.run(inputs).map_err(err)?;
    outputs
        .values()
        .map(|value| value.try_extract_tensor::<f32>().map(|(shape, data)| (shape.to_vec(), data.to_vec())).map_err(err))
        .collect()
}

pub(super) fn tensor(name: &str, shape: Vec<i64>, data: Vec<f32>) -> Res<(Cow<'static, str>, SessionInputValue<'static>)> {
    Ok((Cow::Owned(name.to_owned()), Tensor::from_array((shape, data)).map_err(err)?.into()))
}
