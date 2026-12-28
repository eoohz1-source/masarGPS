//! واجهة C اللي يناديها Swift. مطابقة للملف include/masar_core.h
//!
//! كل دالة ترجع int32: صفر = نجاح، وغيره رقم من error.rs مع شرح في err.

use std::ffi::{CStr, CString, c_char};
use std::net::{IpAddr, SocketAddr};
use std::path::PathBuf;
use std::ptr::null_mut;
use std::sync::{Arc, Mutex, OnceLock};

use tokio::runtime::Runtime;

use crate::device::{Config, DeviceConnector, mount, parse_pairing};
use crate::engine::Engine;
use crate::error::*;
use crate::geo::Point;
use crate::motion::{Motion, Route, RouteMode, Wander};
use crate::pairing::PairingSession;

struct Core {
    runtime: Runtime,
    engine: Engine,
    config: Mutex<Option<Config>>,
    pairing: Mutex<Option<PairingSession>>,
}

fn core() -> &'static Core {
    static CORE: OnceLock<Core> = OnceLock::new();
    CORE.get_or_init(|| {
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .expect("tokio runtime");
        let engine = runtime.block_on(async { Engine::spawn() });
        Core { runtime, engine, config: Mutex::new(None), pairing: Mutex::new(None) }
    })
}

fn c_string(s: &str) -> *mut c_char {
    CString::new(s.replace('\0', " ")).unwrap_or_default().into_raw()
}

unsafe fn finish(result: Result<(), CoreError>, err: *mut *mut c_char) -> i32 {
    match result {
        Ok(()) => 0,
        Err(e) => {
            if !err.is_null() {
                unsafe { *err = c_string(&e.message) };
            }
            e.code
        }
    }
}

unsafe fn text<'a>(p: *const c_char) -> Result<&'a str, CoreError> {
    if p.is_null() {
        return Err(CoreError::new(INVALID_INPUT, "null string"));
    }
    unsafe { CStr::from_ptr(p) }
        .to_str()
        .map_err(|_| CoreError::new(INVALID_INPUT, "string is not UTF-8"))
}

fn point(lat: f64, lon: f64) -> Result<Point, CoreError> {
    let p = Point::new(lat, lon);
    if p.is_valid() { Ok(p) } else { Err(CoreError::new(INVALID_INPUT, "bad coordinates")) }
}

fn checked_speed(v: f64) -> Result<f64, CoreError> {
    if v.is_finite() && (0.0..=350.0).contains(&v) {
        Ok(v)
    } else {
        Err(CoreError::new(INVALID_INPUT, "bad speed"))
    }
}

/// # Safety
/// `s` من نصوص هذي المكتبة أو NULL.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn masar_string_free(s: *mut c_char) {
    if !s.is_null() {
        drop(unsafe { CString::from_raw(s) });
    }
}

/// # Safety
/// `data` يشير إلى `len` بايت.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn masar_pairing_check(
    data: *const u8,
    len: usize,
    err: *mut *mut c_char,
) -> i32 {
    let result = if data.is_null() || len == 0 {
        Err(CoreError::new(BAD_PAIRING_FILE, "empty file"))
    } else {
        parse_pairing(unsafe { std::slice::from_raw_parts(data, len) }).map(|_| ())
    };
    unsafe { finish(result, err) }
}

/// # Safety
/// النصوص منتهية بصفر.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn masar_configure(
    pairing_file: *const c_char,
    address: *const c_char,
    port: u16,
    err: *mut *mut c_char,
) -> i32 {
    let result = (|| {
        let path = unsafe { text(pairing_file)? };
        let ip: IpAddr = unsafe { text(address)? }
            .trim()
            .parse()
            .map_err(|_| CoreError::new(INVALID_INPUT, "bad IP address"))?;
        if port == 0 {
            return Err(CoreError::new(INVALID_INPUT, "bad port"));
        }
        let config =
            Config { pairing_file: PathBuf::from(path), address: SocketAddr::new(ip, port) };
        core().engine.configure(Arc::new(DeviceConnector(config.clone())));
        *core().config.lock().unwrap() = Some(config);
        Ok(())
    })();
    unsafe { finish(result, err) }
}

