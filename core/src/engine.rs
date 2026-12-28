//! يشغّل الحركة نبضة كل ثانية ويرسلها للجهاز، ويعيد الاتصال لو انقطع.

use std::future::Future;
use std::pin::Pin;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use tokio::sync::{mpsc, oneshot};
use tokio::time::{Instant, MissedTickBehavior, interval, sleep};

use crate::error::*;
use crate::geo::{Point, destination};
use crate::motion::{Motion, Sample};

pub type BoxFuture<T> = Pin<Box<dyn Future<Output = T> + Send>>;
type Result<T> = std::result::Result<T, CoreError>;

pub trait Sink: Send {
    fn set(&mut self, p: Point) -> BoxFuture<Result<()>>;
    fn clear(&mut self) -> BoxFuture<Result<()>>;
}

pub trait Connector: Send + Sync {
    fn connect(&self) -> BoxFuture<Result<Box<dyn Sink>>>;
}

pub const OFF: i32 = 0;
pub const CONNECTING: i32 = 1;
pub const CONNECTED: i32 = 2;
pub const RECONNECTING: i32 = 3;

#[derive(Debug, Clone, Default)]
pub struct Status {
    pub link: i32,
    pub motion: i32,
    pub sample: Option<Sample>,
    pub travelled: f64,
    pub total: f64,
    pub paused: bool,
    pub finished: bool,
    /// عدد المرات اللي أكد فيها iOS استلام الموقع
    pub acknowledged: u64,
    pub error: Option<CoreError>,
}

type Reply = oneshot::Sender<Result<()>>;

enum Command {
    Configure(Arc<dyn Connector>),
    Connect(Reply),
    Move(Motion),
    SetSpeed(f64),
    Pause(bool),
    Stop(Reply),
}

#[derive(Clone)]
pub struct Engine {
    tx: mpsc::UnboundedSender<Command>,
    status: Arc<Mutex<Status>>,
}

const TICK: Duration = Duration::from_secs(1);
/// الموقع الثابت نعيد إرساله كل كم نبضة عشان يبقى الاتصال حي
const HOLD_EVERY: u32 = 3;

impl Engine {
    /// لازم تنادى داخل Tokio runtime.
    pub fn spawn() -> Self {
        let (tx, rx) = mpsc::unbounded_channel();
        let status = Arc::new(Mutex::new(Status::default()));
        tokio::spawn(run(rx, status.clone()));
        Self { tx, status }
    }

    pub fn status(&self) -> Status {
        self.status.lock().unwrap().clone()
    }

    pub fn configure(&self, connector: Arc<dyn Connector>) {
        let _ = self.tx.send(Command::Configure(connector));
    }

    pub fn start(&self, motion: Motion) {
        let _ = self.tx.send(Command::Move(motion));
    }

    pub fn set_speed(&self, speed: f64) {
        let _ = self.tx.send(Command::SetSpeed(speed));
    }

    pub fn pause(&self, paused: bool) {
        let _ = self.tx.send(Command::Pause(paused));
    }

    pub async fn connect(&self) -> Result<()> {
        self.ask(Command::Connect).await
    }

    pub async fn stop(&self) -> Result<()> {
        self.ask(Command::Stop).await
    }

    async fn ask(&self, make: impl FnOnce(Reply) -> Command) -> Result<()> {
        let (tx, rx) = oneshot::channel();
        let gone = || CoreError::new(CANCELLED, "engine stopped");
        self.tx.send(make(tx)).map_err(|_| gone())?;
        rx.await.map_err(|_| gone())?
    }
}

struct State {
    status: Arc<Mutex<Status>>,
    connector: Option<Arc<dyn Connector>>,
    sink: Option<Box<dyn Sink>>,
    motion: Option<Motion>,
    paused: bool,
    last_tick: Instant,
    since_send: u32,
    /// رقم المحاولة الحالية؛ النتائج القديمة نتجاهلها
    attempt: u64,
    connecting: bool,
    failures: u32,
    waiting: Vec<Reply>,
    /// طلب رجوع للموقع الحقيقي ينتظر الاتصال
    pending_stop: Vec<Reply>,
    /// iOS ممكن يكون لا يزال على موقع أرسلناه
    dirty: bool,
    outcome: mpsc::UnboundedSender<(u64, Result<Box<dyn Sink>>)>,
}

