//! الاتصال بخدمة محاكاة الموقع في iOS نفسه (نفس الخدمة اللي يستخدمها Xcode).
//!
//! المسار: ملف الاقتران ← نفق مشفر عبر LocalDevVPN ← RSD ← DVT LocationSimulation.
//! التغيير يصير على مستوى النظام، فكل التطبيقات تشوف الموقع الجديد.

use std::future::Future;
use std::net::{IpAddr, SocketAddr};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use idevice::cryptexd::{Cryptex1Assets, install_ddi, installed_ddi};
use idevice::dvt::location_simulation::LocationSimulationClient;
use idevice::dvt::remote_server::RemoteServerClient;
use idevice::lockdown::LockdownClient;
use idevice::mobile_image_mounter::ImageMounter;
use idevice::remote_pairing::{
    RemotePairingClient, RpPairingFile, RpPairingSocket, connect_tls_psk_tunnel_native,
};
use idevice::rsd::RsdHandshake;
use idevice::tcp::{adapter::Adapter, handle::AdapterHandle};
use idevice::{ReadWrite, RsdService};
use tokio::net::TcpStream;
use tokio::sync::{mpsc, oneshot};
use tokio::time::timeout;

use crate::engine::{BoxFuture, Connector, Sink};
use crate::error::*;
use crate::geo::Point;

const HOST_NAME: &str = "Masar";
const DVT_SERVICE: &str = "com.apple.instruments.dtservicehub";
// مهلة كل خطوة. رفعناها من 8 إلى 15 لأن أول اتصال عبر LocalDevVPN (النفق المشفّر
// ومصافحة RSD) أحياناً ياخذ أكثر من 8 ثوانٍ على شبكة بطيئة، فكان يفشل بدون داعي.
const STEP: Duration = Duration::from_secs(15);

#[derive(Debug, Clone)]
pub struct Config {
    pub pairing_file: PathBuf,
    pub address: SocketAddr,
}

type Result<T> = std::result::Result<T, CoreError>;

async fn step<T, E>(
    code: i32,
    what: &str,
    fut: impl Future<Output = std::result::Result<T, E>>,
) -> Result<T>
where
    E: Into<idevice::IdeviceError>,
{
    let began = Instant::now();
    let outcome = timeout(STEP, fut).await;
    let ms = began.elapsed().as_millis();
    match outcome {
        Ok(Ok(v)) => {
            crate::log::line(format!("✓ {what} ({ms}ms)"));
            Ok(v)
        }
        Ok(Err(e)) => {
            let err = CoreError::device(code, what, e.into());
            crate::log::line(format!("✗ {what} ({ms}ms) — رمز {} — {}", err.code, err.message));
            Err(err)
        }
        Err(_) => {
            crate::log::line(format!("✗ {what} — انتهت المهلة بعد {ms}ms"));
            Err(CoreError::new(code, format!("{what}: timed out")))
        }
    }
}

/// يقرأ الملف ويتأكد إنه ملف اقتران بعيد (RPPairing) سليم.
pub fn parse_pairing(bytes: &[u8]) -> Result<RpPairingFile> {
    if let Ok(plist::Value::Dictionary(d)) = plist::from_bytes::<plist::Value>(bytes)
        && d.contains_key("HostCertificate")
        && d.contains_key("HostPrivateKey")
        && !d.contains_key("private_key")
    {
        return Err(CoreError::new(BAD_PAIRING_FILE, "lockdown pairing file (old format)"));
    }
    RpPairingFile::from_bytes(bytes)
        .map_err(|e| CoreError::device(BAD_PAIRING_FILE, "read pairing file", e))
}

