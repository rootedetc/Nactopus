//! Shared presentation widgets for the Flint-inspired wizard.
#![allow(dead_code)]

use super::theme::Palette;
use crate::model::{CheckResult, CheckStatus};
use gpui_kit::component::button::{Button, ButtonVariants as _};
use gpui_kit::base::TestSupportExt as _;
use gpui_kit::component::{Disableable as _, Icon, IconName, Sizable as _};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;

pub fn card(p: &Palette) -> Div {
    div()
        .flex()
        .flex_col()
        .bg(p.bg_primary)
        .border_1()
        .border_color(p.border_subtle)
        .rounded(px(12.))
}

pub fn pill(_p: &Palette, label: impl Into<SharedString>, fg: Hsla, bg: Hsla) -> Div {
    div()
        .flex()
        .items_center()
        .gap_1()
        .px(px(8.))
        .py(px(3.))
        .rounded(px(6.))
        .bg(bg)
        .text_size(px(12.))
        .font_weight(FontWeight::MEDIUM)
        .text_color(fg)
        .child(label.into())
}

pub fn status_pill(p: &Palette, text: impl Into<SharedString>, tone: Tone) -> Div {
    let (fg, bg) = tone.colors(p);
    pill(p, text, fg, bg)
}

#[derive(Clone, Copy)]
pub enum Tone {
    Neutral,
    Info,
    Positive,
    Warning,
    Negative,
}

impl Tone {
    pub fn colors(self, p: &Palette) -> (Hsla, Hsla) {
        match self {
            Tone::Neutral => (p.text_secondary, p.bg_neutral_subtle),
            Tone::Info => (p.text_accent, p.bg_info_subtle),
            Tone::Positive => (p.text_positive, p.bg_positive_subtle),
            Tone::Warning => (p.text_warning, p.bg_warning_subtle),
            Tone::Negative => (p.text_negative, p.bg_negative_subtle),
        }
    }
}

pub fn hint(p: &Palette, text: impl Into<SharedString>) -> Div {
    div()
        .text_size(px(13.))
        .line_height(px(18.))
        .text_color(p.text_secondary)
        .child(text.into())
}

pub fn body(p: &Palette, text: impl Into<SharedString>) -> Div {
    div()
        .text_size(px(14.))
        .line_height(px(21.))
        .text_color(p.text_primary)
        .child(text.into())
}

pub fn section_heading(
    p: &Palette,
    text: impl Into<SharedString>,
) -> gpui_kit::base::ObservedElement<Stateful<Div>> {
    let text = text.into();
    div()
        .id(format!("section-heading:{text}"))
        .test_support()
        .role(Role::Heading)
        .aria_level(2)
        .aria_label(text.clone())
        .text_size(px(16.))
        .font_weight(FontWeight::SEMIBOLD)
        .text_color(p.text_primary)
        .child(text)
}

pub fn kv_row(p: &Palette, key: impl Into<SharedString>, value: impl Into<SharedString>) -> Div {
    div()
        .flex()
        .flex_wrap()
        .items_start()
        .gap_4()
        .py(px(7.))
        .border_b_1()
        .border_color(p.border_subtle)
        .child(
            div()
                .w(px(150.))
                .flex_none()
                .text_size(px(13.))
                .text_color(p.text_secondary)
                .child(key.into()),
        )
        .child(
            div()
                .flex_1()
                .min_w(px(180.))
                .text_size(px(13.))
                .line_height(px(19.))
                .text_color(p.text_primary)
                .child(value.into()),
        )
}

pub fn mono(p: &Palette, text: impl Into<SharedString>) -> Div {
    div()
        .text_size(px(13.))
        .line_height(px(18.))
        .text_color(p.text_primary)
        .child(text.into())
}

pub fn notice_box(
    p: &Palette,
    id: impl Into<ElementId>,
    tone: Tone,
    title: impl Into<SharedString>,
    message: impl Into<SharedString>,
) -> gpui_kit::Stateful<Div> {
    let (fg, bg) = tone.colors(p);
    let icon = match tone {
        Tone::Positive => IconName::CircleCheck,
        Tone::Warning => IconName::TriangleAlert,
        Tone::Negative => IconName::CircleX,
        Tone::Info => IconName::Info,
        Tone::Neutral => IconName::Info,
    };
    div()
        .id(id)
        .when(matches!(tone, Tone::Negative), |d| d.role(Role::Alert))
        .flex()
        .gap_3()
        .items_start()
        .p(px(12.))
        .rounded(px(10.))
        .bg(bg)
        .border_1()
        .border_color(fg.opacity(0.25))
        .child(
            Icon::new(icon)
                .small()
                .text_color(fg)
                .mt(px(1.)),
        )
        .child(
            div()
                .flex()
                .flex_col()
                .gap_1()
                .flex_1()
                .min_w_0()
                .child(
                    div()
                        .text_size(px(13.))
                        .font_weight(FontWeight::SEMIBOLD)
                        .text_color(fg)
                        .child(title.into()),
                )
                .child(
                    div()
                        .text_size(px(13.))
                        .line_height(px(18.))
                        .text_color(p.text_primary)
                        .child(message.into()),
                ),
        )
}