impl State {
    fn update(&self, f: impl FnOnce(&mut Status)) {
        f(&mut self.status.lock().unwrap());
    }

    fn publish(&self) {
        self.update(|s| {
            s.link = match (&self.sink, self.connecting) {
                (Some(_), _) => CONNECTED,
                (None, true) if self.motion.is_some() && self.dirty => RECONNECTING,
                (None, true) => CONNECTING,
                (None, false) => OFF,
            };
            s.paused = self.paused;
            match &self.motion {
                Some(m) => {
                    s.motion = m.kind();
                    s.sample = Some(m.sample());
                    (s.travelled, s.total) = m.progress();
                    s.finished = m.finished();
                }
                None => {
                    s.motion = 0;
                    s.sample = None;
                    (s.travelled, s.total) = (0.0, 0.0);
                    s.finished = false;
                }
            }
        });
    }

    fn begin_connect(&mut self, delay: Duration) {
        if self.connecting {
            return;
        }
        let Some(connector) = self.connector.clone() else {
            self.connection_failed(CoreError::new(BAD_PAIRING_FILE, "no pairing file"));
            return;
        };
        self.connecting = true;
        self.attempt += 1;
        let (id, tx) = (self.attempt, self.outcome.clone());
        tokio::spawn(async move {
            sleep(delay).await;
            let _ = tx.send((id, connector.connect().await));
        });
    }

    fn connection_failed(&mut self, e: CoreError) {
        self.connecting = false;
        self.update(|s| s.error = Some(e.clone()));
        for r in self.waiting.drain(..).chain(self.pending_stop.drain(..)) {
            let _ = r.send(Err(e.clone()));
        }
        // نعيد المحاولة فقط إذا فيه حركة شغالة كانت متصلة قبل
        if self.motion.is_some() && self.dirty && !e.needs_user() {
            let delay = Duration::from_secs([1, 2, 4, 8, 15][self.failures.min(4) as usize]);
            self.failures += 1;
            self.begin_connect(delay);
        }
    }

    async fn connected(&mut self, sink: Box<dyn Sink>) {
        self.connecting = false;
        self.failures = 0;
        self.sink = Some(sink);
        self.update(|s| s.error = None);
        for r in self.waiting.drain(..) {
            let _ = r.send(Ok(()));
        }
        if !self.pending_stop.is_empty() {
            let result = self.clear().await;
            for r in self.pending_stop.drain(..) {
                let _ = r.send(result.clone());
            }
        }
        self.last_tick = Instant::now();
        self.send().await;
    }

    async fn clear(&mut self) -> Result<()> {
        let Some(sink) = self.sink.as_mut() else { return Ok(()) };
        let result = sink.clear().await;
        match &result {
            Ok(()) => self.dirty = false,
            Err(_) => self.sink = None,
        }
        result
    }

    async fn send(&mut self) {
        let (Some(sink), Some(motion)) = (self.sink.as_mut(), self.motion.as_ref()) else {
            return;
        };
        self.since_send = 0;
        match sink.set(motion.sample().point).await {
            Ok(()) => {
                self.dirty = true;
                self.update(|s| {
                    s.acknowledged += 1;
                    s.error = None;
                });
            }
            Err(e) => {
                self.dirty = true;
                self.sink = None;
                self.update(|s| s.error = Some(e));
                self.begin_connect(Duration::ZERO);
            }
        }
    }

