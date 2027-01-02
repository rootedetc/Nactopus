//! Nactopus desktop installer core and GPUI presentation.

pub mod backup;
pub mod controller;
pub mod diagnostics;
pub mod endpoint;
pub mod helper_process;
pub mod hostkey;
pub mod model;
pub mod protocol;
pub mod ssh;
pub mod tour;
pub mod ui;
pub mod worker;
pub mod version {
    pub const VERSION: &str = env!("CARGO_PKG_VERSION");
    pub const FIRMWARE: &str = "44.07.33.32";
    pub const PRODUCT: &str = "Nactopus Installer";
}

use std::borrow::Cow;
use gpui_kit::{AssetSource, SharedString};

/// Application assets: the default GPUI Kit Lucide icon set plus the
/// Nactopus-owned SVG crest. No third-party fonts or logos are embedded.
pub struct AppAssets;

impl AssetSource for AppAssets {
    fn load(&self, path: &str) -> gpui_kit::Result<Option<Cow<'static, [u8]>>> {
        if path == "nactopus-logo.svg" {
            return Ok(Some(Cow::Borrowed(include_bytes!(
                "../../ui/assets/nactopus-logo.svg"
            ))));
        }
        gpui_kit::assets::Assets.load(path)
    }

    fn list(&self, path: &str) -> gpui_kit::Result<Vec<SharedString>> {
        gpui_kit::assets::Assets.list(path)
    }
}
