//! Flint-inspired palette adapted from the @daleanthony reference mockup's
//! exported Flint Design System tokens. No third-party fonts or logos are
//! bundled; the app uses the system UI font and Nactopus-owned artwork.
#![allow(dead_code)]

use gpui::Hsla;
use gpui_kit::component::theme::{Theme, ThemeMode};
use gpui_kit::*;

#[derive(Clone, Copy)]
pub struct Palette {
    pub dark: bool,
    pub high_contrast: bool,
    pub bg_body: Hsla,
    pub bg_primary: Hsla,
    pub bg_primary_hover: Hsla,
    pub bg_secondary: Hsla,
    pub bg_secondary_hover: Hsla,
    pub bg_accent: Hsla,
    pub bg_accent_hover: Hsla,
    pub bg_accent_subtle: Hsla,
    pub bg_positive: Hsla,
    pub bg_positive_subtle: Hsla,
    pub bg_warning: Hsla,
    pub bg_warning_subtle: Hsla,
    pub bg_negative: Hsla,
    pub bg_negative_subtle: Hsla,
    pub bg_info_subtle: Hsla,
    pub bg_neutral_subtle: Hsla,
    pub bg_inverse: Hsla,
    pub text_primary: Hsla,
    pub text_secondary: Hsla,
    pub text_tertiary: Hsla,
    pub text_accent: Hsla,
    pub text_positive: Hsla,
    pub text_warning: Hsla,
    pub text_negative: Hsla,
    pub text_on_color: Hsla,
    pub border_primary: Hsla,
    pub border_subtle: Hsla,
    pub border_strong: Hsla,
    pub border_accent: Hsla,
    pub focus_ring: Hsla,
    pub overlay: Hsla,
    pub shadow: Hsla,
}

pub fn color(hex: u32, alpha: f32) -> Hsla {
    let mut color: Hsla = rgb(hex & 0x00ff_ffff).into();
    color.a = alpha;
    color
}