    async fn tick(&mut self) {
        let now = Instant::now();
        // لو النظام جمّد التطبيق لحظات ما نقفز مسافة كبيرة مرة وحدة
        let dt = (now - self.last_tick).as_secs_f64().min(3.0);
        self.last_tick = now;
        if self.sink.is_none() {
            return;
        }
        let Some(motion) = self.motion.as_mut() else { return };
        let still = self.paused || motion.finished() || motion.kind() == 1;
        if !still {
            motion.advance(dt);
        }
        self.since_send += 1;
        if !still || self.since_send >= HOLD_EVERY {
            self.send().await;
        }
    }

    async fn handle(&mut self, command: Command) {
        match command {
            Command::Configure(c) => {
                self.connector = Some(c);
                self.sink = None;
                self.attempt += 1; // يلغي أي محاولة بالإعدادات القديمة
                if std::mem::take(&mut self.connecting) {
                    self.begin_connect(Duration::ZERO);
                }
            }
            Command::Connect(reply) => {
                if self.sink.is_some() {
                    let _ = reply.send(Ok(()));
                } else {
                    self.waiting.push(reply);
                    self.begin_connect(Duration::ZERO);
                }
            }
            Command::Move(motion) => {
                // عصا التحكم تكمل من مكانها: نحسب اللي مشته بالاتجاه القديم ثم نغيّر الاتجاه.
                // ما نرسل هنا، النبضة القادمة ترسل، فتحريك العصا بسرعة ما يوقف الحركة.
                if let (
                    Motion::Joystick { heading, speed, .. },
                    Some(Motion::Joystick { here, heading: old_heading, speed: old_speed }),
                ) = (&motion, self.motion.as_mut())
                {
                    let now = Instant::now();
                    if self.sink.is_some() && !self.paused {
                        let dt = (now - self.last_tick).as_secs_f64().min(3.0);
                        *here = destination(*here, *old_heading, *old_speed * dt);
                    }
                    self.last_tick = now;
                    (*old_heading, *old_speed) = (*heading, *speed);
                    if self.sink.is_none() {
                        self.begin_connect(Duration::ZERO);
                    }
                    return;
                }
                self.motion = Some(motion);
                self.paused = false;
                self.last_tick = Instant::now();
                if self.sink.is_some() {
                    self.send().await;
                } else {
                    self.begin_connect(Duration::ZERO);
                }
            }
            Command::SetSpeed(v) => {
                if let Some(m) = self.motion.as_mut() {
                    m.set_speed(v);
                }
            }
            Command::Pause(p) => self.paused = p,
            Command::Stop(reply) => {
                self.motion = None;
                self.paused = false;
                if self.sink.is_some() {
                    let first = self.clear().await;
                    if first.is_ok() {
                        let _ = reply.send(first);
                        return;
                    }
                }
                if self.dirty {
                    // الاتصال مقطوع: نتصل من جديد عشان نرجّع الموقع الحقيقي
                    self.pending_stop.push(reply);
                    self.begin_connect(Duration::ZERO);
                } else {
                    let _ = reply.send(Ok(()));
                }
            }
        }
    }
}

