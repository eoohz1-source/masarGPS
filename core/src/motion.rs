//! محرك الحركة: يحسب وين لازم يكون الجهاز بعد كل نبضة زمن.

use crate::geo::{Point, angle_delta, bearing, destination, distance};
use rand::RngExt;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RouteMode {
    Once,
    Loop,
    PingPong,
}

#[derive(Debug, Clone)]
pub struct Route {
    points: Vec<Point>,
    /// المسافة التراكمية عند كل نقطة.
    cumulative: Vec<f64>,
    travelled: f64,
    forward: bool,
    mode: RouteMode,
    speed: f64,
    natural: bool,
    factor: f64,
    finished: bool,
}

impl Route {
    pub fn new(points: &[Point], speed: f64, mode: RouteMode, natural: bool) -> Option<Self> {
        if points.iter().any(|p| !p.is_valid()) {
            return None;
        }
        let mut clean: Vec<Point> = Vec::with_capacity(points.len());
        for p in points {
            if clean.last().is_none_or(|l| distance(*l, *p) > 0.05) {
                clean.push(*p);
            }
        }
        // الدوران يحتاج يرجع للبداية بحركة متصلة، مو قفزة.
        if mode == RouteMode::Loop
            && clean.len() > 1
            && distance(clean[0], clean[clean.len() - 1]) > 0.05
        {
            clean.push(clean[0]);
        }
        if clean.len() < 2 {
            return None;
        }
        let mut cumulative = vec![0.0];
        for w in clean.windows(2) {
            cumulative.push(cumulative[cumulative.len() - 1] + distance(w[0], w[1]));
        }
        Some(Self {
            points: clean,
            cumulative,
            travelled: 0.0,
            forward: true,
            mode,
            speed,
            natural,
            factor: 1.0,
            finished: false,
        })
    }

    pub fn total(&self) -> f64 {
        self.cumulative[self.cumulative.len() - 1]
    }

    fn locate(&self) -> (Point, f64) {
        let d = self.travelled.clamp(0.0, self.total());
        let i = self
            .cumulative
            .partition_point(|c| *c <= d)
            .clamp(1, self.points.len() - 1);
        let (a, b) = (self.points[i - 1], self.points[i]);
        let along = d - self.cumulative[i - 1];
        let segment = self.cumulative[i] - self.cumulative[i - 1];
        let here = if segment - along < 1e-6 { b } else { destination(a, bearing(a, b), along) };
        let heading = bearing(a, b);
        (here, if self.forward { heading } else { (heading + 180.0) % 360.0 })
    }

    fn advance(&mut self, dt: f64) -> f64 {
        if self.finished {
            return 0.0;
        }
        if self.natural {
            // تغيّر ناعم بالسرعة ضمن ±15%
            let step = rand::rng().random_range(-0.05..0.05);
            self.factor = (self.factor + step).clamp(0.85, 1.15);
        } else {
            self.factor = 1.0;
        }
        let speed = self.speed * self.factor;
        let total = self.total();
        let step = speed * dt;
        match self.mode {
            RouteMode::Once => {
                self.travelled += step;
                if self.travelled >= total {
                    self.travelled = total;
                    self.finished = true;
                }
            }
            RouteMode::Loop => self.travelled = (self.travelled + step) % total,
            RouteMode::PingPong => {
                // نحوّلها لموضع على مسار ذهاب وعودة طوله ضعف المسار
                let phase = if self.forward { self.travelled } else { 2.0 * total - self.travelled };
                let phase = (phase + step) % (2.0 * total);
                self.forward = phase < total;
                self.travelled = if self.forward { phase } else { 2.0 * total - phase };
            }
        }
        speed
    }
}

#[derive(Debug, Clone)]
pub struct Wander {
    center: Point,
    radius: f64,
    here: Point,
    heading: f64,
    target: Point,
    speed: f64,
}

impl Wander {
    pub fn new(center: Point, radius: f64, speed: f64) -> Self {
        let mut w = Self { center, radius, here: center, heading: 0.0, target: center, speed };
        w.pick_target();
        w.heading = bearing(w.here, w.target);
        w
    }