pub fn palette(dark: bool, high_contrast: bool) -> Palette {
    if high_contrast {
        if dark {
            Palette {
                dark,
                high_contrast,
                bg_body: color(0x0a0a0a, 1.0),
                bg_primary: color(0x101010, 1.0),
                bg_primary_hover: color(0x1c1c1c, 1.0),
                bg_secondary: color(0x181818, 1.0),
                bg_secondary_hover: color(0x262626, 1.0),
                bg_accent: color(0x9eb1ff, 1.0),
                bg_accent_hover: color(0xc4d0ff, 1.0),
                bg_accent_subtle: color(0x1a2550, 1.0),
                bg_positive: color(0x4fd18b, 1.0),
                bg_positive_subtle: color(0x0f2f20, 1.0),
                bg_warning: color(0xffb066, 1.0),
                bg_warning_subtle: color(0x3a2008, 1.0),
                bg_negative: color(0xff7b7d, 1.0),
                bg_negative_subtle: color(0x451218, 1.0),
                bg_info_subtle: color(0x1a2550, 1.0),
                bg_neutral_subtle: color(0x252525, 1.0),
                bg_inverse: color(0xffffff, 1.0),
                text_primary: color(0xffffff, 1.0),
                text_secondary: color(0xd8d8d8, 1.0),
                text_tertiary: color(0xb0b0b0, 1.0),
                text_accent: color(0xc4d0ff, 1.0),
                text_positive: color(0x6ee7a6, 1.0),
                text_warning: color(0xffb066, 1.0),
                text_negative: color(0xff9a9c, 1.0),
                text_on_color: color(0x0a0a0a, 1.0),
                border_primary: color(0x8a8a8a, 1.0),
                border_subtle: color(0x5c5c5c, 1.0),
                border_strong: color(0xd0d0d0, 1.0),
                border_accent: color(0xc4d0ff, 1.0),
                focus_ring: color(0xffe066, 1.0),
                overlay: color(0x000000, 0.78),
                shadow: color(0x000000, 0.55),
            }
        } else {
            Palette {
                dark,
                high_contrast,
                bg_body: color(0xffffff, 1.0),
                bg_primary: color(0xffffff, 1.0),
                bg_primary_hover: color(0xf2f2f2, 1.0),
                bg_secondary: color(0xf7f7f7, 1.0),
                bg_secondary_hover: color(0xe8e8e8, 1.0),
                bg_accent: color(0x173fc4, 1.0),
                bg_accent_hover: color(0x1033a8, 1.0),
                bg_accent_subtle: color(0xe4ecff, 1.0),
                bg_positive: color(0x0f6b3c, 1.0),
                bg_positive_subtle: color(0xdff5e8, 1.0),
                bg_warning: color(0x8f3600, 1.0),
                bg_warning_subtle: color(0xffefd6, 1.0),
                bg_negative: color(0xb3151a, 1.0),
                bg_negative_subtle: color(0xffe4e5, 1.0),
                bg_info_subtle: color(0xe4ecff, 1.0),
                bg_neutral_subtle: color(0xeeeeee, 1.0),
                bg_inverse: color(0x000000, 1.0),
                text_primary: color(0x000000, 1.0),
                text_secondary: color(0x2e2e2e, 1.0),
                text_tertiary: color(0x4a4a4a, 1.0),
                text_accent: color(0x1033a8, 1.0),
                text_positive: color(0x0b5a31, 1.0),
                text_warning: color(0x8f3600, 1.0),
                text_negative: color(0xa30f14, 1.0),
                text_on_color: color(0xffffff, 1.0),
                border_primary: color(0x4a4a4a, 1.0),
                border_subtle: color(0x8a8a8a, 1.0),
                border_strong: color(0x202020, 1.0),
                border_accent: color(0x1033a8, 1.0),
                focus_ring: color(0x173fc4, 1.0),
                overlay: color(0x000000, 0.62),
                shadow: color(0x000000, 0.28),
            }
        }
    } else if dark {
        Palette {
            dark,
            high_contrast,
            bg_body: color(0x111111, 1.0),
            bg_primary: color(0x191919, 1.0),
            bg_primary_hover: color(0x222222, 1.0),
            bg_secondary: color(0x181818, 1.0),
            bg_secondary_hover: color(0x2a2a2a, 1.0),
            bg_accent: color(0x4a63d4, 1.0),
            bg_accent_hover: color(0x3e58bc, 1.0),
            bg_accent_subtle: color(0x182449, 1.0),
            bg_positive: color(0x1f7a4d, 1.0),
            bg_positive_subtle: color(0x132d21, 1.0),
            bg_warning: color(0xb34500, 1.0),
            bg_warning_subtle: color(0x331e0b, 1.0),
            bg_negative: color(0xd63a3f, 1.0),
            bg_negative_subtle: color(0x3b1219, 1.0),
            bg_info_subtle: color(0x182449, 1.0),
            bg_neutral_subtle: color(0x2a2a2a, 1.0),
            bg_inverse: color(0xeeeeee, 1.0),
            text_primary: color(0xeeeeee, 1.0),
            text_secondary: color(0xb4b4b4, 1.0),
            text_tertiary: color(0x8a8a8a, 1.0),
            text_accent: color(0x9eb1ff, 1.0),
            text_positive: color(0x4fd18b, 1.0),
            text_warning: color(0xff801f, 1.0),
            text_negative: color(0xec5d5e, 1.0),
            text_on_color: color(0xffffff, 1.0),
            border_primary: color(0x484848, 1.0),
            border_subtle: color(0x313131, 1.0),
            border_strong: color(0x606060, 1.0),
            border_accent: color(0x9eb1ff, 1.0),
            focus_ring: color(0x5472e4, 1.0),
            overlay: color(0x000000, 0.7),
            shadow: color(0x000000, 0.5),
        }
    } else {
        Palette {
            dark,
            high_contrast,
            bg_body: color(0xfcfcfc, 1.0),
            bg_primary: color(0xffffff, 1.0),
            bg_primary_hover: color(0xf9f9f9, 1.0),
            bg_secondary: color(0xf7f7f7, 1.0),
            bg_secondary_hover: color(0xf0f0f0, 1.0),
            bg_accent: color(0x3358d4, 1.0),
            bg_accent_hover: color(0x3e63dd, 1.0),
            bg_accent_subtle: color(0xedf2fe, 1.0),
            bg_positive: color(0x1f7a4d, 1.0),
            bg_positive_subtle: color(0xe6f6eb, 1.0),
            bg_warning: color(0xb34500, 1.0),
            bg_warning_subtle: color(0xffefd6, 1.0),
            bg_negative: color(0xd63a3f, 1.0),
            bg_negative_subtle: color(0xfeebec, 1.0),
            bg_info_subtle: color(0xedf2fe, 1.0),
            bg_neutral_subtle: color(0xf0f0f0, 1.0),
            bg_inverse: color(0x202020, 1.0),
            text_primary: color(0x202020, 1.0),
            text_secondary: color(0x646464, 1.0),
            text_tertiary: color(0x767676, 1.0),
            text_accent: color(0x3358d4, 1.0),
            text_positive: color(0x1a6b42, 1.0),
            text_warning: color(0xb34500, 1.0),
            text_negative: color(0xce2c31, 1.0),
            text_on_color: color(0xffffff, 1.0),
            border_primary: color(0xd9d9d9, 1.0),
            border_subtle: color(0xe8e8e8, 1.0),
            border_strong: color(0xbbbbbb, 1.0),
            border_accent: color(0x3a5bc7, 1.0),
            focus_ring: color(0x3358d4, 1.0),
            overlay: color(0x000000, 0.5),
            shadow: color(0x000000, 0.16),
        }
    }
}

