//! Resolve a local edge to a request for the *current* input session.
//! A layout is local configuration. No peer can overwrite the monitor mapping.

use super::Command;
use cd_geometry::{Crossing, Layout, Side};
use std::collections::HashMap;

pub struct Screens {
    layout: Layout,
    owners: HashMap<String, String>,
}

impl Screens {
    pub fn new(layout: Layout, owners: HashMap<String, String>) -> Option<Self> {
        if layout.screens.is_empty()
            || !layout.validate().is_empty()
            || layout.screens.len() != owners.len()
            || layout
                .screens
                .iter()
                .any(|s| owners.get(&s.id).is_none_or(String::is_empty))
        {
            return None;
        }
        Some(Self { layout, owners })
    }

    /// A stale display sample or ambiguous seam must never request control.
    pub fn request(
        &self,
        revision: u64,
        local: &str,
        peer: &str,
        monitor: &str,
        side: Side,
        along_mm: f64,
    ) -> Option<(Command, Crossing)> {
        if revision != self.layout.revision
            || local == peer
            || !along_mm.is_finite()
            || self.owners.get(monitor)? != local
        {
            return None;
        }
        let pairs = self.layout.pair_edges();
        let unique = |id: &str, side| {
            pairs
                .iter()
                .filter(|pair| pair.segment_of(id, side).is_some() && pair.contains_along(along_mm))
                .count()
                == 1
        };
        let route = self.layout.check_roundtrip(monitor, side, along_mm)?;
        if !unique(monitor, side)
            || !unique(&route.outbound.target_id, route.outbound.target_side)
            || self.owners.get(&route.outbound.target_id)? != peer
            || route.inbound.target_id != monitor
            || !(0.0..=2.0).contains(&route.error_px)
        {
            return None;
        }
        Some((Command::Edge, route.outbound))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use cd_geometry::MonitorInfo;

    #[test]
    fn edges_require_fresh_unambiguous_layout_and_selected_peer() {
        let screen = |id, x, y| MonitorInfo::new(id, 1920, 1080, 960, 540, 480., 270.).at(x, y);
        let layout = Layout::new(vec![
            screen("a", 0., 0.),
            screen("b", 490., 0.),
            screen("c", 490., 270.),
        ]);
        let owners = HashMap::from([
            ("a".into(), "local".into()),
            ("b".into(), "peer".into()),
            ("c".into(), "other".into()),
        ]);
        let screens = Screens::new(layout.clone(), owners.clone()).unwrap();
        let request =
            |version, peer, pos| screens.request(version, "local", peer, "a", Side::Right, pos);
        let (cmd, crossing) = request(1, "peer", 135.).unwrap();
        assert!(matches!(cmd, Command::Edge));
        assert_eq!(crossing.target_id, "b");
        assert!(request(2, "peer", 135.).is_none());
        assert!(request(1, "other", 135.).is_none());
        assert!(request(1, "peer", f64::NAN).is_none());
        assert!(request(1, "peer", 400.).is_none());
        let mut gap = layout;
        gap.screens[1].origin_mm.x = 600.;
        assert!(Screens::new(gap, owners)
            .unwrap()
            .request(1, "local", "peer", "a", Side::Right, 135.)
            .is_none());
    }
}