    fn pick_target(&mut self) {
        let mut rng = rand::rng();
        // الجذر يوزع النقاط بالتساوي على مساحة الدائرة
        let r = self.radius * 0.9 * rng.random_range(0.0f64..1.0).sqrt();
        self.target = destination(self.center, rng.random_range(0.0..360.0), r);
    }

    fn advance(&mut self, dt: f64) -> f64 {
        let step = self.speed * dt;
        if distance(self.here, self.target) <= (step * 3.0).max(3.0) {
            self.pick_target();
        }
        let want = bearing(self.here, self.target);
        // لفّة محدودة كل ثانية = منحنيات ناعمة
        let turn = angle_delta(self.heading, want).clamp(-35.0 * dt, 35.0 * dt);
        self.heading = (self.heading + turn).rem_euclid(360.0);
        let mut next = destination(self.here, self.heading, step);
        if distance(self.center, next) > self.radius {
            self.pick_target();
            self.heading = bearing(self.here, self.center);
            next = destination(self.here, self.heading, step);
            if distance(self.center, next) > self.radius {
                next = self.center;
            }
        }
        self.here = next;
        self.speed
    }
}

#[derive(Debug, Clone)]
pub enum Motion {
    Hold(Point),
    Route(Route),
    Wander(Wander),
    Joystick { here: Point, heading: f64, speed: f64 },
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Sample {
    pub point: Point,
    pub heading: f64,
    pub speed: f64,
}

impl Motion {
    pub fn kind(&self) -> i32 {
        match self {
            Motion::Hold(_) => 1,
            Motion::Route(_) => 2,
            Motion::Wander(_) => 3,
            Motion::Joystick { .. } => 4,
        }
    }

    pub fn sample(&self) -> Sample {
        match self {
            Motion::Hold(p) => Sample { point: *p, heading: 0.0, speed: 0.0 },
            Motion::Route(r) => {
                let (point, heading) = r.locate();
                let speed = if r.finished { 0.0 } else { r.speed * r.factor };
                Sample { point, heading, speed }
            }
            Motion::Wander(w) => Sample { point: w.here, heading: w.heading, speed: w.speed },
            Motion::Joystick { here, heading, speed } => {
                Sample { point: *here, heading: *heading, speed: *speed }
            }
        }
    }

    pub fn advance(&mut self, dt: f64) {
        match self {
            Motion::Hold(_) => {}
            Motion::Route(r) => {
                r.advance(dt);
            }
            Motion::Wander(w) => {
                w.advance(dt);
            }
            Motion::Joystick { here, heading, speed } => {
                if *speed > 0.0 {
                    *here = destination(*here, *heading, *speed * dt);
                }
            }
        }
    }

    pub fn set_speed(&mut self, value: f64) {
        match self {
            Motion::Hold(_) => {}
            Motion::Route(r) => r.speed = value,
            Motion::Wander(w) => w.speed = value,
            Motion::Joystick { speed, .. } => *speed = value,
        }
    }

    /// (المقطوع، الإجمالي) بالمتر.
    pub fn progress(&self) -> (f64, f64) {
        match self {
            Motion::Route(r) => (r.travelled, r.total()),
            _ => (0.0, 0.0),
        }
    }