pub fn apply_kit_theme(cx: &mut App, dark: bool, high_contrast: bool) {
    let p = palette(dark, high_contrast);
    Theme::change(if dark { ThemeMode::Dark } else { ThemeMode::Light }, None, cx);
    Theme::update(cx, |theme| {
        theme.radius = px(8.0);
        theme.radius_lg = px(12.0);
        theme.background = p.bg_body;
        theme.foreground = p.text_primary;
        theme.border = p.border_primary;
        theme.input = p.bg_primary;
        theme.primary = p.bg_accent;
        theme.primary_foreground = p.text_on_color;
        theme.primary_hover = p.bg_accent_hover;
        theme.primary_active = p.bg_accent_hover;
        theme.accent = p.bg_accent_subtle;
        theme.accent_foreground = p.text_accent;
        theme.secondary = p.bg_secondary;
        theme.secondary_foreground = p.text_primary;
        theme.secondary_hover = p.bg_secondary_hover;
        theme.muted = p.bg_secondary;
        theme.muted_foreground = p.text_secondary;
        theme.danger = p.bg_negative;
        theme.danger_foreground = p.text_on_color;
        theme.danger_hover = p.bg_negative;
        theme.danger_active = p.bg_negative;
        theme.success = p.bg_positive;
        theme.success_foreground = p.text_on_color;
        theme.success_hover = p.bg_positive;
        theme.success_active = p.bg_positive;
        theme.warning = p.bg_warning;
        theme.warning_foreground = p.text_on_color;
        theme.warning_hover = p.bg_warning;
        theme.warning_active = p.bg_warning;
        theme.info = p.bg_accent;
        theme.info_foreground = p.text_on_color;
        theme.info_hover = p.bg_accent_hover;
        theme.info_active = p.bg_accent_hover;
        theme.ring = p.focus_ring;
        theme.caret = p.text_primary;
        theme.button = p.bg_primary;
        theme.button_hover = p.bg_primary_hover;
        theme.button_active = p.bg_secondary;
        theme.button_foreground = p.text_primary;
        theme.button_primary = p.bg_accent;
        theme.button_primary_hover = p.bg_accent_hover;
        theme.button_primary_active = p.bg_accent_hover;
        theme.button_primary_foreground = p.text_on_color;
        theme.button_secondary = p.bg_secondary;
        theme.button_secondary_hover = p.bg_secondary_hover;
        theme.button_secondary_active = p.bg_secondary_hover;
        theme.button_secondary_foreground = p.text_primary;
        theme.button_danger = p.bg_negative;
        theme.button_danger_hover = p.bg_negative;
        theme.button_danger_active = p.bg_negative;
        theme.button_danger_foreground = p.text_on_color;
        theme.popover = p.bg_primary;
        theme.popover_foreground = p.text_primary;
        theme.colors.list = p.bg_primary;
        theme.list_hover = p.bg_primary_hover;
        theme.list_active = p.bg_accent_subtle;
        theme.list_active_border = p.border_accent;
        theme.list_even = p.bg_secondary;
        theme.list_head = p.bg_secondary;
        theme.sidebar = p.bg_secondary;
        theme.sidebar_foreground = p.text_primary;
        theme.sidebar_border = p.border_subtle;
        theme.sidebar_accent = p.bg_accent_subtle;
        theme.sidebar_accent_foreground = p.text_accent;
        theme.sidebar_primary = p.bg_accent;
        theme.sidebar_primary_foreground = p.text_on_color;
        theme.title_bar = p.bg_primary;
        theme.title_bar_border = p.border_subtle;
        theme.status_bar = p.bg_primary;
        theme.status_bar_border = p.border_subtle;
        theme.tab_bar = p.bg_secondary;
        theme.tab_active = p.bg_primary;
        theme.tab_active_foreground = p.text_primary;
        theme.tab_foreground = p.text_secondary;
        theme.overlay = p.overlay;
        theme.window_border = p.border_subtle;
        theme.progress_bar = p.bg_accent;
        theme.switch = color(0xcecece, 1.0);
        theme.switch_thumb = p.bg_primary;
        theme.selection = color(0x3358d4, 0.22);
        theme.scrollbar = color(0x000000, 0.0);
        theme.scrollbar_thumb = color(0x8d8d8d, 0.55);
        theme.scrollbar_thumb_hover = color(0x646464, 0.75);
        theme.red = p.text_negative;
        theme.green = p.text_positive;
        theme.blue = p.bg_accent;
        theme.yellow = p.text_warning;
    });
}