async fn open_tunnel(config: &Config) -> Result<(AdapterHandle, RsdHandshake)> {
    crate::log::line(format!("— فتح النفق إلى {} —", config.address));
    let bytes = tokio::fs::read(&config.pairing_file)
        .await
        .map_err(|e| CoreError::new(BAD_PAIRING_FILE, format!("open pairing file: {e}")))?;
    let mut pairing = parse_pairing(&bytes)?;

    let stream = step(UNREACHABLE, "connect", TcpStream::connect(config.address)).await?;
    let mut client = RemotePairingClient::new(RpPairingSocket::new(stream), HOST_NAME);
    step(UNREACHABLE, "handshake", client.attempt_pair_verify()).await?;
    // ما نرجع لاقتران جديد لو فشل التحقق: الأفضل نقول للمستخدم إن ملفه منتهي.
    step(PAIRING_REJECTED, "verify pairing", client.validate_pairing(&mut pairing)).await?;

    let port = step(SERVICE_FAILED, "create listener", client.create_tcp_listener()).await?;
    let tunnel_address = SocketAddr::new(config.address.ip(), port);
    let stream = step(UNREACHABLE, "open tunnel", TcpStream::connect(tunnel_address)).await?;
    let tunnel = step(
        SERVICE_FAILED,
        "secure tunnel",
        connect_tls_psk_tunnel_native(stream, client.encryption_key()),
    )
    .await?;

    let parse = |s: &str| -> Result<IpAddr> {
        s.parse().map_err(|_| CoreError::new(SERVICE_FAILED, format!("bad tunnel address {s}")))
    };
    let host = parse(&tunnel.info.client_address)?;
    let peer = parse(&tunnel.info.server_address)?;
    let mss = (tunnel.info.mtu as usize).clamp(1280, 8192) - 60;
    let rsd_port = tunnel.info.server_rsd_port;

    let mut adapter = Adapter::new(Box::new(tunnel.into_inner()), host, peer);
    adapter.set_mss(mss);
    let mut adapter = adapter.to_async_handle();
    let stream = step(SERVICE_FAILED, "connect RSD", adapter.connect(rsd_port)).await?;
    let handshake = step(SERVICE_FAILED, "RSD handshake", RsdHandshake::new(stream)).await?;
    Ok((adapter, handshake))
}

/// رقم الإصدار من الجهاز نفسه، مثل "26.4" ← (26, 4).
pub fn parse_version(s: &str) -> Option<(u32, u32)> {
    let mut parts = s.split('.');
    let major = parts.next()?.trim().parse().ok()?;
    let minor = parts.next().and_then(|m| m.trim().parse().ok()).unwrap_or(0);
    Some((major, minor))
}

/// من iOS 26.4 صارت ملفات المطور تتركب كـ cryptex.
pub fn image_code_for(version: (u32, u32)) -> i32 {
    if version >= (26, 4) { NEEDS_CRYPTEX_IMAGE } else { NEEDS_PERSONALIZED_IMAGE }
}

async fn missing_image_error(
    adapter: &mut AdapterHandle,
    handshake: &mut RsdHandshake,
) -> CoreError {
    if let Ok(mut mounter) =
        step(SERVICE_FAILED, "image mounter", ImageMounter::connect_rsd(adapter, handshake)).await
        && let Ok(false) =
            step(SERVICE_FAILED, "developer mode", mounter.query_developer_mode_status()).await
    {
        return CoreError::new(DEVELOPER_MODE_OFF, "developer mode is off");
    }
    let version = async {
        let mut lockdown =
            step(SERVICE_FAILED, "lockdown", LockdownClient::connect_rsd(adapter, handshake))
                .await?;
        let value =
            step(SERVICE_FAILED, "version", lockdown.get_value(Some("ProductVersion"), None))
                .await?;
        value
            .as_string()
            .and_then(parse_version)
            .ok_or_else(|| CoreError::new(SERVICE_FAILED, "unknown iOS version"))
    }
    .await;
    match version {
        Ok(v) => CoreError::new(image_code_for(v), "developer image is not mounted"),
        Err(e) => e,
    }
}

type Dvt = RemoteServerClient<Box<dyn ReadWrite>>;

async fn open_dvt(adapter: &mut AdapterHandle, handshake: &mut RsdHandshake) -> Result<Dvt> {
    let mut server =
        step(SERVICE_FAILED, "DVT", RemoteServerClient::connect_rsd(adapter, handshake)).await?;
    // أول رسالة ترسلها الخدمة هي قائمة قدراتها، ولازم تنقرأ قبل أي طلب
    step(SERVICE_FAILED, "DVT hello", server.read_message(0)).await?;
    Ok(server)
}