    pub fn finished(&self) -> bool {
        matches!(self, Motion::Route(r) if r.finished)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const TAIF: Point = Point { lat: 21.46263, lon: 40.46100 };

    fn line() -> Vec<Point> {
        vec![TAIF, destination(TAIF, 90.0, 1000.0), destination(destination(TAIF, 90.0, 1000.0), 0.0, 500.0)]
    }

    #[test]
    fn geodesy_known_distance() {
        let riyadh = Point::new(24.7136, 46.6753);
        let makkah = Point::new(21.4225, 39.8262);
        let d = distance(riyadh, makkah);
        assert!((d - 790_000.0).abs() < 10_000.0, "{d}");
        let p = destination(TAIF, 47.0, 1234.0);
        assert!((distance(TAIF, p) - 1234.0).abs() < 0.01);
        assert!((bearing(TAIF, p) - 47.0).abs() < 0.01);
    }

    #[test]
    fn crosses_antimeridian() {
        let a = Point::new(0.0, 179.999);
        let b = Point::new(0.0, -179.999);
        assert!((distance(a, b) - 222.4).abs() < 1.0);
        let mut m = Motion::Route(Route::new(&[a, b], 50.0, RouteMode::Once, false).unwrap());
        for _ in 0..3 {
            m.advance(1.0);
        }
        assert!(m.sample().point.is_valid());
        assert!((distance(a, m.sample().point) - 150.0).abs() < 0.5);
    }

    #[test]
    fn route_moves_at_requested_speed_and_arrives() {
        let pts = line();
        // 60 كم/س
        let v = 60.0 / 3.6;
        let mut m = Motion::Route(Route::new(&pts, v, RouteMode::Once, false).unwrap());
        assert!(distance(m.sample().point, TAIF) < 0.001);
        let mut last = m.sample().point;
        let mut secs = 0;
        while !m.finished() {
            m.advance(1.0);
            let p = m.sample().point;
            assert!(distance(last, p) <= v + 0.01);
            last = p;
            secs += 1;
            assert!(secs < 1000);
        }
        assert!((90..=91).contains(&secs), "{secs}"); // 1500م ÷ 16.67
        assert!(distance(last, pts[2]) < 0.01);
        assert_eq!(m.sample().speed, 0.0);
    }

    #[test]
    fn loop_has_no_jumps() {
        let mut m = Motion::Route(Route::new(&line(), 25.0, RouteMode::Loop, false).unwrap());
        let mut last = m.sample().point;
        for _ in 0..1000 {
            m.advance(1.0);
            let p = m.sample().point;
            assert!(distance(last, p) <= 25.1);
            last = p;
        }
        assert!(!m.finished());
    }

    #[test]
    fn ping_pong_turns_around_even_with_huge_steps() {
        let pts = line();
        let mut m = Motion::Route(Route::new(&pts, 30.0, RouteMode::PingPong, false).unwrap());
        for _ in 0..55 {
            m.advance(1.0); // 1650م: وصل النهاية ورجع 150م
        }
        assert!((m.progress().0 - 1350.0).abs() < 0.5);
        m.advance(100_000.0);
        assert!(m.progress().0 >= 0.0 && m.progress().0 <= m.progress().1);
    }

    #[test]
    fn natural_speed_stays_in_band() {
        let mut r = Route::new(&line(), 1.4, RouteMode::Loop, true).unwrap();
        for _ in 0..2000 {
            let v = r.advance(1.0);
            assert!((1.4 * 0.849..=1.4 * 1.151).contains(&v));
        }
    }

    #[test]
    fn wander_never_leaves_circle() {
        for (radius, speed) in [(20.0, 1.4), (200.0, 1.4), (500.0, 5.0), (2000.0, 16.0)] {
            let mut m = Motion::Wander(Wander::new(TAIF, radius, speed));
            let mut last = TAIF;
            let mut far: f64 = 0.0;
            for _ in 0..20_000 {
                m.advance(1.0);
                let p = m.sample().point;
                assert!(distance(TAIF, p) <= radius + 0.01);
                assert!(distance(last, p) <= speed + 0.01 || p == TAIF);
                far = far.max(distance(TAIF, p));
                last = p;
            }
            assert!(far > radius * 0.4, "radius {radius}: {far}");
        }
    }

    #[test]
    fn rejects_bad_routes() {
        assert!(Route::new(&[TAIF], 1.0, RouteMode::Once, false).is_none());
        assert!(Route::new(&[TAIF, TAIF], 1.0, RouteMode::Loop, false).is_none());
        assert!(Route::new(&[TAIF, Point::new(f64::NAN, 0.0)], 1.0, RouteMode::Once, false).is_none());
    }

    #[test]
    fn joystick() {
        let mut m = Motion::Joystick { here: TAIF, heading: 0.0, speed: 2.0 };
        m.advance(5.0);
        assert!((distance(TAIF, m.sample().point) - 10.0).abs() < 0.01);
        assert!(m.sample().point.lat > TAIF.lat);
    }
}