/// تنتظر لين ينجح الاتصال أو يفشل. لا تناديها من الخيط الرئيسي.
///
/// # Safety
/// `err` صالح أو NULL.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn masar_connect(err: *mut *mut c_char) -> i32 {
    crate::log::line("=== طلب اتصال ===");
    let result = core().runtime.block_on(core().engine.connect());
    match &result {
        Ok(()) => crate::log::line("=== الاتصال جاهز ==="),
        Err(e) => crate::log::line(format!("=== فشل الاتصال: رمز {} — {} ===", e.code, e.message)),
    }
    unsafe { finish(result, err) }
}

/// `kind` = الرقم 4 أو 5 اللي رجع من masar_connect. لا تناديها من الخيط الرئيسي.
///
/// # Safety
/// `directory` نص منتهي بصفر.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn masar_mount(
    kind: i32,
    directory: *const c_char,
    err: *mut *mut c_char,
) -> i32 {
    let result = (|| {
        let directory = PathBuf::from(unsafe { text(directory)? });
        let config = core().config.lock().unwrap().clone();
        let config = config.ok_or_else(|| CoreError::new(BAD_PAIRING_FILE, "not configured"))?;
        core().runtime.block_on(mount(&config, kind, &directory))
    })();
    match &result {
        Ok(()) => crate::log::line("=== تركيب ملفات المطور تم ==="),
        Err(e) => crate::log::line(format!("=== فشل التركيب: رمز {} — {} ===", e.code, e.message)),
    }
    unsafe { finish(result, err) }
}

#[unsafe(no_mangle)]
pub extern "C" fn masar_hold(lat: f64, lon: f64) -> i32 {
    match point(lat, lon) {
        Ok(p) => {
            core().engine.start(Motion::Hold(p));
            0
        }
        Err(e) => e.code,
    }
}