enum Request {
    Set(Point, oneshot::Sender<Result<()>>),
    Clear(oneshot::Sender<Result<()>>),
}

struct DeviceSink(mpsc::Sender<Request>);

impl DeviceSink {
    async fn ask(
        tx: mpsc::Sender<Request>,
        make: impl FnOnce(oneshot::Sender<Result<()>>) -> Request,
    ) -> Result<()> {
        let gone = || CoreError::new(UNREACHABLE, "connection closed");
        let (reply, answer) = oneshot::channel();
        tx.send(make(reply)).await.map_err(|_| gone())?;
        answer.await.map_err(|_| gone())?
    }
}

impl Sink for DeviceSink {
    fn set(&mut self, p: Point) -> BoxFuture<Result<()>> {
        let tx = self.0.clone();
        Box::pin(Self::ask(tx, move |r| Request::Set(p, r)))
    }
    fn clear(&mut self) -> BoxFuture<Result<()>> {
        let tx = self.0.clone();
        Box::pin(Self::ask(tx, Request::Clear))
    }
}

pub struct DeviceConnector(pub Config);

impl Connector for DeviceConnector {
    fn connect(&self) -> BoxFuture<Result<Box<dyn Sink>>> {
        let config = self.0.clone();
        Box::pin(async move {
            // نمنع حد المترجم مع Send بتشغيل خطوات الاتصال على خيط مستقل
            let handle = tokio::runtime::Handle::current();
            let (adapter, server) =
                tokio::task::spawn_blocking(move || handle.block_on(open_location(config)))
                    .await
                    .map_err(|_| CoreError::new(SERVICE_FAILED, "connection task failed"))??;

            let (tx, rx) = mpsc::channel(4);
            let (ready_tx, ready_rx) = oneshot::channel();
            tokio::spawn(serve(adapter, server, rx, ready_tx));
            ready_rx
                .await
                .map_err(|_| CoreError::new(SERVICE_FAILED, "location service stopped"))??;
            Ok(Box::new(DeviceSink(tx)) as Box<dyn Sink>)
        })
    }
}

async fn open_location(config: Config) -> Result<(AdapterHandle, Dvt)> {
    let (mut adapter, mut handshake) = open_tunnel(&config).await?;
    if !handshake.services.contains_key(DVT_SERVICE) {
        crate::log::line("خدمة الموقع (DVT) غير متاحة — ملفات المطور غالباً مو مركّبة");
        return Err(missing_image_error(&mut adapter, &mut handshake).await);
    }
    crate::log::line("خدمة الموقع (DVT) متاحة");
    let server = open_dvt(&mut adapter, &mut handshake).await?;
    Ok((adapter, server))
}

/// تملك الاتصال كامل. iOS يحافظ على الموقع طول ما الاتصال مفتوح.
async fn serve(
    adapter: AdapterHandle,
    mut server: Dvt,
    mut rx: mpsc::Receiver<Request>,
    ready: oneshot::Sender<Result<()>>,
) {
    let mut location = match step(
        SERVICE_FAILED,
        "location channel",
        LocationSimulationClient::new(&mut server),
    )
    .await
    {
        Ok(c) => {
            let _ = ready.send(Ok(()));
            c
        }
        Err(e) => {
            let _ = ready.send(Err(e));
            return;
        }
    };
    while let Some(request) = rx.recv().await {
        let (result, reply) = match request {
            Request::Set(p, r) => {
                (step(UNREACHABLE, "set location", location.set(p.lat, p.lon)).await, r)
            }
            Request::Clear(r) => {
                (step(UNREACHABLE, "clear location", location.clear()).await, r)
            }
        };
        let failed = result.is_err();
        let _ = reply.send(result);
        if failed {
            break;
        }
    }
    drop(adapter);
}

