//! اقتران من الجهاز نفسه بدون كمبيوتر (iOS 27 وفوق).
//!
//! التطبيق يعلن نفسه كمضيف عبر Bonjour (من Swift)، والمستخدم يختاره من
//! الإعدادات ← الخصوصية والأمن ← وضع المطور، ويكتب الرمز اللي يظهر له.

use std::net::Ipv4Addr;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use idevice::remote_pairing::{PairableHost, PairableHostInfo, RpPairingFile, RpPairingSocket};
use tokio::net::TcpListener;

use crate::error::*;

pub const IDLE: i32 = 0;
pub const WAITING: i32 = 1;
pub const SHOW_PIN: i32 = 2;
pub const DONE: i32 = 3;
pub const FAILED: i32 = 4;

#[derive(Debug, Clone, Default)]
pub struct PairingStatus {
    pub stage: i32,
    pub pin: String,
    pub error: String,
}

pub struct PairingSession {
    /// JSON: {"name","port","txt":{..}} للإعلان عبر Bonjour
    pub service: String,
    status: Arc<Mutex<PairingStatus>>,
    task: tokio::task::JoinHandle<()>,
}

impl PairingSession {
    pub async fn start(name: &str, output: PathBuf) -> Result<Self, CoreError> {
        let listener = TcpListener::bind((Ipv4Addr::UNSPECIFIED, 0))
            .await
            .map_err(|e| CoreError::new(SERVICE_FAILED, format!("listen: {e}")))?;
        let port = listener
            .local_addr()
            .map_err(|e| CoreError::new(SERVICE_FAILED, format!("listen: {e}")))?
            .port();
        let template = RpPairingFile::generate(name);
        let info = PairableHostInfo::generate(name, "Mac17,7");
        let txt: serde_json::Map<String, serde_json::Value> = info
            .mdns_txt_records(&template.identifier)
            .into_iter()
            .map(|(k, v)| (k, v.into()))
            .collect();
        let service =
            serde_json::json!({ "name": template.identifier, "port": port, "txt": txt }).to_string();

        let status =
            Arc::new(Mutex::new(PairingStatus { stage: WAITING, ..Default::default() }));
        let shared = status.clone();
        let seed = template.to_bytes();
        let task = tokio::spawn(async move {
            // المستخدم ممكن يغلط بالرمز؛ نبقى نستقبل لين ينجح أو يلغي
            loop {
                let Ok((stream, _)) = listener.accept().await else { continue };
                let Ok(mut file) = RpPairingFile::from_bytes(&seed) else { return };
                let mut host = PairableHost::new(RpPairingSocket::new_device(stream), info.clone());
                let for_pin = shared.clone();
                let result = host
                    .accept(&mut file, move |pin| async move {
                        let mut s = for_pin.lock().unwrap();
                        s.stage = SHOW_PIN;
                        s.pin = pin;
                    })
                    .await;
                let outcome = match result {
                    Ok(_) => tokio::fs::write(&output, file.to_bytes())
                        .await
                        .map_err(|e| format!("save pairing file: {e}")),
                    Err(e) => Err(e.to_string()),
                };
                let mut s = shared.lock().unwrap();
                s.pin.clear();
                match outcome {
                    Ok(()) => {
                        s.stage = DONE;
                        s.error.clear();
                        return;
                    }
                    Err(e) => {
                        s.stage = FAILED;
                        s.error = e;
                    }
                }
            }
        });
        Ok(Self { service, status, task })
    }

    pub fn status(&self) -> PairingStatus {
        self.status.lock().unwrap().clone()
    }
}

impl Drop for PairingSession {
    fn drop(&mut self) {
        self.task.abort();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn advertises_and_survives_a_bad_connection() {
        let out = std::env::temp_dir().join("masar-pair-test.plist");
        let session = PairingSession::start("Masar", out).await.unwrap();
        let v: serde_json::Value = serde_json::from_str(&session.service).unwrap();
        assert_eq!(v["txt"]["identifier"], v["name"]);
        assert_eq!(v["txt"]["name"], "Masar");
        let port = v["port"].as_u64().unwrap() as u16;
        for _ in 0..2 {
            let c = tokio::net::TcpStream::connect(("127.0.0.1", port)).await.unwrap();
            drop(c);
            tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        }
        assert_eq!(session.status().stage, FAILED);
        assert!(!session.task.is_finished());
    }
}