pub fn button_primary(id: impl Into<ElementId>, label: impl Into<SharedString>, enabled: bool) -> Button {
    Button::new(id)
        .primary()
        .label(label)
        .h(px(34.))
        .disabled(!enabled)
}

pub fn button_secondary(id: impl Into<ElementId>, label: impl Into<SharedString>) -> Button {
    Button::new(id)
        .secondary()
        .label(label)
        .h(px(34.))
}

pub fn button_ghost(id: impl Into<ElementId>, label: impl Into<SharedString>) -> Button {
    Button::new(id)
        .ghost()
        .label(label)
        .h(px(30.))
}

pub fn button_danger(id: impl Into<ElementId>, label: impl Into<SharedString>) -> Button {
    Button::new(id)
        .danger()
        .label(label)
        .h(px(34.))
}

pub fn status_label(status: CheckStatus) -> &'static str {
    status.label()
}

pub fn status_tone(status: CheckStatus) -> Tone {
    match status {
        CheckStatus::Pending => Tone::Neutral,
        CheckStatus::Pass => Tone::Positive,
        CheckStatus::Blocked => Tone::Negative,
        CheckStatus::RecoveryRequired => Tone::Warning,
        CheckStatus::Unknown => Tone::Warning,
    }
}

pub fn check_row(p: &Palette, check: &CheckResult) -> Div {
    let tone = status_tone(check.status);
    let (fg, bg) = tone.colors(p);
    let icon = match check.status {
        CheckStatus::Pass => IconName::CircleCheck,
        CheckStatus::Blocked => IconName::CircleX,
        CheckStatus::RecoveryRequired => IconName::CircleAlert,
        CheckStatus::Unknown => IconName::CircleAlert,
        CheckStatus::Pending => IconName::CircleAlert,
    };
    div()
        .flex()
        .gap_3()
        .items_start()
        .p(px(12.))
        .border_b_1()
        .border_color(p.border_subtle)
        .child(
            div()
                .flex()
                .items_center()
                .justify_center()
                .size(px(24.))
                .rounded(px(7.))
                .bg(bg)
                .flex_none()
                .child(Icon::new(icon).small().text_color(fg)),
        )
        .child(
            div()
                .flex()
                .flex_col()
                .gap_1()
                .flex_1()
                .min_w_0()
                .child(
                    div()
                        .flex()
                        .flex_wrap()
                        .items_center()
                        .justify_between()
                        .gap_2()
                        .child(
                            div()
                                .text_size(px(13.5))
                                .font_weight(FontWeight::MEDIUM)
                                .text_color(p.text_primary)
                                .child(check.title.clone()),
                        )
                        .child(pill(p, check.status.label(), fg, bg)),
                )
                .child(
                    div()
                        .flex()
                        .flex_col()
                        .gap_1()
                        .text_size(px(13.))
                        .line_height(px(18.))
                        .text_color(p.text_secondary)
                        .child(format!("Observed: {}", check.observed))
                        .child(format!("Expected: {}", check.expected))
                        .child(div().text_color(p.text_tertiary).child(check.detail.clone())),
                ),
        )
}

pub fn step_badge(p: &Palette, index: usize, active: bool, done: bool, current_is_error: bool) -> Div {
    let bg = if active {
        p.bg_accent
    } else if done {
        p.bg_positive_subtle
    } else {
        p.bg_neutral_subtle
    };
    let fg = if active {
        p.text_on_color
    } else if done {
        p.text_positive
    } else if current_is_error {
        p.text_negative
    } else {
        p.text_secondary
    };
    div()
        .flex()
        .items_center()
        .justify_center()
        .size(px(24.))
        .rounded_full()
        .bg(bg)
        .text_size(px(12.))
        .font_weight(FontWeight::SEMIBOLD)
        .text_color(fg)
        .child(if done && !active {
            Icon::new(IconName::Check).xsmall().text_color(fg).into_any_element()
        } else {
            format!("{}", index + 1).into_any_element()
        })
}

pub fn divider(p: &Palette) -> Div {
    div().h(px(1.)).w_full().bg(p.border_subtle)
}

pub fn symbol(data: &'static [u8], size: f32, color: Hsla) -> Icon {
    Icon::empty().data(data).with_size(px(size)).text_color(color)
}
