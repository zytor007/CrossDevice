//! Local-only placement simulation. Never opens a control session.
use super::screens::Screens;
use cd_geometry::{Layout, MonitorInfo, Rotation, Side};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;

#[derive(Deserialize, Clone)]
pub struct Display {
    pub width: u32,
    pub height: u32,
    pub scale: f64,
    pub mm_w: Option<f64>,
    pub mm_h: Option<f64>,
    pub rotation: Option<u16>,
}
impl Display {
    fn monitor(&self, id: &str) -> Option<MonitorInfo> {
        if !(1..=65536).contains(&self.width)
            || !(1..=65536).contains(&self.height)
            || !(0.25..=10.).contains(&self.scale)
        {
            return None;
        }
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
        Some(
            MonitorInfo::new(
                id,
                (self.width as f64 * self.scale).round() as u32,
                (self.height as f64 * self.scale).round() as u32,
                self.width,
                self.height,
                w,
                h,
            )
            .rotated(rotation),
        )
    }
}

#[derive(Deserialize)]
pub struct Placement {
    pub source: Display,
    pub target: Option<Display>,
    pub side: Side,
    pub dead: u8,
    pub position: u8,
}

#[derive(Debug, Serialize)]
pub struct Preview {
    pub entry: Option<[u32; 2]>,
    pub estimated: bool,
}
impl Placement {
    pub fn preview(&self) -> Option<Preview> {
        if self.dead > 40 || self.position > 100 {
            return None;
        }
        let a = self.source.monitor("a")?;
        let other = self.target.as_ref().unwrap_or(&self.source);
        let b = other.monitor("b")?;
        let (w, h) = (a.display_w_mm(), a.display_h_mm());
        let (bw, bh) = (b.display_w_mm(), b.display_h_mm());
        let (x, y) = match self.side {
            Side::Left => (-bw, (h - bh) / 2.),
            Side::Right => (w, (h - bh) / 2.),
            Side::Top => ((w - bw) / 2., -bh),
            Side::Bottom => ((w - bw) / 2., h),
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

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn four_sides_scale_rotation_dead_zones_and_invalid_samples() {
        let display = Display {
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
