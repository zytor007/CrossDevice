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
    /// Percent of the source edge, after excluding both dead zones.
    pub usable: Option<[f64; 2]>,
}
impl Placement {
    pub fn preview(&self) -> Option<Preview> {
        let (layout, length) = self.layout()?;
        let usable = self
            .usable_mm(&layout)
            .map(|span| span.map(|mm| 100. * mm / length));
        let point = self.resolve(layout, length, f64::from(self.position) / 100.)?;
        Some(Preview {
            entry: point.map(|xy| xy.map(|p| p.round() as u32)),
            estimated: self.source.mm_w.is_none()
                || self.target.as_ref().is_none_or(|d| d.mm_w.is_none()),
            usable,
        })
    }

    fn layout(&self) -> Option<(Layout, f64)> {
        if self.dead > 40 || self.offset.unsigned_abs() > 100 {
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
        Some((
            Layout::new(vec![a, b.at(x, y)]),
            if self.side.is_vertical() { h } else { w },
        ))
    }

    fn usable_mm(&self, layout: &Layout) -> Option<[f64; 2]> {
        let pair = layout
            .pair_edges()
            .into_iter()
            .find(|pair| pair.segment_of("a", self.side).is_some())?;
        let margin = pair.overlap_mm() * f64::from(self.dead) / 100.;
        Some([pair.overlap_start_mm + margin, pair.overlap_end_mm - margin])
    }

    fn resolve(&self, layout: Layout, length: f64, fraction: f64) -> Option<Option<[f64; 2]>> {
        if !(0.0..=1.).contains(&fraction) {
            return None;
        }
        let Some([lo, hi]) = self.usable_mm(&layout) else {
            return Some(None);
        };
        // Use the same inclusive endpoints as the preview. Limit tolerance
        // to floating-point noise, including when the dead zone is zero.
        let along = length * fraction;
        if along < lo - 1e-9 || along > hi + 1e-9 {
            return Some(None);
        }
        let screens = Screens::new(
            layout,
            HashMap::from([("a".into(), "local".into()), ("b".into(), "peer".into())]),
        )?;
        let entry = screens
            .request(1, "local", "peer", "a", self.side, along)
            .map(|(_, c)| [c.target_logical.x, c.target_logical.y]);
        Some(entry)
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
    /// UI-local correlation only. Never sent over the network or saved.
    #[serde(default)]
    pub request: u64,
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

/// An app pad cannot continue past its own bounds. Moving back into the pad
/// continues inward from the opposite edge. Match the exact anchor, then
/// reach the endpoints where possible without amplifying tiny movements.
#[derive(Clone, Copy)]
pub(super) struct PointerMap {
    pub(super) start: [u16; 2],
    pub(super) entry: [u16; 2],
    pub(super) side: Side,
}

impl PointerMap {
    /// A grant near a corner can leave too little room to reach an end
    /// at 2x gain. Once there is room in both directions, anchor that
    /// axis once at the current mapped point. The other axis is unchanged.
    pub(super) fn advance(&mut self, x: u16, y: u16) -> InputEvent {
        let event = self.moved(x, y);
        let InputEvent::Move { x: u, y: v } = event else {
            unreachable!()
        };
        let vertical = self.side.is_vertical();
        for (i, value, output, normal) in [(0, x, u, vertical), (1, y, v, !vertical)] {
            let reachable = |pad: u16, target: u16| {
                let position = if normal { !pad } else { pad };
                target <= position.saturating_mul(2) && !target <= (!position).saturating_mul(2)
            };
            if !reachable(self.start[i], self.entry[i]) && reachable(value, output) {
                self.start[i] = value;
                self.entry[i] = output;
            }
        }
        event
    }

    pub(super) fn moved(self, x: u16, y: u16) -> InputEvent {
        let axis = |i: usize, value: u16, normal: bool| {
            let max = u16::MAX;
            let v = if normal { max - value } else { value };
            let a = if normal {
                max - self.start[i]
            } else {
                self.start[i]
            };
            let b = self.entry[i];
            // During approval the pad may end up just one unit from a
            // corner. Stretching that unit to a whole screen causes a jump.
            let scale = |delta, from, to| {
                (f64::from(delta) * (f64::from(to) / f64::from(from)).min(2.)).round() as u16
            };
            match v.cmp(&a) {
                std::cmp::Ordering::Less => b - scale(a - v, a, b),
                std::cmp::Ordering::Equal => b,
                std::cmp::Ordering::Greater => b + scale(v - a, max - a, max - b),
            }
        };
        InputEvent::Move {
            x: axis(0, x, self.side.is_vertical()),
            y: axis(1, y, !self.side.is_vertical()),
        }
    }

    pub(super) fn first(self) -> InputEvent {
        let [x, y] = self.entry;
        InputEvent::Move { x, y }
    }
}

impl Placement {
    pub(super) fn pointer_map(&self, side: Side, start: [u16; 2]) -> Option<PointerMap> {
        if side != self.side {
            return None;
        }
        let target = self.target.as_ref()?;
        let along = if side.is_vertical() {
            start[1]
        } else {
            start[0]
        };
        let (layout, length) = self.layout()?;
        let [x, y] = self.resolve(layout, length, f64::from(along) / 65535.)??;
        let normalize = |p: f64, n: u32| (p * 65535. / f64::from(n)).round() as u16;
        Some(PointerMap {
            start,
            side,
            entry: [normalize(x, target.width), normalize(y, target.height)],
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn fractional_display() -> Placement {
        Placement {
            source: Display {
                x: -1440,
                y: 0,
                width: 1440,
                height: 900,
                pixels_w: Some(2880),
                pixels_h: Some(1800),
                scale: 2.,
                mm_w: Some(290.5680890213191),
                mm_h: Some(299.7),
                rotation: Some(90),
            },
            target: None,
            side: Side::Right,
            dead: 8,
            offset: 0,
            position: 50,
        }
    }

    #[test]
    fn fractional_overlap_includes_exact_quarter() {
        let mut p = fractional_display();
        for side in [Side::Right, Side::Left, Side::Bottom, Side::Top] {
            p.side = side;
            for offset in [-76, -75, 75, 76] {
                p.offset = offset;
                p.position = if offset > 0 { 85 } else { 15 };
                let preview = p.preview().unwrap();
                assert_eq!(
                    preview.usable.is_some(),
                    offset.abs() == 75,
                    "{side:?} {offset}"
                );
                assert_eq!(preview.entry.is_some(), preview.usable.is_some());
            }
        }
    }

    #[test]
    fn fractional_dead_zone_boundaries_match_preview() {
        let mut p = fractional_display();
        for side in [Side::Top, Side::Bottom, Side::Left, Side::Right] {
            p.side = side;
            for (offset, lo, hi) in [(25, 31, 94), (-25, 6, 69), (0, 8, 92)] {
                p.offset = offset;
                for pos in [lo - 1, lo, hi, hi + 1] {
                    p.position = pos;
                    let preview = p.preview().unwrap();
                    assert_eq!(
                        preview.entry.is_some(),
                        (lo..=hi).contains(&pos),
                        "{side:?} {offset} {pos}"
                    );
                }
            }
        }
    }

    #[test]
    fn mixed_dpi_pointer_stays_at_entry_and_reaches_both_ends() {
        let a = Display {
            x: -1920,
            y: -340,
            width: 1920,
            height: 1080,
            pixels_w: Some(3840),
            pixels_h: Some(2160),
            scale: 2.,
            mm_w: Some(480.),
            mm_h: Some(270.),
            rotation: Some(0),
        };
        let b = Display {
            x: 350,
            y: -1920,
            width: 1080,
            height: 1920,
            pixels_w: Some(1350),
            pixels_h: Some(2400),
            scale: 1.25,
            mm_w: Some(270.),
            mm_h: Some(480.),
            rotation: Some(270),
        };
        for side in [Side::Left, Side::Right, Side::Top, Side::Bottom] {
            let p = Placement {
                source: a.clone(),
                target: Some(b.clone()),
                side,
                dead: 8,
                offset: 8,
                position: 50,
            };
            let coord = |normal, along| {
                if side.is_vertical() {
                    [normal, along]
                } else {
                    [along, normal]
                }
            };
            let low = matches!(side, Side::Left | Side::Top);
            let normal = if low { 800 } else { 64735 };
            let start = coord(normal, 32001);
            let map = p.pointer_map(side, start).unwrap();
            assert_eq!(map.moved(start[0], start[1]), map.first());
            assert!(p.pointer_map(side, coord(normal, 0)).is_none());
            assert!(p.pointer_map(side, coord(normal, 65535)).is_none());
            let point = |n, t| {
                let [x, y] = coord(n, t);
                let InputEvent::Move { x, y } = map.moved(x, y) else {
                    unreachable!()
                };
                coord(x, y)
            };
            assert_eq!(point(normal, 0)[1], 0);
            assert_eq!(point(normal, 65535)[1], 65535);
            let at = point(normal, 32001);
            assert!(point(normal, 32101)[1] > at[1]);
            assert_eq!(point(32768, 32001)[0] < at[0], low);
            let other = p.pointer_map(side, coord(normal, 32101)).unwrap();
            assert_ne!(map.first(), other.first(), "sub-percent motion was lost");
        }
    }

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
