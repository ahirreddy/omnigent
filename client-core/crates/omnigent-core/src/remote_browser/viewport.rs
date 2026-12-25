//! Viewport and device-pixel-ratio handling.

use omnigent_protocol::remote_browser::Viewport;

use super::input::{MAX_DPR, MAX_VIEWPORT_EDGE, MIN_DPR, MIN_VIEWPORT_EDGE};
use crate::macros::{build, choose, fmt, methods, pub_structs};

pub_structs! {
    #[derive(Debug, Clone, Copy, PartialEq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "RemotePlacement"))] pub struct Placement { pub x: f64, pub y: f64, pub width: f64, pub height: f64, pub scale: f64 }
}

/// Aspect-fits `viewport` into a `view_width` × `view_height` view, centred.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export(name = "remote_viewport_placement"))]
pub fn place(viewport: &Viewport, view_width: f64, view_height: f64) -> Option<Placement> {
    let (w, h) = (f64::from(viewport.w), f64::from(viewport.h));
    if !(view_width.is_finite() && view_height.is_finite())
        || view_width <= 0.0
        || view_height <= 0.0
        || w <= 0.0
        || h <= 0.0
    {
        return None;
    }
    let scale = (view_width / w).min(view_height / h);
    let (width, height) = (w * scale, h * scale);
    Some(
        build! { Placement { x: (view_width - width) / 2.0, y: (view_height - height) / 2.0, width, height, scale } },
    )
}

impl Placement {
    methods! {
        #[must_use] pub fn to_viewport(&self, x: f64, y: f64) -> Option<(f64, f64)> => "The viewport CSS px under a view point, or `None` in the letterbox bars." {
            let (lx, ly) = (x - self.x, y - self.y);
            ((0.0..=self.width).contains(&lx) && (0.0..=self.height).contains(&ly)).then_some((lx / self.scale, ly / self.scale))
        }
        #[must_use] pub fn to_viewport_clamped(&self, x: f64, y: f64) -> (f64, f64) => "Like [`Self::to_viewport`], but clamps points in the bars to the nearest edge (for drags that leave the video)." {
            ((x - self.x).clamp(0.0, self.width) / self.scale, (y - self.y).clamp(0.0, self.height) / self.scale)
        }
    }
}

/// The viewport "Fit to window" requests for a view of `view_width` × `view_height` points: the view size in CSS px, clamped to the protocol bounds, at DPR 1, or 2 for "sharp text".
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export(name = "remote_viewport_fit"))]
pub fn fit_to_window(view_width: f64, view_height: f64, sharp_text: bool) -> Option<Viewport> {
    if !(view_width.is_finite() && view_height.is_finite()) || view_width < 1.0 || view_height < 1.0
    {
        return None;
    }
    // Parsing the rounded, clamped value converts it without an `as` cast.
    let edge = |v: f64| {
        fmt! { "{:.0}", v.round().clamp(f64::from(MIN_VIEWPORT_EDGE), f64::from(MAX_VIEWPORT_EDGE)) }.parse::<u32>().ok()
    };
    Some(
        build! { Viewport { w: edge(view_width)?, h: edge(view_height)?, dpr: choose! { sharp_text => 2.0; 1.0 } } },
    )
}

/// The viewport "Mobile size" requests (design doc section 16.1).
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export(name = "remote_viewport_mobile"))]
pub fn match_view(view_width: f64, view_height: f64, screen_scale: f64) -> Option<Viewport> {
    screen_scale
        .is_finite()
        .then(|| fit_to_window(view_width, view_height, false))
        .flatten()
        .map(|v| Viewport {
            dpr: screen_scale.clamp(MIN_DPR, MAX_DPR),
            ..v
        })
}

methods! {
    #[must_use] pub fn video_pixels(viewport: &Viewport, scale: f64) -> (f64, f64) => "Device pixels of the encoded video for `viewport` at encode `scale`." {
        let factor = viewport.dpr * scale;
        (f64::from(viewport.w) * factor, f64::from(viewport.h) * factor)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{asserts, eqs};

    #[test]
    fn place_fit_and_match_view() {
        let vp = Viewport {
            w: 1280,
            h: 800,
            dpr: 1.0,
        };
        let (p, clamped, kb) = (
            place(&vp, 640.0, 600.0).unwrap(),
            fit_to_window(100.0, 9000.0, false).unwrap(),
            match_view(852.0, 120.0, 3.0).unwrap(),
        );
        asserts! {
            (p.scale - 0.5).abs() < 1e-9; (p.y - 100.0).abs() < 1e-9;
            place(&vp, 0.0, 10.0).is_none(); fit_to_window(f64::NAN, 1.0, false).is_none();
            (match_view(1180.0, 820.0, 4.0).unwrap().dpr - 3.0).abs() < f64::EPSILON;
            (match_view(1180.0, 820.0, 0.5).unwrap().dpr - 1.0).abs() < f64::EPSILON;
            match_view(0.0, 820.0, 2.0).is_none(); match_view(390.0, 820.0, f64::NAN).is_none();
        }
        eqs! {
            (p.to_viewport(320.0, 300.0), p.to_viewport(320.0, 50.0)) => (Some((640.0, 400.0)), None);
            p.to_viewport_clamped(320.0, 50.0) => (640.0, 0.0);
            fit_to_window(1440.4, 899.6, true) => Some(Viewport { w: 1440, h: 900, dpr: 2.0 });
            (clamped.w, clamped.h, kb.w, kb.h) => (200, 3840, 852, 200);
            video_pixels(&vp, 0.5) => (640.0, 400.0);
            match_view(393.0, 659.6, 3.0) => Some(Viewport { w: 393, h: 660, dpr: 3.0 });
        }
    }
}
