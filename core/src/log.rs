//! سجل تشخيص بسيط: آخر الخطوات مع وقتها. يقرأه التطبيق وترسله لنا لما يصير خطأ،
//! عشان نعرف بالضبط وين وقف الاتصال بدل التخمين.

use std::sync::{Mutex, OnceLock};
use std::time::Instant;

const MAX_LINES: usize = 300;

fn start() -> Instant {
    static START: OnceLock<Instant> = OnceLock::new();
    *START.get_or_init(Instant::now)
}

fn buffer() -> &'static Mutex<Vec<String>> {
    static LOG: OnceLock<Mutex<Vec<String>>> = OnceLock::new();
    LOG.get_or_init(|| Mutex::new(Vec::new()))
}

/// يضيف سطر للسجل مع ختم زمني بالثواني من بداية التشغيل.
pub fn line(text: impl Into<String>) {
    let secs = start().elapsed().as_secs_f64();
    let entry = format!("[{secs:7.2}] {}", text.into());
    if let Ok(mut log) = buffer().lock() {
        if log.len() >= MAX_LINES {
            let extra = log.len() - MAX_LINES + 1;
            log.drain(0..extra);
        }
        log.push(entry);
    }
}

/// كل السجل كنص واحد.
pub fn dump() -> String {
    buffer().lock().map(|log| log.join("\n")).unwrap_or_default()
}

pub fn clear() {
    if let Ok(mut log) = buffer().lock() {
        log.clear();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keeps_last_lines_only() {
        clear();
        for i in 0..(MAX_LINES + 50) {
            line(format!("n{i}"));
        }
        let text = dump();
        assert_eq!(text.lines().count(), MAX_LINES);
        assert!(text.contains(&format!("n{}", MAX_LINES + 49)));
        assert!(!text.contains("n0 "));
        clear();
    }
}
