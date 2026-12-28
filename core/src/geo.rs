//! حسابات جغرافية بسيطة على كرة أرضية.

pub const EARTH_RADIUS_M: f64 = 6_371_008.8;

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Point {
    pub lat: f64,
    pub lon: f64,
}

impl Point {
    pub fn new(lat: f64, lon: f64) -> Self {
        Self { lat, lon }
    }

    pub fn is_valid(&self) -> bool {
        self.lat.is_finite()
            && self.lon.is_finite()
            && self.lat.abs() <= 90.0
            && self.lon.abs() <= 180.0
    }
}

pub fn wrap_lon(lon: f64) -> f64 {
    (lon + 540.0).rem_euclid(360.0) - 180.0
}

/// المسافة بالمتر (haversine).
pub fn distance(a: Point, b: Point) -> f64 {
    let (la, lb) = (a.lat.to_radians(), b.lat.to_radians());
    let dlat = lb - la;
    let dlon = (b.lon - a.lon).to_radians();
    let h = (dlat / 2.0).sin().powi(2) + la.cos() * lb.cos() * (dlon / 2.0).sin().powi(2);
    2.0 * EARTH_RADIUS_M * h.sqrt().min(1.0).asin()
}

/// اتجاه الحركة من a إلى b بالدرجات (0 = شمال، 90 = شرق).
pub fn bearing(a: Point, b: Point) -> f64 {
    let (la, lb) = (a.lat.to_radians(), b.lat.to_radians());
    let dlon = (b.lon - a.lon).to_radians();
    let y = dlon.sin() * lb.cos();
    let x = la.cos() * lb.sin() - la.sin() * lb.cos() * dlon.cos();
    y.atan2(x).to_degrees().rem_euclid(360.0)
}

/// النقطة اللي نوصلها إذا مشينا `meters` باتجاه `bearing_deg`.
pub fn destination(from: Point, bearing_deg: f64, meters: f64) -> Point {
    let d = meters / EARTH_RADIUS_M;
    let b = bearing_deg.to_radians();
    let la = from.lat.to_radians();
    let lat = (la.sin() * d.cos() + la.cos() * d.sin() * b.cos()).asin();
    let lon = from.lon.to_radians()
        + (b.sin() * d.sin() * la.cos()).atan2(d.cos() - la.sin() * lat.sin());
    Point::new(lat.to_degrees(), wrap_lon(lon.to_degrees()))
}

/// أصغر فرق بين اتجاهين، بين -180 و 180.
pub fn angle_delta(from: f64, to: f64) -> f64 {
    (to - from + 540.0).rem_euclid(360.0) - 180.0
}
