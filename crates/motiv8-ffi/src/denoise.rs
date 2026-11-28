//! Plain C ABI around DeepFilterNet 3 for the app's audio worker thread.
//!
//! UniFFI copies buffers on every call, which is fine for settings but not for
//! 100 audio hops a second, so the denoiser gets a tiny hand-written C surface:
//!
//! ```c
//! M8Denoiser *m8dn_new(const char *model);     // DFN3 .tar.gz path; NULL on failure
//! size_t m8dn_hop_size(const M8Denoiser *);    // 480 frames (10 ms at 48 kHz)
//! void m8dn_set_attenuation(M8Denoiser *, float db);  // any thread; 0 = pass through
//! int  m8dn_process(M8Denoiser *, const float *in, float *out); // one hop, one thread
//! void m8dn_free(M8Denoiser *);
//! ```
//!
//! Audio is mono, 48 kHz, f32. `process` must only be called from one thread;
//! `set_attenuation` may be called from any thread (it is picked up on the next hop).

use df::tract::{DfParams, DfTract, RuntimeParams};
use ndarray::{ArrayView2, ArrayViewMut2};
use std::ffi::{CStr, c_char};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU32, Ordering};

pub struct M8Denoiser {
    model: DfTract,
    hop: usize,
    /// Requested attenuation limit in dB, as f32 bits.
    requested: AtomicU32,
    applied: f32,
}

/// Loads the DFN3 model from a `DeepFilterNet3_onnx.tar.gz` file. Returns null on failure.
///
/// # Safety
/// `model` must be a valid NUL-terminated UTF-8 path.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn m8dn_new(model: *const c_char) -> *mut M8Denoiser {
    if model.is_null() {
        return std::ptr::null_mut();
    }
    let Ok(path) = unsafe { CStr::from_ptr(model) }.to_str() else {
        return std::ptr::null_mut();
    };
    let Ok(params) = DfParams::new(PathBuf::from(path)) else {
        return std::ptr::null_mut();
    };
    let runtime = RuntimeParams::default_with_ch(1).with_atten_lim(0.0);
    match DfTract::new(params, &runtime) {
        Ok(model) => {
            let hop = model.hop_size;
            Box::into_raw(Box::new(M8Denoiser {
                model,
                hop,
                requested: AtomicU32::new(0f32.to_bits()),
                applied: 0.0,
            }))
        }
        Err(_) => std::ptr::null_mut(),
    }
}

/// Frames per `m8dn_process` call.
///
/// # Safety
/// `dn` must come from `m8dn_new` and not be freed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn m8dn_hop_size(dn: *const M8Denoiser) -> usize {
    unsafe { dn.as_ref() }.map_or(0, |d| d.hop)
}

/// Sets the attenuation limit: 0 passes the voice through untouched, 100 or
/// more removes as much noise as the model can.
///
/// # Safety
/// `dn` must come from `m8dn_new` and not be freed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn m8dn_set_attenuation(dn: *const M8Denoiser, db: f32) {
    if let Some(d) = unsafe { dn.as_ref() } {
        d.requested.store(db.max(0.0).to_bits(), Ordering::Relaxed);
    }
}

/// Denoises exactly one hop (`m8dn_hop_size` frames). Returns 0 on success.
/// On failure the input is copied to the output so audio never drops out.
///
/// # Safety
/// `dn` from `m8dn_new`; `input` and `output` valid for one hop of f32s.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn m8dn_process(
    dn: *mut M8Denoiser,
    input: *const f32,
    output: *mut f32,
) -> i32 {
    let Some(d) = (unsafe { dn.as_mut() }) else {
        return -1;
    };
    if input.is_null() || output.is_null() {
        return -1;
    }
    let hop = d.hop;
    let inp = unsafe { std::slice::from_raw_parts(input, hop) };
    let out = unsafe { std::slice::from_raw_parts_mut(output, hop) };

    let want = f32::from_bits(d.requested.load(Ordering::Relaxed));
    if want != d.applied {
        d.model.set_atten_lim(want);
        d.applied = want;
    }
    let noisy = ArrayView2::from_shape((1, hop), inp).expect("hop shape");
    let enh = ArrayViewMut2::from_shape((1, hop), &mut *out).expect("hop shape");
    match d.model.process(noisy, enh) {
        Ok(_) => 0,
        Err(_) => {
            out.copy_from_slice(inp);
            -2
        }
    }
}

/// Frees a denoiser. Null is ignored.
///
/// # Safety
/// `dn` must come from `m8dn_new` and not be used afterwards.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn m8dn_free(dn: *mut M8Denoiser) {
    if !dn.is_null() {
        drop(unsafe { Box::from_raw(dn) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Speech-like tone plus white noise; the denoiser should cut the noise-only
    /// tail far more at Strong than at Off.
    /// The DFN3 model inside the deep_filter checkout, found via `cargo metadata`.
    fn model_path() -> std::ffi::CString {
        let out = std::process::Command::new(env!("CARGO"))
            .args(["metadata", "--format-version", "1"])
            .current_dir(env!("CARGO_MANIFEST_DIR"))
            .output()
            .expect("cargo metadata");
        let meta: serde_json::Value = serde_json::from_slice(&out.stdout).unwrap();
        let manifest = meta["packages"]
            .as_array()
            .unwrap()
            .iter()
            .find(|p| p["name"] == "deep_filter")
            .and_then(|p| p["manifest_path"].as_str())
            .expect("deep_filter package");
        let model = std::path::Path::new(manifest)
            .parent()
            .unwrap()
            .join("../models/DeepFilterNet3_onnx.tar.gz");
        std::ffi::CString::new(model.to_str().unwrap()).unwrap()
    }

    #[test]
    fn missing_model_is_null() {
        let bad = std::ffi::CString::new("/nonexistent/model.tar.gz").unwrap();
        assert!(unsafe { m8dn_new(bad.as_ptr()) }.is_null());
        assert!(unsafe { m8dn_new(std::ptr::null()) }.is_null());
    }

    #[test]
    fn strong_removes_more_noise_than_off() {
        let path = model_path();
        let dn = unsafe { m8dn_new(path.as_ptr()) };
        assert!(!dn.is_null());
        let hop = unsafe { m8dn_hop_size(dn) };
        assert_eq!(hop, 480);
        let mut seed = 0x2545_f491u32;
        let mut noise = || {
            seed ^= seed << 13;
            seed ^= seed >> 17;
            seed ^= seed << 5;
            (seed as f32 / u32::MAX as f32 - 0.5) * 0.05
        };
        let rms_of = |db: f32, noise: &mut dyn FnMut() -> f32| {
            unsafe { m8dn_set_attenuation(dn, db) };
            let mut out = vec![0f32; hop];
            let mut energy = 0.0f64;
            for i in 0..300 {
                let input: Vec<f32> = (0..hop).map(|_| noise()).collect();
                assert_eq!(
                    unsafe { m8dn_process(dn, input.as_ptr(), out.as_mut_ptr()) },
                    0
                );
                if i >= 100 {
                    energy += out.iter().map(|x| (*x as f64).powi(2)).sum::<f64>();
                }
            }
            (energy / (200 * hop) as f64).sqrt()
        };
        let off = rms_of(0.0, &mut noise);
        let strong = rms_of(100.0, &mut noise);
        assert!(strong < off * 0.25, "off {off} strong {strong}");
        unsafe { m8dn_free(dn) };
    }
}
