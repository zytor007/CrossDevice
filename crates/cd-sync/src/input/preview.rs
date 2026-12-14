//! Geometry shared by offline previews and authorized, session-local routes.
use super::screens::Screens;
use cd_geometry::{Layout, MonitorInfo, Rotation, Side};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;

pub use cd_proto::collaboration::Display;
use cd_proto::collaboration::InputEvent;

trait Geometry {
    fn monitor(&self, id: &str) -> Option<MonitorInfo>;
}
impl Geometry for Display {
    fn monitor(&self, id: &str) -> Option<MonitorInfo> {
        if !(1..=65536).contains(&self.width)
            || !(1..=65536).contains(&self.height)
            || self.x.unsigned_abs() > 1_048_576
            || self.y.unsigned_abs() > 1_048_576
            || !(0.25..=10.).contains(&self.scale)
        {
            return None;
        }
        let (pw, ph) = match (self.pixels_w, self.pixels_h) {
            (Some(w @ 1..=131072), Some(h @ 1..=131072)) => (w, h),
            (None, None) => (
                (self.width as f64 * self.scale).round() as u32,
                (self.height as f64 * self.scale).round() as u32,
            ),
            _ => return None,
        };
        let rotation = match self.rotation.unwrap_or(0) {
            0 => Rotation::Deg0,
            90 => Rotation::Deg90,
            180 => Rotation::Deg180,
            270 => Rotation::Deg270,
            _ => return None,
        };
        let (w, h) = match (self.mm_w, self.mm_h) {
            (Some(w), Some(h)) if (10.0..=20000.).contains(&w) && (10.0..=20000.).contains(&h) => {
                (w, h)
            }
            (None, None) => (
                f64::from(self.width) * 25.4 / 96.,
                f64::from(self.height) * 25.4 / 96.,
            ),
            _ => return None,
        };
        let (w, h) = if rotation.swaps_axes() {
            (h, w)
        } else {
            (w, h)
        };
        Some(MonitorInfo::new(id, pw, ph, self.width, self.height, w, h).rotated(rotation))
    }
}

#[derive(Deserialize, Clone)]
pub struct Placement {
    pub source: Display,
    pub target: Option<Display>,
    pub side: Side,
    pub dead: u8,
    #[serde(default)]
    pub offset: i8,
    pub position: u8,
}

#[derive(Debug, Serialize)]
pub struct Preview {
    pub entry: Option<[u32; 2]>,
    pub estimated: bool,
}
impl Placement {
    pub fn preview(&self) -> Option<Preview> {
        if self.dead > 40 || self.position > 100 || self.offset.unsigned_abs() > 100 {
            return None;
        }
        let a = self.source.monitor("a")?;
        let other = self.target.as_ref().unwrap_or(&self.source);
        let b = other.monitor("b")?;
        let (w, h) = (a.display_w_mm(), a.display_h_mm());
        let (bw, bh) = (b.display_w_mm(), b.display_h_mm());
        // Offset is a signed percentage of the source edge, from centered.
        let dx = (w - bw) / 2. + w * f64::from(self.offset) / 100.;
        let dy = (h - bh) / 2. + h * f64::from(self.offset) / 100.;
        let (x, y) = match self.side {
            Side::Left => (-bw, dy),
            Side::Right => (w, dy),
            Side::Top => (dx, -bh),
            Side::Bottom => (dx, h),
        };
        let along = if self.side.is_vertical() { h } else { w } * f64::from(self.position) / 100.;
        let layout = Layout::new(vec![a, b.at(x, y)]);
        let screens = Screens::new(
            layout,
            HashMap::from([("a".into(), "local".into()), ("b".into(), "peer".into())]),
        )?;
        let entry = screens
            .request(1, "local", "peer", "a", self.side, along)
            .filter(|(_, c)| {
                (f64::from(self.dead)..=100. - f64::from(self.dead)).contains(&(100. * c.overlap_t))
            })
            .map(|(_, c)| {
                [
                    c.target_logical.x.round() as u32,
                    c.target_logical.y.round() as u32,
                ]
            });
        Some(Preview {
            entry,
            estimated: self.target.is_none() || self.source.mm_w.is_none() || other.mm_w.is_none(),
        })
    }
}

pub fn valid_snapshot(displays: &[Display]) -> bool {
    (1..=16).contains(&displays.len())
        && displays
            .iter()
            .all(|d| d.pixels_w.is_some() && d.pixels_h.is_some() && d.monitor("display").is_some())
}

/// Only a local UI may pick a pair. The revision binds both ordered monitor
/// lists, including topology, scale and orientation. A new session starts disarmed.
#[derive(Debug, Deserialize)]
pub struct Selection {
    pub revision: String,
    pub source: usize,
    pub target: usize,
    pub side: Side,
    pub offset: i8,
    pub dead: u8,
    pub position: u8,
}

pub struct Exchange {
    local: Vec<Display>,
    pub remote: Vec<Display>,
    pub revision: String,
}

impl Exchange {
    pub fn new(local: Vec<Display>, remote: Vec<Display>) -> Option<Self> {
        if !valid_snapshot(&local) || !valid_snapshot(&remote) {
            return None;
        }
        let bytes = serde_json::to_vec(&(&local, &remote)).ok()?;
        let revision = blake3::hash(&bytes).to_hex().to_string();
        Some(Self {
            local,
            remote,
            revision,
        })
    }

    pub fn select(&self, s: &Selection) -> Option<Placement> {
        if self.revision != s.revision {
            return None;
        }
        Some(Placement {
            source: self.local.get(s.source)?.clone(),
            target: Some(self.remote.get(s.target)?.clone()),
            side: s.side,
            offset: s.offset,
            dead: s.dead,
            position: s.position,
        })
    }
}

impl Placement {
    pub fn landing(&self, side: Side, position: u8) -> Option<InputEvent> {
        if side != self.side {
            return None;
        }
        let target = self.target.as_ref()?;
        let [x, y] = Self {
            position,
            ..self.clone()
        }
        .preview()?
        .entry?;
        let normalize =
            |p: u32, n: u32| (f64::from(p.min(n)) * 65535. / f64::from(n)).round() as u16;
        Some(InputEvent::Move {
            x: normalize(x, target.width),
            y: normalize(y, target.height),
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn four_sides_scale_rotation_dead_zones_and_invalid_samples() {
        let display = Display {
            x: 0,
            y: 0,
            pixels_w: None,
            pixels_h: None,
            width: 1440,
            height: 900,
            scale: 2.,
            mm_w: Some(320.),
            mm_h: Some(200.),
            rotation: Some(90),
        };
        let mut p = Placement {
            source: display,
            side: Side::Left,
            target: None,
            dead: 10,
            offset: 0,
            position: 50,
        };
        for side in [Side::Left, Side::Right, Side::Top, Side::Bottom] {
            p.side = side;
            let c = p.preview().unwrap().entry.unwrap();
            if side.is_vertical() {
                assert_eq!(c[1], 450);
            } else {
                assert_eq!(c[0], 720);
            }
        }
        for pos in [0, 9, 91, 100] {
            p.position = pos;
            assert!(p.preview().unwrap().entry.is_none());
        }
        p.position = 50;
        p.target = Some(Display {
            x: -1080,
            y: 0,
            pixels_w: Some(1080),
            pixels_h: Some(720),
            width: 1080,
            height: 720,
            scale: 1.,
            mm_w: Some(480.),
            mm_h: Some(320.),
            rotation: None,
        });
        assert_eq!(p.preview().unwrap().entry.unwrap()[0], 540);
        p.source.scale = 0.;
        assert!(p.preview().is_none());
    }
}