/// يركّب ملفات المطور. تتكرر بعد كل إعادة تشغيل للجهاز.
pub async fn mount(config: &Config, code: i32, dir: &Path) -> Result<()> {
    crate::log::line(format!("— تركيب ملفات المطور (نوع {code}) —"));
    let fail = |what: &str, e| CoreError::device(MOUNT_FAILED, what, e);
    let (mut adapter, mut handshake) = open_tunnel(config).await?;

    if code == NEEDS_CRYPTEX_IMAGE {
        if let Ok(Some(_)) = installed_ddi(&mut adapter, &mut handshake).await {
            return Ok(());
        }
        let assets =
            Cryptex1Assets::load(dir).await.map_err(|e| fail("load developer image", e))?;
        timeout(Duration::from_secs(180), install_ddi(&mut adapter, &mut handshake, &assets))
            .await
            .map_err(|_| CoreError::new(MOUNT_FAILED, "install developer image: timed out"))?
            .map_err(|e| fail("install developer image", e))?;
        return Ok(());
    }

    let read = |name: &'static str| {
        let path = dir.join(name);
        async move {
            tokio::fs::read(&path)
                .await
                .map_err(|e| CoreError::new(MOUNT_FAILED, format!("read {name}: {e}")))
        }
    };
    let image = read("Image.dmg").await?;
    let trust_cache = read("Image.dmg.trustcache").await?;
    let manifest = read("BuildManifest.plist").await?;

    let mut lockdown =
        step(MOUNT_FAILED, "lockdown", LockdownClient::connect_rsd(&mut adapter, &mut handshake))
            .await?;
    let chip_id =
        step(MOUNT_FAILED, "chip id", lockdown.get_value(Some("UniqueChipID"), None)).await?;
    let chip_id = chip_id
        .as_unsigned_integer()
        .or_else(|| chip_id.as_signed_integer().map(|v| v as u64))
        .ok_or_else(|| CoreError::new(MOUNT_FAILED, "chip id is not a number"))?;
    let mut mounter =
        step(MOUNT_FAILED, "image mounter", ImageMounter::connect_rsd(&mut adapter, &mut handshake))
            .await?;
    timeout(
        Duration::from_secs(180),
        mounter.mount_personalized_rsd(
            &mut adapter,
            &mut handshake,
            image,
            trust_cache,
            &manifest,
            None,
            chip_id,
        ),
    )
    .await
    .map_err(|_| CoreError::new(MOUNT_FAILED, "mount developer image: timed out"))?
    .map_err(|e| fail("mount developer image", e))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn picks_image_type_per_ios_version() {
        for (v, code) in [
            ("18.0", NEEDS_PERSONALIZED_IMAGE),
            ("18.7.2", NEEDS_PERSONALIZED_IMAGE),
            ("26", NEEDS_PERSONALIZED_IMAGE),
            ("26.3.1", NEEDS_PERSONALIZED_IMAGE),
            ("26.4", NEEDS_CRYPTEX_IMAGE),
            ("27.0", NEEDS_CRYPTEX_IMAGE),
        ] {
            assert_eq!(image_code_for(parse_version(v).unwrap()), code, "{v}");
        }
        assert!(parse_version("abc").is_none());
    }

    #[test]
    fn pairing_file_round_trip_and_errors() {
        let good = RpPairingFile::generate("test").to_bytes();
        assert!(parse_pairing(&good).is_ok());
        assert_eq!(parse_pairing(b"nonsense").unwrap_err().code, BAD_PAIRING_FILE);
        let old = br#"<?xml version="1.0"?><plist version="1.0"><dict><key>HostCertificate</key><data>AA==</data><key>HostPrivateKey</key><data>AA==</data></dict></plist>"#;
        assert!(parse_pairing(old).unwrap_err().message.contains("old format"));
    }

    #[tokio::test]
    async fn reports_vpn_off_and_missing_file() {
        let file = std::env::temp_dir().join(format!("masar-{}.plist", std::process::id()));
        std::fs::write(&file, RpPairingFile::generate("test").to_bytes()).unwrap();
        // منفذ مقفل = نفس اللي يصير والـ VPN مطفي
        let closed = std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap();
        let mut config = Config { pairing_file: file.clone(), address: closed };
        let code = |r: Result<Box<dyn Sink>>| r.err().unwrap().code;
        assert_eq!(code(DeviceConnector(config.clone()).connect().await), UNREACHABLE);
        config.pairing_file = "/nope".into();
        assert_eq!(code(DeviceConnector(config).connect().await), BAD_PAIRING_FILE);
        let _ = std::fs::remove_file(file);
    }
}