async fn run(mut commands: mpsc::UnboundedReceiver<Command>, status: Arc<Mutex<Status>>) {
    let (outcome, mut outcomes) = mpsc::unbounded_channel();
    let mut state = State {
        status,
        connector: None,
        sink: None,
        motion: None,
        paused: false,
        last_tick: Instant::now(),
        since_send: 0,
        attempt: 0,
        connecting: false,
        failures: 0,
        waiting: Vec::new(),
        pending_stop: Vec::new(),
        dirty: false,
        outcome,
    };
    let mut ticker = interval(TICK);
    ticker.set_missed_tick_behavior(MissedTickBehavior::Delay);
    loop {
        tokio::select! {
            biased;
            command = commands.recv() => match command {
                Some(c) => state.handle(c).await,
                None => return,
            },
            Some((id, result)) = outcomes.recv() => {
                if id == state.attempt {
                    match result {
                        Ok(sink) => state.connected(sink).await,
                        Err(e) => state.connection_failed(e),
                    }
                }
            }
            _ = ticker.tick() => state.tick().await,
        }
        state.publish();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::geo::distance;
    use crate::motion::{Route, RouteMode};

    /// جهاز وهمي: يسجل كل شي ويقدر "ينقطع".
    #[derive(Default)]
    struct Fake {
        log: Mutex<Vec<Point>>,
        clears: Mutex<u32>,
        connects: Mutex<u32>,
        broken: Mutex<bool>,
        refuse: Mutex<Option<CoreError>>,
    }
    struct FakeSink(Arc<Fake>);
    impl Sink for FakeSink {
        fn set(&mut self, p: Point) -> BoxFuture<Result<()>> {
            let f = self.0.clone();
            Box::pin(async move {
                if *f.broken.lock().unwrap() {
                    return Err(CoreError::new(UNREACHABLE, "cut"));
                }
                f.log.lock().unwrap().push(p);
                Ok(())
            })
        }
        fn clear(&mut self) -> BoxFuture<Result<()>> {
            let f = self.0.clone();
            Box::pin(async move {
                if *f.broken.lock().unwrap() {
                    return Err(CoreError::new(UNREACHABLE, "cut"));
                }
                *f.clears.lock().unwrap() += 1;
                Ok(())
            })
        }
    }
    struct FakeConnector(Arc<Fake>);
    impl Connector for FakeConnector {
        fn connect(&self) -> BoxFuture<Result<Box<dyn Sink>>> {
            let f = self.0.clone();
            Box::pin(async move {
                *f.connects.lock().unwrap() += 1;
                sleep(Duration::from_millis(300)).await;
                if let Some(e) = f.refuse.lock().unwrap().clone() {
                    return Err(e);
                }
                if *f.broken.lock().unwrap() {
                    return Err(CoreError::new(UNREACHABLE, "down"));
                }
                Ok(Box::new(FakeSink(f.clone())) as Box<dyn Sink>)
            })
        }
    }

    const A: Point = Point { lat: 21.46263, lon: 40.461 };

    fn setup() -> (Arc<Fake>, Engine) {
        let fake = Arc::new(Fake::default());
        let engine = Engine::spawn();
        engine.configure(Arc::new(FakeConnector(fake.clone())));
        (fake, engine)
    }
    fn route(speed: f64) -> Motion {
        let points = [A, destination(A, 90.0, 1000.0)];
        Motion::Route(Route::new(&points, speed, RouteMode::Once, false).unwrap())
    }
    async fn secs(n: u64) {
        sleep(Duration::from_millis(n * 1000 + 50)).await;
    }

    #[tokio::test(start_paused = true)]
    async fn hold_is_sent_and_kept_alive_then_cleared() {
        let (fake, engine) = setup();
        engine.connect().await.unwrap();
        engine.start(Motion::Hold(A));
        secs(30).await;
        let n = fake.log.lock().unwrap().len();
        assert!((9..=12).contains(&n), "{n}");
        assert!(fake.log.lock().unwrap().iter().all(|p| *p == A));
        assert_eq!(engine.status().acknowledged as usize, n);
        engine.stop().await.unwrap();
        assert_eq!(*fake.clears.lock().unwrap(), 1);
        secs(10).await;
        assert_eq!(fake.log.lock().unwrap().len(), n, "no updates after stop");
        assert_eq!(engine.status().motion, 0);
    }

    #[tokio::test(start_paused = true)]
    async fn route_reaches_device_step_by_step_and_holds_destination() {
        let (fake, engine) = setup();
        engine.start(route(20.0)); // يتصل لحاله
        secs(70).await;
        let log = fake.log.lock().unwrap().clone();
        assert!(log.windows(2).all(|w| distance(w[0], w[1]) < 21.5));
        let end = destination(A, 90.0, 1000.0);
        assert!(distance(*log.last().unwrap(), end) < 0.01);
        let s = engine.status();
        assert!(s.finished && s.link == CONNECTED && (s.travelled - s.total).abs() < 0.01);
    }

    #[tokio::test(start_paused = true)]
    async fn pause_and_speed_change() {
        let (_, engine) = setup();
        engine.start(route(10.0));
        secs(10).await;
        engine.pause(true);
        secs(1).await;
        let at = engine.status().travelled;
        secs(20).await;
        assert_eq!(engine.status().travelled, at);
        engine.pause(false);
        engine.set_speed(20.0);
        secs(10).await;
        let moved = engine.status().travelled - at;
        assert!((180.0..=221.0).contains(&moved), "{moved}");
    }

    #[tokio::test(start_paused = true)]
    async fn reconnects_without_jumping() {
        let (fake, engine) = setup();
        engine.start(route(10.0));
        secs(10).await;
        *fake.broken.lock().unwrap() = true;
        secs(20).await;
        assert_eq!(engine.status().link, RECONNECTING);
        assert!(engine.status().error.is_some());
        *fake.broken.lock().unwrap() = false;
        secs(20).await;
        assert_eq!(engine.status().link, CONNECTED);
        assert!(engine.status().error.is_none());
        let log = fake.log.lock().unwrap().clone();
        assert!(log.windows(2).all(|w| distance(w[0], w[1]) < 21.0), "no teleport after a drop");
    }

    #[tokio::test(start_paused = true)]
    async fn stop_while_cut_restores_real_location() {
        let (fake, engine) = setup();
        engine.start(Motion::Hold(A));
        secs(5).await;
        *fake.broken.lock().unwrap() = true;
        assert!(engine.stop().await.is_err());
        *fake.broken.lock().unwrap() = false;
        engine.stop().await.unwrap();
        assert_eq!(*fake.clears.lock().unwrap(), 1);
    }

    #[tokio::test(start_paused = true)]
    async fn user_errors_do_not_loop() {
        let (fake, engine) = setup();
        *fake.refuse.lock().unwrap() =
            Some(CoreError::new(NEEDS_CRYPTEX_IMAGE, "developer image"));
        assert_eq!(engine.connect().await.unwrap_err().code, NEEDS_CRYPTEX_IMAGE);
        engine.start(Motion::Hold(A));
        secs(120).await;
        assert_eq!(*fake.connects.lock().unwrap(), 2);
        assert_eq!(engine.status().link, OFF);
        // بعد التركيب: اتصال واحد يكمل الموقع المطلوب
        *fake.refuse.lock().unwrap() = None;
        engine.connect().await.unwrap();
        secs(1).await;
        assert_eq!(fake.log.lock().unwrap().first(), Some(&A));
    }

    #[tokio::test(start_paused = true)]
    async fn joystick_continues_from_current_place() {
        let (fake, engine) = setup();
        let stick = |heading| Motion::Joystick { here: A, heading, speed: 2.0 };
        engine.start(stick(0.0));
        secs(10).await;
        engine.start(stick(90.0));
        secs(10).await;
        let log = fake.log.lock().unwrap().clone();
        assert!(log.windows(2).all(|w| distance(w[0], w[1]) < 2.2));
        let last = *log.last().unwrap();
        assert!(last.lat > A.lat && last.lon > A.lon);
    }

    #[tokio::test(start_paused = true)]
    async fn joystick_moves_while_finger_keeps_changing_direction() {
        let (_, engine) = setup();
        engine.connect().await.unwrap();
        for i in 0..100 {
            let heading = 45.0 + (i % 5) as f64;
            engine.start(Motion::Joystick { here: A, heading, speed: 2.0 });
            sleep(Duration::from_millis(100)).await;
        }
        secs(1).await;
        let moved = distance(A, engine.status().sample.unwrap().point);
        assert!((19.0..=23.0).contains(&moved), "{moved}");
    }

    #[tokio::test]
    async fn no_pairing_file_is_reported() {
        let engine = Engine::spawn();
        assert_eq!(engine.connect().await.unwrap_err().code, BAD_PAIRING_FILE);
    }
}