#[cfg(test)]
mod tests {
    use super::{palette, Palette};
    use gpui_kit::Hsla;

    /// Convert an Hsla to sRGB components (0.0–1.0), ignoring alpha.
    fn to_srgb(c: Hsla) -> (f32, f32, f32) {
        let rgba = c.to_rgb();
        (rgba.r, rgba.g, rgba.b)
    }

    /// WCAG 2.1 relative luminance from sRGB components.
    fn relative_luminance(r: f32, g: f32, b: f32) -> f32 {
        fn linearize(c: f32) -> f32 {
            if c <= 0.03928 {
                c / 12.92
            } else {
                ((c + 0.055) / 1.055).powf(2.4)
            }
        }
        0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    /// WCAG 2.1 contrast ratio between two colors (1.0–21.0).
    fn contrast_ratio(fg: Hsla, bg: Hsla) -> f32 {
        let (r1, g1, b1) = to_srgb(fg);
        let (r2, g2, b2) = to_srgb(bg);
        let l1 = relative_luminance(r1, g1, b1);
        let l2 = relative_luminance(r2, g2, b2);
        let lighter = l1.max(l2);
        let darker = l1.min(l2);
        (lighter + 0.05) / (darker + 0.05)
    }

    /// Assert a foreground/background pair meets a minimum contrast ratio.
    fn assert_contrast(palette_name: &str, pair_name: &str, fg: Hsla, bg: Hsla, min: f32) {
        let ratio = contrast_ratio(fg, bg);
        assert!(
            ratio >= min,
            "{palette_name}: {pair_name} contrast {ratio:.2}:1 is below required {min:.2}:1"
        );
    }

    /// All text and UI component foreground/background pairs that must meet
    /// WCAG 2.1 AA (4.5:1 for normal text, 3:1 for UI components/focus rings).
    fn verify_palette(p: &Palette, name: &str) {
        // Normal text (4.5:1)
        assert_contrast(name, "text_primary on bg_primary", p.text_primary, p.bg_primary, 4.5);
        assert_contrast(name, "text_primary on bg_secondary", p.text_primary, p.bg_secondary, 4.5);
        assert_contrast(name, "text_primary on bg_body", p.text_primary, p.bg_body, 4.5);
        assert_contrast(name, "text_secondary on bg_primary", p.text_secondary, p.bg_primary, 4.5);
        assert_contrast(name, "text_secondary on bg_secondary", p.text_secondary, p.bg_secondary, 4.5);
        assert_contrast(name, "text_secondary on bg_body", p.text_secondary, p.bg_body, 4.5);
        assert_contrast(name, "text_tertiary on bg_primary", p.text_tertiary, p.bg_primary, 4.5);
        assert_contrast(name, "text_on_color on bg_accent", p.text_on_color, p.bg_accent, 4.5);
        assert_contrast(name, "text_on_color on bg_accent_hover", p.text_on_color, p.bg_accent_hover, 4.5);
        assert_contrast(name, "text_on_color on bg_positive", p.text_on_color, p.bg_positive, 4.5);
        assert_contrast(name, "text_on_color on bg_negative", p.text_on_color, p.bg_negative, 4.5);
        assert_contrast(name, "text_on_color on bg_warning", p.text_on_color, p.bg_warning, 4.5);
        assert_contrast(name, "text_accent on bg_accent_subtle", p.text_accent, p.bg_accent_subtle, 4.5);
        assert_contrast(name, "text_accent on bg_info_subtle", p.text_accent, p.bg_info_subtle, 4.5);
        assert_contrast(name, "text_positive on bg_positive_subtle", p.text_positive, p.bg_positive_subtle, 4.5);
        assert_contrast(name, "text_warning on bg_warning_subtle", p.text_warning, p.bg_warning_subtle, 4.5);
        assert_contrast(name, "text_negative on bg_negative_subtle", p.text_negative, p.bg_negative_subtle, 4.5);
        assert_contrast(name, "text_negative on bg_primary", p.text_negative, p.bg_primary, 4.5);
        assert_contrast(name, "text_secondary on bg_neutral_subtle", p.text_secondary, p.bg_neutral_subtle, 4.5);
        assert_contrast(name, "text_secondary on bg_accent_subtle", p.text_secondary, p.bg_accent_subtle, 4.5);

        // UI components and focus indicators (3:1)
        assert_contrast(name, "focus_ring on bg_primary", p.focus_ring, p.bg_primary, 3.0);
        assert_contrast(name, "border_accent on bg_primary", p.border_accent, p.bg_primary, 3.0);
    }

    #[test]
    fn dark_palette_passes_wcag_aa() {
        verify_palette(&palette(true, false), "dark");
    }

    #[test]
    fn light_palette_passes_wcag_aa() {
        verify_palette(&palette(false, false), "light");
    }

    #[test]
    fn high_contrast_dark_palette_passes_wcag_aa() {
        verify_palette(&palette(true, true), "high_contrast_dark");
    }

    #[test]
    fn high_contrast_light_palette_passes_wcag_aa() {
        verify_palette(&palette(false, true), "high_contrast_light");
    }

    #[test]
    fn all_four_palettes_pass_wcag_aa() {
        for (dark, hc, name) in [
            (true, false, "dark"),
            (false, false, "light"),
            (true, true, "high_contrast_dark"),
            (false, true, "high_contrast_light"),
        ] {
            verify_palette(&palette(dark, hc), name);
        }
    }
}