/// `coordinates` = lat, lon, lat, lon... وعددها `count` نقطة.
///
/// # Safety
/// `coordinates` يشير إلى count*2 قيمة.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn masar_route(
    coordinates: *const f64,
    count: usize,
    speed: f64,
    mode: i32,
    natural: bool,
) -> i32 {
    if coordinates.is_null() || !(2..=1_000_000).contains(&count) {
        return INVALID_INPUT;
    }
    let Ok(speed) = checked_speed(speed) else { return INVALID_INPUT };
    let values = unsafe { std::slice::from_raw_parts(coordinates, count * 2) };
    let points: Vec<Point> = values.chunks_exact(2).map(|c| Point::new(c[0], c[1])).collect();
    let mode = match mode {
        1 => RouteMode::Loop,
        2 => RouteMode::PingPong,
        _ => RouteMode::Once,
    };
    match Route::new(&points, speed, mode, natural) {
        Some(r) => {
            core().engine.start(Motion::Route(r));
            0
        }
        None => INVALID_INPUT,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn masar_wander(lat: f64, lon: f64, radius: f64, speed: f64) -> i32 {
    match (point(lat, lon), checked_speed(speed)) {
        (Ok(p), Ok(v)) if radius.is_finite() && (5.0..=100_000.0).contains(&radius) => {
            core().engine.start(Motion::Wander(Wander::new(p, radius, v)));
            0
        }
        _ => INVALID_INPUT,
    }
}

/// نقطة البداية تستخدم أول مرة فقط، وبعدها العصا تكمل من مكانها.
#[unsafe(no_mangle)]
pub extern "C" fn masar_joystick(lat: f64, lon: f64, heading: f64, speed: f64) -> i32 {
    match (point(lat, lon), checked_speed(speed)) {
        (Ok(here), Ok(speed)) if heading.is_finite() => {
            core().engine.start(Motion::Joystick { here, heading, speed });
            0
        }
        _ => INVALID_INPUT,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn masar_set_speed(speed: f64) {
    if let Ok(v) = checked_speed(speed) {
        core().engine.set_speed(v);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn masar_pause(paused: bool) {
    core().engine.pause(paused);
}

/// يوقف المحاكاة ويرجّع الموقع الحقيقي. لا تناديها من الخيط الرئيسي.
///
/// # Safety
/// `err` صالح أو NULL.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn masar_stop(err: *mut *mut c_char) -> i32 {
    crate::log::line("=== طلب إيقاف ورجوع للموقع الحقيقي ===");
    let result = core().runtime.block_on(core().engine.stop());
    unsafe { finish(result, err) }
}

#[repr(C)]
#[derive(Default)]
pub struct MasarStatus {
    pub link: i32,
    pub motion: i32,
    pub has_position: bool,
    pub paused: bool,
    pub finished: bool,
    pub error_code: i32,
    pub latitude: f64,
    pub longitude: f64,
    pub heading: f64,
    pub speed: f64,
    pub travelled: f64,
    pub total: f64,
    pub acknowledged: u64,
}

/// # Safety
/// `out` صالح.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn masar_status(out: *mut MasarStatus) {
    if out.is_null() {
        return;
    }
    let s = core().engine.status();
    let mut r = MasarStatus {
        link: s.link,
        motion: s.motion,
        paused: s.paused,
        finished: s.finished,
        error_code: s.error.map_or(0, |e| e.code),
        travelled: s.travelled,
        total: s.total,
        acknowledged: s.acknowledged,
        ..Default::default()
    };
    if let Some(p) = s.sample {
        r.has_position = true;
        r.latitude = p.point.lat;
        r.longitude = p.point.lon;
        r.heading = p.heading;
        r.speed = p.speed;
    }
    unsafe { *out = r };
}

/// يبدأ استقبال الاقتران ويرجّع JSON للإعلان عبر Bonjour، أو NULL مع err.
///
/// # Safety
/// النصوص منتهية بصفر. حرّر الناتج بـ masar_string_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn masar_pair_start(
    name: *const c_char,
    output: *const c_char,
    err: *mut *mut c_char,
) -> *mut c_char {
    let result = (|| {
        let name = unsafe { text(name)? };
        let output = PathBuf::from(unsafe { text(output)? });
        core().runtime.block_on(PairingSession::start(name, output))
    })();
    match result {
        Ok(session) => {
            let json = c_string(&session.service);
            *core().pairing.lock().unwrap() = Some(session);
            json
        }
        Err(e) => {
            unsafe { finish(Err(e), err) };
            null_mut()
        }
    }
}

/// يرجّع المرحلة (0 متوقف، 1 ينتظر، 2 اعرض الرمز، 3 تم، 4 فشلت محاولة).
/// `text` = الرمز في المرحلة 2، أو سبب الفشل في 4. حرّره بـ masar_string_free.
///
/// # Safety
/// `text` صالح أو NULL.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn masar_pair_status(text: *mut *mut c_char) -> i32 {
    let guard = core().pairing.lock().unwrap();
    let Some(status) = guard.as_ref().map(PairingSession::status) else { return 0 };
    if !text.is_null() {
        let value = if status.stage == crate::pairing::SHOW_PIN { &status.pin } else { &status.error };
        unsafe { *text = if value.is_empty() { null_mut() } else { c_string(value) } };
    }
    status.stage
}

/// يرجّع سجل التشخيص كامل كنص. حرّره بـ masar_string_free.
///
/// # Safety
/// الناتج يُحرّر بـ masar_string_free.
#[unsafe(no_mangle)]
pub extern "C" fn masar_log_read() -> *mut c_char {
    c_string(&crate::log::dump())
}

#[unsafe(no_mangle)]
pub extern "C" fn masar_log_clear() {
    crate::log::clear();
}

#[unsafe(no_mangle)]
pub extern "C" fn masar_pair_cancel() {
    *core().pairing.lock().unwrap() = None;
}
