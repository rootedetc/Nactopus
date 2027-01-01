//! Per-step content for the Nactopus installer wizard.

use super::theme::Palette;
use super::widgets::*;
use super::InstallerApp;
use crate::controller::{
    BackupStatus, BrowseStatus, ChecksStatus, ConnectPhase, Dialog, ReleaseStatus,
    RestartStatus,
};
use crate::model::*;
use gpui_kit::component::button::{Button, ButtonVariants as _};
use gpui_kit::component::checkbox::Checkbox;
use gpui_kit::component::input::Input;
use gpui_kit::base::TestSupportExt as _;
use gpui_kit::component::progress::Progress;
use gpui_kit::component::radio::{Radio, RadioGroup};
use gpui_kit::component::{Disableable as _, Icon, IconName, Sizable as _};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;

pub fn render_step(
    app: &mut InstallerApp,
    p: &Palette,
    window: &mut Window,
    cx: &mut Context<InstallerApp>,
) -> AnyElement {
    match app.controller.step {
        Step::Prepare => render_prepare(app, p, window, cx),
        Step::Find => render_find(app, p, window, cx),
        Step::Connect => render_connect(app, p, window, cx),
        Step::Check => render_check(app, p, window, cx),
        Step::Review => render_review(app, p, window, cx),
        Step::Install => render_install(app, p, window, cx),
        Step::Restart => render_restart(app, p, window, cx),
        Step::Finish => render_finish(app, p, window, cx),
    }
}

fn banner_actions(
    app: &mut InstallerApp,
    p: &Palette,
    _window: &mut Window,
    cx: &mut Context<InstallerApp>,
) -> AnyElement {
    let c = &app.controller;
    let mut col = div().flex().flex_col().gap_3();
    if let Some(receipt) = c.receipt().cloned() {
        if c.step == Step::Prepare {
            let has_resume = c.pending_resume.is_some();
            col = col.child(
                notice_box(
                    p,
                    "receipt-banner",
                    Tone::Info,
                    "Pending restart receipt",
                    format!(
                        "Run {} is at {} with pin {}. {}",
                        receipt.run_id,
                        receipt.phase_title(),
                        receipt.target_pin,
                        if has_resume {
                            "Enter or select the same NAC to resume; its host key must match the saved pin."
                        } else {
                            "Select Resume, then enter the same NAC address; its host key must match the saved pin."
                        }
                    ),
                )
                .when(has_resume, |d| {
                    d.child(
                        div().mt_2().child(
                            Button::new("resume-receipt")
                                .secondary()
                                .label("Resume pending run")
                                .on_click(cx.listener(|this, _, window, cx| {
                                    if let Some(receipt) = this.controller.receipt().cloned() {
                                        this.controller.resume_receipt(receipt);
                                        this.apply_and_sync_pub(vec![], window, cx);
                                    }
                                })),
                        ),
                    )
                }),
            );
        }
    }
    col.into_any_element()
}

trait ReceiptExt {
    fn phase_title(&self) -> &'static str;
}
impl ReceiptExt for Receipt {
    fn phase_title(&self) -> &'static str {
        match self.phase {
            ReceiptPhase::AwaitingRestart => "awaiting restart",
            ReceiptPhase::Reconnecting => "reconnecting",
            ReceiptPhase::AwaitingUserCheck => "awaiting user screen check",
            ReceiptPhase::Verified => "verified",
            ReceiptPhase::NeedsRecovery => "needs recovery",
        }
    }
}

fn render_prepare(
    app: &mut InstallerApp,
    p: &Palette,
    window: &mut Window,
    cx: &mut Context<InstallerApp>,
) -> AnyElement {
    let release_status = app.controller.release.status.clone();
    let target_card = card(p)
        .id("prepare-acknowledgements")
        .test_support()
        .w_full()
        .p(px(16.))
        .gap_3()
        .child(
            Checkbox::new("ack-parked")
                .label("The vehicle is safely parked")
                .checked(app.controller.prepare.ack_parked)
                .on_change(cx.listener(|this, checked, _, cx| {
                    this.controller.set_ack_parked(*checked);
                    cx.notify();
                })),
        )
        .child(
            Checkbox::new("ack-power")
                .label("The NAC has stable power throughout setup")
                .checked(app.controller.prepare.ack_power)
                .on_change(cx.listener(|this, checked, _, cx| {
                    this.controller.set_ack_power(*checked);
                    cx.notify();
                })),
        )
        .child(
            Checkbox::new("ack-permission")
                .label("I own this NAC or have permission to service it")
                .checked(app.controller.prepare.ack_permission)
                .on_change(cx.listener(|this, checked, _, cx| {
                    this.controller.set_ack_permission(*checked);
                    cx.notify();
                })),
        );

    let release = match &release_status {
        ReleaseStatus::Verified => {
            let message = app
                .controller
                .release
                .info
                .as_ref()
                .map(|info| {
                    format!(
                        "Nactopus {} for {} firmware {} passed local verification. Hardware and firmware checks still run before installation.",
                        info.version, info.wave, info.firmware
                    )
                })
                .unwrap_or_else(|| {
                    "The installer files passed local verification. Hardware and firmware checks still run before installation.".into()
                });
            div()
                .id("release-status")
                .test_support()
                .child(notice_box(
                    p,
                    "release-verified",
                    Tone::Positive,
                    "Release verified",
                    message,
                ))
                .into_any_element()
        }
        ReleaseStatus::Pending | ReleaseStatus::Verifying => card(p)
            .id("release-status")
            .test_support()
            .w_full()
            .p(px(16.))
            .gap_3()
            .child(Progress::new("release-progress").loading(true).small())
            .child(body(
                p,
                "Checking the installer files on this computer. No connection has been made.",
            ))
            .into_any_element(),
        ReleaseStatus::Failed if app.controller.discovery_only() => div()
            .id("release-status")
            .test_support()
            .child(notice_box(
                p,
                "release-not-approved",
                Tone::Warning,
                "This build can’t install yet",
                "Release verification is incomplete. No installation files will be sent to your NAC. You can still find and check it.",
            ))
            .into_any_element(),
        ReleaseStatus::Failed => {
            let message = app
                .controller
                .release
                .error
                .as_ref()
                .map(|error| error.message.clone())
                .unwrap_or_else(|| "Release verification failed.".into());
            div()
                .id("release-status")
                .test_support()
                .child(notice_box(
                    p,
                    "release-failed",
                    Tone::Negative,
                    "Installation unavailable",
                    format!("{message} No changes have been made. Retry verification or open Diagnostics."),
                ))
                .into_any_element()
        }
    };

    let access_note = card(p)
        .w_full()
        .p(px(12.))
        .gap_2()
        .child(
            div()
                .flex()
                .flex_wrap()
                .items_center()
                .justify_between()
                .gap_3()
                .child(body(
                    p,
                    "Authorized root SSH is required. Set it up separately before connecting.",
                ))
                .child(
                    Button::new("access-requirements")
                        .ghost()
                        .small()
                        .label("Access requirements")
                        .on_click(cx.listener(|this, _, window, cx| {
                            this.controller.dialog = Some(Dialog::AuthHelp);
                            this.apply_and_sync_pub(vec![], window, cx);
                        })),
                ),
        );

    let prepare_help = card(p)
        .id("prepare-help")
        .test_support()
        .w_full()
        .p(px(16.))
        .gap_2()
        .child(section_heading(p, "What do I need?"))
        .child(body(
            p,
            format!(
                "NAC {} on firmware {}, a computer on the same Wi-Fi, and an SSH key or password that already logs in as root. The installer never creates accounts or unlocks access.",
                TARGET_WAVE, TARGET_FIRMWARE
            ),
        ));

    let release_details = if release_status == ReleaseStatus::Failed {
        let error = app.controller.release.error.as_ref();
        let explanation = match error.map(|error| error.code.as_str()) {
            Some("release_signing_unconfigured") => "The release signing key is not pinned.",
            Some("release_stock_digest_unconfigured") => {
                "The approved checksum for the original pages is not set."
            }
            Some("release_policy_missing") => "The release policy is missing.",
            _ => error
                .map(|error| error.message.as_str())
                .unwrap_or("The release could not be verified."),
        };
        Some(
            card(p)
                .id("release-details")
                .test_support()
                .w_full()
                .p(px(16.))
                .gap_2()
                .child(section_heading(p, "What’s missing"))
                .child(body(p, explanation))
                .child(hint(
                    p,
                    "Download an approved release from the Nactopus project page, then retry verification.",
                )),
        )
    } else {
        None
    };

    div()
        .flex()
        .flex_col()
        .gap_3()
        .when(app.controller.receipt().is_some(), |d| {
            d.child(banner_actions(app, p, window, cx))
        })
        .child(release)
        .when_some(release_details.filter(|_| app.show_release_details), |d, details| {
            d.child(details)
        })
        .when(release_status == ReleaseStatus::Failed, |d| {
            d.child(
                Button::new("release-details-toggle")
                    .ghost()
                    .small()
                    .label(if app.show_release_details {
                        "Hide release details"
                    } else {
                        "What’s missing"
                    })
                    .aria_expanded(app.show_release_details)
                    .on_click(cx.listener(|this, _, _, cx| {
                        this.show_release_details = !this.show_release_details;
                        cx.notify();
                    })),
            )
        })
        .child(target_card)
        .child(access_note)
        .child(
            Button::new("prepare-help-toggle")
                .ghost()
                .small()
                .label(if app.show_prepare_help {
                    "Hide requirements"
                } else {
                    "What do I need?"
                })
                .aria_expanded(app.show_prepare_help)
                .on_click(cx.listener(|this, _, _, cx| {
                    this.show_prepare_help = !this.show_prepare_help;
                    cx.notify();
                })),
        )
        .when(app.show_prepare_help, |d| d.child(prepare_help))
        .into_any_element()
}

fn render_find(
    app: &mut InstallerApp,
    p: &Palette,
    _window: &mut Window,
    cx: &mut Context<InstallerApp>,
) -> AnyElement {
    let interfaces: Vec<_> = app.controller.find.interfaces.iter()
        .filter(|i| i.private && i.up).cloned().collect();
    let selected = app.controller.find.selected_interface.clone();
    let browse_status = app.controller.find.browse;
    let listening = browse_status == BrowseStatus::Listening;
    let empty = browse_status == BrowseStatus::Empty || app.controller.find.browse_error.is_some();
    let title = if listening { "Searching for your NAC…" } else if empty { "No NAC found on Wi-Fi" }
        else if app.controller.find.candidates.is_empty() { "Search over Wi-Fi" } else { "Search complete" };
    let subtitle = if empty { "Check that the car’s display is on and joined to the same network, then try again or enter its address below." }
        else if listening { "Searching for up to 15 seconds." } else { "Look for your car on this network." };
    let mut radar = div().relative().flex().flex_none().items_center().justify_center().size(px(112.));
    for n in 0..3 {
        let ring = div().absolute().rounded_full().border_1().border_color(rgb(0x99adff))
            .size(px(60. + n as f32 * 24.)).opacity(0.65 - n as f32 * 0.18);
        radar = if listening && !cx.reduce_motion() {
            radar.child(ring.with_animation(("signal", n as usize),
                Animation::new(std::time::Duration::from_millis(1600)).repeat(),
                move |d, t| {
                    let phase = (t + n as f32 / 3.) % 1.;
                    d.size(px(44. + 68. * phase)).opacity(1. - phase)
                }))
        } else { radar.child(ring) };
    }
    let discovery_card = div().flex().items_center().justify_between().rounded(px(14.))
        .p(px(22.)).gap_3().text_color(rgb(0xffffff))
        .bg(linear_gradient(110., linear_color_stop(rgb(0x191a20), 0.), linear_color_stop(rgb(0x29365e), 1.)))
        .child(div().flex().flex_col().gap_2().flex_1().min_w_0()
            .child(div().text_size(px(19.)).font_weight(FontWeight::SEMIBOLD).child(title))
            .child(div().text_size(px(14.)).text_color(rgb(0xd0d5e5)).child(subtitle))
            .child(div().flex().mt_2().child(Button::new("browse-services").primary()
                .label(if listening { "Searching…" } else if empty { "Search again" } else { "Find my NAC" })
                .h(px(36.)).disabled(listening)
                .on_click(cx.listener(|this, _, window, cx| {
                    let effects = this.controller.browse_services();
                    this.apply_and_sync_pub(effects, window, cx);
                })))))
        .child(radar.child(symbol(include_bytes!("icons/wifi.svg"), 32., rgb(0xd2dbff).into())));
    let network = div().flex().flex_col().gap_1()
        .when(interfaces.len() > 1, |d| d.child(
            div().child(Button::new("choose-network").ghost().icon(IconName::ChevronDown)
                .label("Change network").disabled(listening)
                .on_click(cx.listener(|this, _, _, cx| {
                    this.networks_open = !this.networks_open;
                    cx.notify();
                })))))
        .when(app.networks_open && interfaces.len() > 1, |d| d.child(
            div().flex().flex_wrap().gap_2().children(interfaces.into_iter().map(|iface| {
                let active = selected.as_ref() == Some(&iface.name);
                Button::new(format!("iface-{}", iface.name)).small().disabled(listening)
                    .label(format!("{}  {}", iface.name, iface.addresses.first().cloned().unwrap_or_default()))
                    .when(active, |b| b.primary())
                    .on_click(cx.listener(move |this, _, window, cx| {
                        this.networks_open = false;
                        let effects = this.controller.set_network_interface(Some(iface.name.clone()));
                        this.apply_and_sync_pub(effects, window, cx);
                    }))
            }))));
    let candidates = app.controller.find.candidates.clone();
    let selected = app.controller.find.selected.clone();
    let selection_candidates: Vec<Candidate> = candidates.clone();
    let selected_index = candidates
        .iter()
        .position(|candidate| selected.as_ref() == Some(&candidate.endpoint));
    let candidate_group = RadioGroup::vertical("candidate-group")
        .selected_index(selected_index)
        .on_change(cx.listener(move |this, index: &usize, window, cx| {
            if let Some(candidate) = selection_candidates.get(*index).cloned() {
                let effects = this.controller.select_candidate(&candidate.endpoint);
                this.apply_and_sync_pub(effects, window, cx);
            }
        }))
        .children(candidates.iter().enumerate().map(|(ix, candidate)| {
            let is_selected = selected.as_ref() == Some(&candidate.endpoint);
            let endpoint_display = candidate.endpoint.display();
            let advertised = if candidate.advertised_name.is_empty() {
                "Unnamed SSH service".to_string()
            } else {
                candidate.advertised_name.clone()
            };
            let now_ms = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|duration| duration.as_millis() as u64)
                .unwrap_or(0);
            let age = now_ms.saturating_sub(candidate.last_seen_ms) / 1000;
            Radio::new(("candidate-row", ix as u64))
                .label(advertised.clone())
                .accessibility_label(format!("Select {advertised} at {endpoint_display}"))
                .p(px(12.))
                .rounded(px(9.))
                .border_1()
                .border_color(if is_selected {
                    p.border_accent
                } else {
                    p.border_subtle
                })
                .bg(if is_selected {
                    p.bg_accent_subtle
                } else {
                    p.bg_primary
                })
                .child(
                    div()
                        .text_size(px(12.5))
                        .line_height(px(18.))
                        .text_color(if is_selected {
                            p.text_primary
                        } else {
                            p.text_secondary
                        })
                        .child(format!(
                            "{endpoint_display} · {} · seen {age}s ago",
                            candidate.interface
                        )),
                )
        }));
    let candidate_card = div()
        .flex()
        .flex_col()
        .gap_2()
        .child(section_heading(p, "Devices found"))
        .child(hint(
            p,
            "Found on Wi-Fi in the last 15 seconds. Pick the one in your car.",
        ))
        .child(candidate_group);

    let manual_error = app.controller.find.manual_error.clone();
    let selected_label = app
        .controller
        .find
        .selected
        .as_ref()
        .map(|e| e.display());
    let manual_card = card(p)
        .w_full()
        .p(px(16.))
        .gap_3()

        .child(
            div()
                .flex()
                .flex_wrap()
                .items_end()
                .gap_3()
                .child(
                    div()
                        .flex()
                        .flex_col()
                        .gap_1()
                        .flex_1()
                        .min_w(px(180.))
                        .child(div().text_size(px(12.)).font_weight(FontWeight::MEDIUM).text_color(p.text_secondary).child("Address"))
                        .child(Input::new(&app.host_input).id("manual-host").aria_label("NAC private IP address")),
                )
                .child(
                    div()
                        .flex()
                        .flex_col()
                        .gap_1()
                        .w(px(96.))
                        .flex_none()
                        .child(div().text_size(px(12.)).font_weight(FontWeight::MEDIUM).text_color(p.text_secondary).child("Port"))
                        .child(Input::new(&app.port_input).id("manual-port").aria_label("SSH port (default 22)")),
                ),
        )
        .when_some(manual_error, |d, err| {
            d.child(notice_box(p, "manual-error", Tone::Negative, "Check the address", err.message().to_string()))
        })
        .when_some(selected_label, |d, label| {
            d.child(notice_box(
                p,
                "manual-selected",
                Tone::Positive,
                "Address ready",
                format!("{label} is selected. Confirm to read its fingerprint before any password or key is sent."),
            ))
        });

    div()
        .flex()
        .flex_col()
        .gap_4()
        .child(discovery_card)
        .when(!candidates.is_empty(), |d| d.child(candidate_card))
        .when(app.show_manual || empty, |d| d.child(manual_card))
        .child(div().flex().items_center().justify_between().flex_wrap()
            .when(!app.show_manual && !empty, |d| d.child(Button::new("manual-toggle").ghost()
                .icon(IconName::ChevronRight).label("Enter an address instead")
                .on_click(cx.listener(|this, _, _, cx| { this.show_manual = true; cx.notify(); }))))
            .child(network))
        .into_any_element()
}

fn hero_graphic(
    icon_bytes: &'static [u8],
    ring_color: u32,
    icon_color: u32,
    animate: bool,
    anim_id: &'static str,
    cx: &Context<InstallerApp>,
) -> Div {
    let mut graphic = div()
        .relative()
        .flex()
        .flex_none()
        .items_center()
        .justify_center()
        .size(px(96.));
    for n in 0..3 {
        let ring = div()
            .absolute()
            .rounded_full()
            .border_1()
            .border_color(rgb(ring_color))
            .size(px(52. + n as f32 * 20.))
            .opacity(0.55 - n as f32 * 0.16);
        graphic = if animate && !cx.reduce_motion() {
            graphic.child(ring.with_animation(
                (anim_id, n as usize),
                Animation::new(std::time::Duration::from_millis(1600)).repeat(),
                move |d, t| {
                    let phase = (t + n as f32 / 3.) % 1.;
                    d.size(px(40. + 56. * phase)).opacity(1. - phase)
                },
            ))
        } else {
            graphic.child(ring)
        };
    }
    graphic.child(symbol(icon_bytes, 28., rgb(icon_color).into()))
}

fn hero_card(
    title: impl Into<SharedString>,
    subtitle: impl Into<SharedString>,
    icon_bytes: &'static [u8],
    tone: Tone,
    animate: bool,
    anim_id: &'static str,
    cx: &Context<InstallerApp>,
) -> Div {
    let (end_bg, ring_color, icon_color) = match tone {
        Tone::Positive => (0x1b3d32, 0x6ee7b7, 0xa7f3d0),
        Tone::Warning => (0x42301b, 0xfcd34d, 0xfde68a),
        Tone::Negative => (0x421d24, 0xfca5a5, 0xfecaca),
        Tone::Info | Tone::Neutral => (0x29365e, 0x99adff, 0xd2dbff),
    };
    div()
        .flex()
        .items_center()
        .justify_between()
        .rounded(px(14.))
        .px(px(22.))
        .py(px(18.))
        .gap_4()
        .text_color(rgb(0xffffff))
        .bg(linear_gradient(
            110.,
            linear_color_stop(rgb(0x191a20), 0.),
            linear_color_stop(rgb(end_bg), 1.),
        ))
        .child(
            div()
                .flex()
                .flex_col()
                .gap_1()
                .flex_1()
                .min_w_0()
                .child(
                    div()
                        .text_size(px(19.))
                        .font_weight(FontWeight::SEMIBOLD)
                        .child(title.into()),
                )
                .child(
                    div()
                        .text_size(px(13.5))
                        .line_height(px(19.))
                        .text_color(rgb(0xd0d5e5))
                        .child(subtitle.into()),
                ),
        )
        .child(hero_graphic(icon_bytes, ring_color, icon_color, animate, anim_id, cx))
}

fn render_connect(
    app: &mut InstallerApp,
    p: &Palette,
    _window: &mut Window,
    cx: &mut Context<InstallerApp>,
) -> AnyElement {
    let endpoint = app.controller.connect.endpoint.clone();
    let phase = app.controller.connect.phase;
    let host_key = app.controller.connect.host_key.clone();
    let endpoint_display = endpoint
        .as_ref()
        .map(|e| e.display())
        .unwrap_or_else(|| "—".into());

    let (hero_title, hero_sub, hero_tone, animate) = match phase {
        ConnectPhase::ProbingIdentity => (
            "Connecting to your NAC…",
            format!("Reading the fingerprint from {endpoint_display}"),
            Tone::Info,
            true,
        ),
        ConnectPhase::Authenticating => (
            "Signing in…",
            format!("Signing in to {endpoint_display}"),
            Tone::Info,
            true,
        ),
        ConnectPhase::FirstUseTrust => (
            "Verify your NAC",
            format!("First time connecting to {endpoint_display}"),
            Tone::Warning,
            false,
        ),
        ConnectPhase::AwaitingCredentials => (
            "Sign in to your NAC",
            format!("Fingerprint checked · {endpoint_display}"),
            Tone::Info,
            false,
        ),
        ConnectPhase::Connected => (
            "Connected to your NAC",
            format!("Signed in as root · {endpoint_display}"),
            Tone::Positive,
            false,
        ),
        ConnectPhase::HostKeyChanged => (
            "Host key changed",
            format!("The fingerprint for {endpoint_display} does not match your saved key."),
            Tone::Negative,
            false,
        ),
        ConnectPhase::InsufficientPermissions => (
            "Root access required",
            "Signed in, but this account does not have root permissions.".into(),
            Tone::Warning,
            false,
        ),
        ConnectPhase::Failed => (
            "Could not connect",
            format!("Unable to reach {endpoint_display}. Check Wi-Fi and the address, then try again."),
            Tone::Negative,
            false,
        ),
        ConnectPhase::Idle => (
            "Connect to your NAC",
            endpoint_display.clone(),
            Tone::Neutral,
            false,
        ),
    };

    let mut col = div().flex().flex_col().gap_4().child(hero_card(
        hero_title,
        hero_sub,
        include_bytes!("icons/lock-keyhole.svg"),
        hero_tone,
        animate,
        "connect-pulse",
        cx,
    ));

    match phase {
        ConnectPhase::FirstUseTrust => {
            if let Some(key) = &host_key {
                col = col.child(body(
                    p,
                    "This is the SSH host key for your NAC. Trust it on first connection (or compare it with your SSH setup note if you have one). No password or key has been sent.",
                ));
                col = col.child(
                    card(p)
                        .w_full()
                        .p(px(16.))
                        .gap_3()
                        .child(
                            div()
                                .flex()
                                .items_center()
                                .justify_between()
                                .gap_2()
                                .child(
                                    div()
                                        .text_size(px(13.))
                                        .font_weight(FontWeight::MEDIUM)
                                        .text_color(p.text_secondary)
                                        .child("Key type"),
                                )
                                .child(status_pill(p, key.algorithm.clone(), Tone::Neutral)),
                        )
                        .child(section_heading(p, "Fingerprint"))
                        .child(
                            div()
                                .px(px(12.))
                                .py(px(10.))
                                .rounded(px(8.))
                                .bg(p.bg_neutral_subtle)
                                .text_size(px(13.))
                                .font_weight(FontWeight::MEDIUM)
                                .text_color(p.text_primary)
                                .child(key.fingerprint.clone()),
                        )
                        .child(
                            Checkbox::new("trust-compare")
                                .label("I compared this fingerprint and it matches")
                                .checked(app.controller.connect.trust_compared)
                                .on_change(cx.listener(|this, checked, _, cx| {
                                    this.controller.set_connect_trust_checkbox(*checked);
                                    cx.notify();
                                })),
                        ),
                );
            }
        }
        ConnectPhase::AwaitingCredentials => {
            let auth = app.controller.connect.auth_choice.clone();
            let identities = app.controller.connect.agent_identities.clone();
            let auth_error = app.controller.connect.auth_error.clone();
            let selected_auth = match &auth {
                Some(AuthChoice::Agent { .. }) => Some(0),
                Some(AuthChoice::KeyFile { .. }) => Some(1),
                Some(AuthChoice::Password) => Some(2),
                None => None,
            };
            let auth_group = RadioGroup::vertical("auth-method-group")
                .selected_index(selected_auth)
                .on_change(cx.listener(move |this, index, window, cx| {
                    let needs_identities = *index == 0
                        && this.controller.connect.agent_identities.is_empty();
                    let choice = match index {
                        0 => AuthChoice::Agent {
                            identity: this
                                .controller
                                .connect
                                .agent_identities
                                .first()
                                .map(|identity| identity.fingerprint.clone())
                                .unwrap_or_default(),
                        },
                        1 => AuthChoice::KeyFile {
                            path: this.key_path_input.read(cx).value().to_string(),
                        },
                        _ => AuthChoice::Password,
                    };
                    this.controller.set_connect_auth_choice(choice);
                    let effects = if needs_identities {
                        this.controller.list_agent_identities()
                    } else {
                        vec![]
                    };
                    this.apply_and_sync_pub(effects, window, cx);
                }))
                .child(
                    Radio::new("auth-method-agent")
                        .label("SSH agent")
                        .child(
                            div()
                                .text_size(px(12.5))
                                .text_color(if selected_auth == Some(0) {
                                    p.text_primary
                                } else {
                                    p.text_secondary
                                })
                                .child("Use a key already loaded in your SSH agent."),
                        ),
                )
                .child(
                    Radio::new("auth-method-key-file")
                        .label("Private key file")
                        .child(
                            div()
                                .text_size(px(12.5))
                                .text_color(if selected_auth == Some(1) {
                                    p.text_primary
                                } else {
                                    p.text_secondary
                                })
                                .child("Choose a private key file on this computer."),
                        ),
                )
                .child(
                    Radio::new("auth-method-password")
                        .label("Password for this session")
                        .child(
                            div()
                                .text_size(px(12.5))
                                .text_color(if selected_auth == Some(2) {
                                    p.text_primary
                                } else {
                                    p.text_secondary
                                })
                                .child("Forgotten when you close the installer."),
                        ),
                );
            let mut auth_card = card(p)
                .w_full()
                .p(px(16.))
                .gap_3()
                .child(section_heading(p, "Sign-in method"))
                .child(body(
                    p,
                    "Choose how to log in. Your password is used for this session only.",
                ))
                .child(auth_group);
            let is_keyfile = matches!(auth, Some(AuthChoice::KeyFile { .. }));
            let is_password = matches!(auth, Some(AuthChoice::Password));
            if is_keyfile {
                auth_card = auth_card
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .gap_1()
                            .child(
                                div()
                                    .text_size(px(12.))
                                    .font_weight(FontWeight::MEDIUM)
                                    .text_color(p.text_secondary)
                                    .child("Private key path"),
                            )
                            .child(
                                Input::new(&app.key_path_input)
                                    .id("key-path-input")
                                    .aria_label("Private key file path"),
                            ),
                    )
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .gap_1()
                            .child(
                                div()
                                    .text_size(px(12.))
                                    .font_weight(FontWeight::MEDIUM)
                                    .text_color(p.text_secondary)
                                    .child("Passphrase (if encrypted)"),
                            )
                            .child(
                                Input::new(&app.password_input)
                                    .id("key-passphrase-input")
                                    .aria_label("Private key passphrase")
                                    .mask_toggle(),
                            ),
                    );
            } else if is_password {
                auth_card = auth_card
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .gap_1()
                            .child(
                                div()
                                    .text_size(px(12.))
                                    .font_weight(FontWeight::MEDIUM)
                                    .text_color(p.text_secondary)
                                    .child("Root SSH password"),
                            )
                            .child(
                                Input::new(&app.password_input)
                                    .id("ssh-password-input")
                                    .aria_label("SSH password, session only")
                                    .mask_toggle(),
                            ),
                    )
                    .child(hint(p, "Used for this session only — never saved to disk."));
            } else {
                let selected_identity = match &auth {
                    Some(AuthChoice::Agent { identity }) => Some(identity.as_str()),
                    _ => None,
                };
                auth_card = auth_card.child(
                    div().flex().items_center().gap_2().child(
                        Button::new("agent-refresh")
                            .secondary()
                            .label("List agent keys")
                            .small()
                            .on_click(cx.listener(|this, _, window, cx| {
                                let effects = this.controller.list_agent_identities();
                                this.apply_and_sync_pub(effects, window, cx);
                            })),
                    ),
                );
                if identities.is_empty() {
                    auth_card = auth_card.child(hint(p, "No SSH agent keys loaded yet."));
                } else {
                    auth_card = auth_card.child(div().flex().flex_col().gap_2().children(
                        identities.iter().map(|id| {
                            let selected = selected_identity == Some(id.fingerprint.as_str());
                            let label = format!(
                                "{} · {}",
                                id.algorithm,
                                if id.comment.is_empty() {
                                    id.fingerprint.clone()
                                } else {
                                    id.comment.clone()
                                }
                            );
                            let fp = id.fingerprint.clone();
                            let mut b = Button::new(format!("agent-id-{}", id.fingerprint))
                                .label(label)
                                .small()
                                .h(px(30.));
                            b = if selected { b.primary() } else { b.secondary() };
                            b.on_click(cx.listener(move |this, _, window, cx| {
                                this.controller.set_connect_auth_choice(AuthChoice::Agent {
                                    identity: fp.clone(),
                                });
                                this.after_change_pub(window, cx);
                            }))
                        }),
                    ));
                }
            }
            if let Some(err) = &auth_error {
                auth_card = auth_card.child(notice_box(
                    p,
                    "auth-error",
                    if err.code == "auth_rejected" {
                        Tone::Negative
                    } else {
                        Tone::Warning
                    },
                    "Sign-in failed",
                    err.message.clone(),
                ));
            }
            col = col.child(auth_card);
            col = col.child(hint(
                p,
                "Setup status: Unknown until sign-in completes. Documented access evidence and your own report stay separate, and Unknown does not block installation.",
            ));
        }
        ConnectPhase::HostKeyChanged => {
            col = col.child(notice_box(
                p,
                "hostkey-changed",
                Tone::Negative,
                "Connection stopped",
                "This NAC presents a different fingerprint than the one you approved. It may have been reset, or another device may be using this address. Check the new fingerprint on the NAC before replacing the saved key.",
            ));
            let saved = app
                .controller
                .connect
                .pinned_key
                .as_ref()
                .map(|key| key.fingerprint.clone())
                .unwrap_or_else(|| "Unknown".into());
            let presented = host_key
                .as_ref()
                .map(|key| key.fingerprint.clone())
                .unwrap_or_else(|| "Unknown".into());
            col = col.child(
                card(p)
                    .w_full()
                    .p(px(16.))
                    .gap_2()
                    .child(section_heading(p, "Saved fingerprint"))
                    .child(mono(p, saved))
                    .child(section_heading(p, "New fingerprint"))
                    .child(mono(p, presented)),
            );
        }
        ConnectPhase::InsufficientPermissions => {
            let msg = app
                .controller
                .connect
                .not_root_message
                .clone()
                .unwrap_or_else(|| "Use an account with root SSH access to continue.".into());
            col = col.child(notice_box(
                p,
                "not-root",
                Tone::Warning,
                "Root SSH required",
                msg,
            ));
        }
        ConnectPhase::Failed => {
            if let Some(err) = &app.controller.connect.error {
                col = col.child(notice_box(
                    p,
                    "connect-error",
                    Tone::Negative,
                    "Connection failed",
                    err.message.clone(),
                ));
            }
        }
        ConnectPhase::Connected => {
            if let Some(id) = &app.controller.connect.identity {
                let fw = id.firmware.clone().unwrap_or_else(|| "Unknown".into());
                let installed = id
                    .installed_version
                    .clone()
                    .unwrap_or_else(|| "Not installed".into());
                col = col.child(
                    card(p)
                        .w_full()
                        .px(px(16.))
                        .py(px(10.))
                        .child(kv_row(p, "Firmware", fw))
                        .child(kv_row(p, "Nactopus", installed))
                        .child(kv_row(p, "Access setup", id.open_my_nac.label()))
                        .child(hint(
                            p,
                            "Unknown means no documented setup marker was validated. It does not block installation; your own report remains separate.",
                        )),
                );
            }
        }
        ConnectPhase::Idle | ConnectPhase::ProbingIdentity | ConnectPhase::Authenticating => {}
    }

    if let Some(notice) = &app.controller.connect.notice {
        col = col.child(hint(p, notice.clone()));
    }
    col.into_any_element()
}

fn plain_check_title(check: &CheckResult) -> String {
    match check.id.as_str() {
        "access" => "Root SSH access",
        "firmware" => "Firmware version",
        "hardware" => "Approved hardware",
        "abi" => "App compatibility",
        "systemd" => "System services",
        "mount" => "System state",
        "utilities" => "Required tools",
        "signing" => "Signature checks",
        "ram" => "Free memory",
        "temp_space" => "Temporary space",
        "persistent_space" => "Storage space",
        "transactions" => "Pending changes",
        "rescue" => "Recovery protection",
        "stock_page" => "Original Applications page",
        "stock_digest" => "Original page checksum",
        "install_state" => "Existing Nactopus",
        "open_my_nac" => "Access setup evidence",
        _ => return check.title.clone(),
    }
    .into()
}

fn compact_check_row(p: &Palette, check: &CheckResult, compact: bool) -> Div {
    let tone = status_tone(check.status);
    let (fg, _bg) = tone.colors(p);
    let icon = match check.status {
        CheckStatus::Pass => IconName::CircleCheck,
        CheckStatus::Blocked => IconName::CircleX,
        _ => IconName::CircleAlert,
    };
    div()
        .flex()
        .flex_wrap()
        .items_center()
        .justify_between()
        .gap_3()
        .px(px(14.))
        .py(px(9.))
        .border_t_1()
        .border_color(p.border_subtle)
        .child(
            div()
                .flex()
                .flex_1()
                .items_center()
                .gap_2()
                .min_w(px(180.))
                .child(Icon::new(icon).small().text_color(fg))
                .child(
                    div()
                        .text_size(px(13.))
                        .font_weight(FontWeight::MEDIUM)
                        .text_color(p.text_primary)
                        .child(plain_check_title(check)),
                ),
        )
        .child(
            div()
                .when(compact, |d| d.w_full())
                .text_size(px(12.5))
                .text_color(p.text_secondary)
                .child(check.observed.clone()),
        )
}

fn render_check(
    app: &mut InstallerApp,
    p: &Palette,
    window: &mut Window,
    cx: &mut Context<InstallerApp>,
) -> AnyElement {
    let compact = window.viewport_size().width < px(860.);
    let status = app.controller.checks.status;
    let expired = app.controller.checks.expired;
    let checks = app.controller.checks.checks.clone();
    let error = app.controller.checks.error.clone();
    let existing = app.controller.checks.existing_install;
    let passed_count = checks
        .iter()
        .filter(|c| c.status == CheckStatus::Pass)
        .count();
    let all_passed = status == ChecksStatus::Ready && !checks.is_empty() && app.controller.checks_passed() && !expired;

    let (hero_title, hero_sub, hero_tone, animate) = if status == ChecksStatus::Running {
        (
            "Checking your NAC…".to_string(),
            "Verifying firmware, hardware and available space.".to_string(),
            Tone::Info,
            true,
        )
    } else if error.is_some() {
        (
            "Checks could not complete".to_string(),
            "Review the error below and try again.".to_string(),
            Tone::Negative,
            false,
        )
    } else if expired {
        (
            "Checks expired".to_string(),
            "Run a quick recheck before installing.".to_string(),
            Tone::Warning,
            false,
        )
    } else if all_passed {
        (
            "Your NAC is ready".to_string(),
            if existing {
                format!("{passed_count} of {} checks passed · Existing Nactopus detected", checks.len())
            } else {
                format!("{passed_count} of {} checks passed · Ready for fresh install", checks.len())
            },
            Tone::Positive,
            false,
        )
    } else if !checks.is_empty() {
        (
            "Some checks need attention".to_string(),
            format!("{passed_count} of {} checks passed.", checks.len()),
            Tone::Warning,
            false,
        )
    } else {
        (
            "Check compatibility".to_string(),
            "Verify your NAC before installing.".to_string(),
            Tone::Neutral,
            false,
        )
    };

    let mut col = div().flex().flex_col().gap_4().child(hero_card(
        hero_title,
        hero_sub,
        include_bytes!("icons/shield-check.svg"),
        hero_tone,
        animate,
        "check-pulse",
        cx,
    ));

    if let Some(err) = &error {
        col = col.child(notice_box(
            p,
            "checks-error",
            Tone::Negative,
            "Check failed",
            err.message.clone(),
        ));
    }

    if status == ChecksStatus::Ready && !checks.is_empty() {
        col = col.child(
            div()
                .flex()
                .flex_wrap()
                .items_center()
                .justify_between()
                .gap_2()
                .child(body(
                    p,
                    format!("{passed_count} of {} checks passed", checks.len()),
                ))
                .child(
                    div()
                        .flex()
                        .flex_wrap()
                        .items_center()
                        .gap_2()
                        .child(
                            Button::new("checks-details")
                                .ghost()
                                .small()
                                .label(if app.show_checks {
                                    "Show only issues"
                                } else {
                                    "Show every check"
                                })
                                .aria_expanded(app.show_checks)
                                .on_click(cx.listener(|this, _, _, cx| {
                                    this.show_checks = !this.show_checks;
                                    cx.notify();
                                })),
                        )
                        .child(
                            Button::new("recheck-button")
                                .secondary()
                                .label("Check again")
                                .small()
                                .on_click(cx.listener(|this, _, window, cx| {
                                    let effects = this.controller.recheck();
                                    this.apply_and_sync_pub(effects, window, cx);
                                })),
                        ),
                ),
        );

        let groups: [(&str, &[&str]); 3] = [
            ("Unit and firmware", &["access", "firmware", "hardware", "abi"]),
            (
                "System state",
                &[
                    "systemd",
                    "mount",
                    "utilities",
                    "signing",
                    "transactions",
                    "rescue",
                    "stock_page",
                    "stock_digest",
                    "install_state",
                    "open_my_nac",
                ],
            ),
            ("Space and resources", &["ram", "temp_space", "persistent_space"]),
        ];
        let mut group_cards: Vec<AnyElement> = vec![];
        for (group_index, (title, ids)) in groups.iter().enumerate() {
            let group: Vec<_> = checks
                .iter()
                .filter(|check| ids.contains(&check.id.as_str()))
                .collect();
            if group.is_empty() {
                continue;
            }
            let group_passed = group
                .iter()
                .filter(|check| check.status == CheckStatus::Pass)
                .count();
            let visible: Vec<_> = group
                .iter()
                .filter(|check| app.show_checks || check.status != CheckStatus::Pass)
                .collect();
            let has_visible = !visible.is_empty();
            let rows = visible.into_iter().map(|check| {
                let mut plain = (*check).clone();
                plain.title = plain_check_title(check);
                if app.show_checks {
                    check_row(p, &plain).into_any_element()
                } else {
                    compact_check_row(p, &plain, compact).into_any_element()
                }
            });
            group_cards.push(
                card(p)
                    .id(format!("check-group-{group_index}"))
                    .test_support()
                    .w_full()
                    .overflow_hidden()
                    .child(
                        div()
                            .flex()
                            .flex_wrap()
                            .items_center()
                            .justify_between()
                            .gap_2()
                            .px(px(14.))
                            .py(px(10.))
                            .child(section_heading(p, *title))
                            .child(status_pill(
                                p,
                                format!("{group_passed} of {}", group.len()),
                                if group_passed == group.len() {
                                    Tone::Positive
                                } else {
                                    Tone::Warning
                                },
                            )),
                    )
                    .when(!has_visible, |d| {
                        d.child(div().px(px(14.)).py(px(10.)).child(hint(
                            p,
                            "All checks in this group passed.",
                        )))
                    })
                    .children(rows)
                    .into_any_element(),
            );
        }
        col = col.children(group_cards);

        if !all_passed {
            col = col.child(
                card(p)
                    .w_full()
                    .p(px(16.))
                    .gap_3()
                    .child(section_heading(p, "What you can do"))
                    .child(body(
                        p,
                        "Save a report to share with the project, or close the installer. Your NAC is exactly as it was.",
                    ))
                    .child(
                        Button::new("checks-save-report")
                            .secondary()
                            .label("Save report")
                            .on_click(cx.listener(|this, _, window, cx| {
                                let effects = this.controller.export_report();
                                this.apply_and_sync_pub(effects, window, cx);
                            })),
                    )
                    .when(app.controller.finish.report_saved, |d| {
                        d.child(status_pill(p, "Report saved locally", Tone::Positive))
                    })
                    .when_some(app.controller.finish.report_error.clone(), |d, error| {
                        d.child(hint(p, error))
                    }),
            );
        }
    }

    col.into_any_element()
}

fn render_review(
    app: &mut InstallerApp,
    p: &Palette,
    _window: &mut Window,
    cx: &mut Context<InstallerApp>,
) -> AnyElement {
    let target = app.controller.target.clone();
    let mode = app.controller.review.mode;
    let tile = app.controller.review.tile;
    let addr = target
        .as_ref()
        .map(|t| t.address.clone())
        .unwrap_or_else(|| "—".into());
    let fw = target
        .as_ref()
        .map(|t| t.firmware.clone())
        .unwrap_or_else(|| "Detected".into());

    let mut col = div().flex().flex_col().gap_4().child(hero_card(
        if mode == InstallMode::Fresh {
            "Ready to install Nactopus"
        } else {
            "Ready to reinstall Nactopus"
        },
        format!("{addr} · v{APP_VERSION} · {}", mode.label()),
        include_bytes!("icons/package.svg"),
        Tone::Info,
        false,
        "review-pulse",
        cx,
    ));

    col = col.child(body(
        p,
        "Nothing has been written yet. Here is exactly what will happen.",
    ));

    let selected_tile = TilePlacement::ALL
        .iter()
        .position(|placement| *placement == tile);
    let tile_group = RadioGroup::horizontal("tile-placement-group")
        .selected_index(selected_tile)
        .on_change(cx.listener(move |this, index, window, cx| {
            if let Some(placement) = TilePlacement::ALL.get(*index) {
                this.controller.review_set_tile(*placement);
                this.after_change_pub(window, cx);
            }
        }))
        .children(TilePlacement::ALL.into_iter().map(|placement| {
            let selected = tile == placement;
            Radio::new(format!("tile-{}", placement.cli_value()))
                .label(placement.label())
                .child(
                    div()
                        .text_size(px(12.))
                        .text_color(if selected {
                            p.text_primary
                        } else {
                            p.text_secondary
                        })
                        .child(if placement == TilePlacement::Tab {
                            "Recommended"
                        } else {
                            "Show Nactopus here"
                        }),
                )
        }));
    let options_card = card(p)
        .w_full()
        .p(px(16.))
        .gap_3()
        .child(section_heading(p, "Install type"))
        .child(
            div()
                .flex()
                .flex_wrap()
                .items_center()
                .justify_between()
                .gap_2()
                .child(body(p, mode.label()))
                .child(status_pill(
                    p,
                    if mode == InstallMode::Fresh {
                        "No previous Nactopus found"
                    } else {
                        "Existing Nactopus found"
                    },
                    Tone::Neutral,
                )),
        )
        .child(
            div()
                .border_t_1()
                .border_color(p.border_subtle)
                .pt(px(12.))
                .flex()
                .flex_col()
                .gap_2()
                .child(section_heading(p, "Where Nactopus appears"))
                .child(tile_group),
        )
        .child(
            div()
                .border_t_1()
                .border_color(p.border_subtle)
                .pt(px(12.))
                .child(
                    Checkbox::new("review-confirm")
                        .label(if mode == InstallMode::Fresh {
                            "I’ve reviewed this and want to install Nactopus on this NAC"
                        } else {
                            "I’ve reviewed this and want to reinstall Nactopus and keep my existing data"
                        })
                        .checked(app.controller.review.confirm_fresh)
                        .on_change(cx.listener(|this, checked, _, cx| {
                            this.controller.review_set_confirm(*checked);
                            cx.notify();
                        })),
                ),
        )
        .child(section_heading(p, "What changes"))
        .child(body(
            p,
            if mode == InstallMode::Fresh {
                "Nactopus files and system services will be installed. The Applications page will show Nactopus in the chosen tile. You’ll restart the NAC by hand at the end."
            } else {
                "Nactopus code, services and generated pages are replaced. Your sources, keys, settings, packages and state are preserved only after the encrypted backup verifies."
            },
        ))
        .child(
            div()
                .flex()
                .items_center()
                .justify_between()
                .child(
                    Button::new("change-details")
                        .ghost()
                        .small()
                        .icon(if app.show_changes {
                            IconName::ChevronDown
                        } else {
                            IconName::ChevronRight
                        })
                        .label("Installation details")
                        .aria_expanded(app.show_changes)
                        .on_click(cx.listener(|this, _, _, cx| {
                            this.show_changes = !this.show_changes;
                            cx.notify();
                        })),
                ),
        )
        .when(app.show_changes, |d| {
            d.child(kv_row(p, "Firmware", fw))
                .child(kv_row(
                    p,
                    "Files and services",
                    "/opt/nactopus, system services and the Applications page",
                ))
        });

    col = col.child(options_card);

    if mode == InstallMode::Reinstall {
        let backup_status = app.controller.review.backup_status.clone();
        let reinstall_confirmed = app.controller.review.reinstall_confirmed;
        let mut backup_card = card(p)
            .w_full()
            .p(px(16.))
            .gap_3()
            .child(section_heading(p, "Backup of your Nactopus data"))
            .child(
                Checkbox::new("reinstall-confirm")
                    .label("Back up my existing Nactopus data first")
                    .checked(reinstall_confirmed)
                    .on_change(cx.listener(|this, checked, _, cx| {
                        this.controller.review_confirm_reinstall(*checked);
                        cx.notify();
                    })),
            )
            .child(
                div()
                    .flex()
                    .flex_wrap()
                    .gap_2()
                    .child(
                        div().flex_1().min_w(px(180.)).child(
                            Input::new(&app.backup_dest_input)
                                .id("backup-dest-input")
                                .aria_label("Encrypted backup destination path"),
                        ),
                    )
                    .child(
                        div().flex_1().min_w(px(180.)).child(
                            Input::new(&app.backup_passphrase_input)
                                .id("backup-passphrase-input")
                                .aria_label("Backup encryption passphrase")
                                .mask_toggle(),
                        ),
                    )
                    .child({
                        let mut b = Button::new("start-backup")
                            .primary()
                            .label(if matches!(backup_status, BackupStatus::Running) {
                                "Backing up…"
                            } else {
                                "Back up"
                            })
                            .small()
                            .disabled(
                                !reinstall_confirmed
                                    || matches!(backup_status, BackupStatus::Running),
                            );
                        if !(!reinstall_confirmed || matches!(backup_status, BackupStatus::Running))
                        {
                            b = b.on_click(cx.listener(|this, _, window, cx| {
                                this.submit_backup_pub(window, cx);
                            }));
                        }
                        b
                    }),
            );
        match &backup_status {
            BackupStatus::Running => {
                backup_card =
                    backup_card.child(Progress::new("backup-progress").loading(true).small());
            }
            BackupStatus::Verified(info) => {
                backup_card = backup_card.child(notice_box(
                    p,
                    "backup-verified",
                    Tone::Positive,
                    "Backup verified",
                    format!(
                        "{} files backed up and verified at {}.",
                        info.entries, app.controller.review.backup_dest
                    ),
                ));
            }
            BackupStatus::Failed(err) => {
                backup_card = backup_card.child(notice_box(
                    p,
                    "backup-failed",
                    Tone::Negative,
                    "Backup failed",
                    err.message.clone(),
                ));
            }
            _ => {}
        }
        col = col.child(backup_card);
    }

    if let Some(text) = app.controller.review.error.clone() {
        col = col.child(notice_box(
            p,
            "review-error",
            Tone::Negative,
            "Cannot continue",
            text,
        ));
    }
    if app.controller.checks.expired {
        col = col.child(notice_box(
            p,
            "review-expired",
            Tone::Warning,
            "Checks expired",
            "Go back and recheck before installing.",
        ));
    }
    col.into_any_element()
}

fn render_install(
    app: &mut InstallerApp,
    p: &Palette,
    _window: &mut Window,
    cx: &mut Context<InstallerApp>,
) -> AnyElement {
    let install = &app.controller.install;
    let phase = install.phase;
    let elapsed = install.elapsed_ms / 1000;
    let phases = [
        (InstallPhase::PreparePages, "Prepare"),
        (InstallPhase::Build, "Build"),
        (InstallPhase::Transfer, "Transfer"),
        (InstallPhase::Validate, "Validate"),
        (InstallPhase::Commit, "Commit"),
        (InstallPhase::Inspect, "Verify"),
    ];
    let current_index = phases.iter().position(|(x, _)| *x == phase).unwrap_or(0);

    let sub_text = if install.lock_cancel {
        format!("Finishing a safe step — keep the car on and this window open · {elapsed}s")
    } else if install.cancel_requested {
        "Stopping before any changes are written…".to_string()
    } else if let (Some(done), Some(total)) = (install.bytes_done, install.bytes_total) {
        if total > 0 {
            let pct = (done as f32 / total as f32 * 100.0).clamp(0.0, 100.0) as u32;
            format!(
                "Sending {:.1} of {:.1} MB ({pct}%) · {elapsed}s",
                done as f64 / 1_000_000.0,
                total as f64 / 1_000_000.0
            )
        } else {
            format!("Keep the car on and this computer awake · {elapsed}s")
        }
    } else {
        format!("Keep the car on and this computer awake · {elapsed}s")
    };

    let progress = match (install.bytes_done, install.bytes_total) {
        (Some(done), Some(total)) if total > 0 => {
            let pct = (done as f32 / total as f32 * 100.0).clamp(0.0, 100.0);
            Progress::new("install-progress").value(pct).small()
        }
        _ => Progress::new("install-progress").loading(true).small(),
    };

    let phase_strip = div().flex().items_center().justify_between().gap_2().children(
        phases.iter().enumerate().map(|(i, (_, label))| {
            let done = i < current_index;
            let active = i == current_index;
            let dot_color = if done {
                p.text_positive
            } else if active {
                p.bg_accent
            } else {
                p.border_subtle
            };
            div()
                .flex()
                .flex_col()
                .items_center()
                .gap_1()
                .flex_1()
                .child(div().h(px(4.)).w_full().rounded_full().bg(dot_color))
                .child(
                    div()
                        .text_size(px(11.5))
                        .font_weight(if active {
                            FontWeight::SEMIBOLD
                        } else {
                            FontWeight::NORMAL
                        })
                        .text_color(if done || active {
                            p.text_primary
                        } else {
                            p.text_tertiary
                        })
                        .child(*label),
                )
        }),
    );

    let details_open = app.show_install_details;
    let mut col = div()
        .flex()
        .flex_col()
        .gap_4()
        .child(hero_card(
            phase.label(),
            sub_text,
            include_bytes!("icons/package.svg"),
            if install.error.is_some() {
                Tone::Negative
            } else if install.lock_cancel {
                Tone::Warning
            } else {
                Tone::Info
            },
            install.active,
            "install-pulse",
            cx,
        ))
        .child(
            card(p)
                .w_full()
                .p(px(16.))
                .gap_3()
                .child(progress)
                .child(phase_strip)
                .child(
                    div()
                        .flex()
                        .flex_wrap()
                        .items_center()
                        .justify_between()
                        .gap_2()
                        .child(hint(
                            p,
                            if install.lock_cancel {
                                "The NAC is applying the change. Cancel and close stay disabled until this safe step finishes."
                            } else {
                                "You can safely cancel before writing begins."
                            },
                        ))
                        .child(
                            Button::new("install-details-toggle")
                                .ghost()
                                .label(if details_open { "Hide details" } else { "Show details" })
                                .small()
                                .on_click(cx.listener(|this, _, _, cx| {
                                    this.show_install_details = !this.show_install_details;
                                    cx.notify();
                                })),
                        ),
                )
                .when(details_open, |d| {
                    let d = d.child(hint(
                        p,
                        "Only safe status events are shown. Raw logs, addresses and keys are not included.",
                    ));
                    if install.details.is_empty() {
                        d.child(hint(p, "Waiting for safe status updates…"))
                    } else {
                        let rows = install.details.iter().rev().take(12).map(|e| {
                            let text = format!(
                                "{}ms · {}{}",
                                e.elapsed_ms,
                                e.phase,
                                e.code
                                    .as_ref()
                                    .map(|c| format!(" · {c}"))
                                    .unwrap_or_default()
                            );
                            div()
                                .text_size(px(12.))
                                .text_color(p.text_secondary)
                                .child(mono(p, text))
                        });
                        d.child(div().flex().flex_col().gap_1().children(rows))
                    }
                }),
        );

    if let Some(error) = &install.error {
        let can_retry = !error.mutation_started
            && error.retry == RetryClass::FreshCheckRequired
            && !install.active
            && !install.outcome_unknown;
        col = col.child(
            card(p)
                .w_full()
                .p(px(16.))
                .gap_3()
                .child(notice_box(
                    p,
                    "install-error",
                    if error.mutation_started {
                        Tone::Negative
                    } else {
                        Tone::Warning
                    },
                    "Install stopped",
                    error.message.clone(),
                ))
                .child(hint(p, retry_hint(error.retry)))
                .when(can_retry, |d| {
                    d.child(
                        Button::new("install-retry")
                            .primary()
                            .label("Recheck and try again")
                            .on_click(cx.listener(|this, _, window, cx| {
                                let effects = this.controller.install_retry_pre_mutation();
                                this.apply_and_sync_pub(effects, window, cx);
                            })),
                    )
                }),
        );
    }
    col.into_any_element()
}

fn render_restart(
    app: &mut InstallerApp,
    p: &Palette,
    _window: &mut Window,
    cx: &mut Context<InstallerApp>,
) -> AnyElement {
    let status = app.controller.restart.status;
    let (hero_title, hero_sub, hero_icon, hero_tone, animate): (&str, &str, &'static [u8], Tone, bool) = match status {
        RestartStatus::AwaitRestart => (
            "Restart your NAC",
            "Hold the physical phone button below the screen for 10 seconds, then release.",
            include_bytes!("icons/activity.svg"),
            Tone::Info,
            true,
        ),
        RestartStatus::AwaitingReconnect => (
            "Reconnect to your NAC",
            "Once your car is back on Wi-Fi, reconnect to verify the installation.",
            include_bytes!("icons/wifi.svg"),
            Tone::Info,
            false,
        ),
        RestartStatus::Reconnecting => (
            "Verifying restart…",
            "Checking that Nactopus is running on your NAC.",
            include_bytes!("icons/wifi.svg"),
            Tone::Info,
            true,
        ),
        RestartStatus::AwaitingUserCheck => (
            "Nactopus passed the installer’s checks",
            "Open Applications on your car screen and launch Nactopus to confirm.",
            include_bytes!("icons/monitor.svg"),
            Tone::Positive,
            false,
        ),
        RestartStatus::NeedsRecovery => (
            "Your NAC needs recovery",
            "Automated checks found a problem. Do not retry installation.",
            include_bytes!("icons/activity.svg"),
            Tone::Negative,
            false,
        ),
        RestartStatus::OutcomeUnknown => (
            "The outcome is unknown",
            "Inspect the NAC read-only before trying again.",
            include_bytes!("icons/activity.svg"),
            Tone::Warning,
            false,
        ),
    };

    let mut col = div().flex().flex_col().gap_4().child(hero_card(
        hero_title,
        hero_sub,
        hero_icon,
        hero_tone,
        animate,
        "restart-pulse",
        cx,
    ));

    match status {
        RestartStatus::AwaitRestart => {
            col = col.child(
                card(p)
                    .w_full()
                    .p(px(16.))
                    .gap_3()
                    .child(body(
                        p,
                        "1. Hold the phone button below the screen for 10 seconds, then release.",
                    ))
                    .child(body(
                        p,
                        "2. Wait for the home screen to return, then select “My NAC has restarted”.",
                    ))
                    .child(
                        div().flex().items_center().gap_2().child(
                            Button::new("restart-later")
                                .ghost()
                                .small()
                                .label("Restart later")
                                .on_click(cx.listener(|this, _, window, cx| {
                                    let effects = this.controller.restart_later();
                                    this.apply_and_sync_pub(effects, window, cx);
                                })),
                        ),
                    ),
            );
        }
        RestartStatus::AwaitingReconnect => {
            let auth = app.controller.connect.auth_choice.clone();
            let needs_secret_field = matches!(
                auth,
                Some(AuthChoice::Password) | Some(AuthChoice::KeyFile { .. })
            );
            if needs_secret_field {
                let field_label = match auth {
                    Some(AuthChoice::KeyFile { .. }) => "Key passphrase (if encrypted)",
                    _ => "Root SSH password",
                };
                col = col.child(
                    card(p).w_full().p(px(16.)).gap_2().child(
                        div()
                            .flex()
                            .flex_col()
                            .gap_1()
                            .child(
                                div()
                                    .text_size(px(12.))
                                    .font_weight(FontWeight::MEDIUM)
                                    .text_color(p.text_secondary)
                                    .child(field_label),
                            )
                            .child(
                                Input::new(&app.password_input)
                                    .id("reconnect-password-input")
                                    .aria_label("SSH secret for reconnect, session only")
                                    .mask_toggle(),
                            ),
                    ),
                );
            }
        }
        RestartStatus::Reconnecting => {}
        RestartStatus::AwaitingUserCheck => {
            col = col.child(
                card(p)
                    .w_full()
                    .p(px(16.))
                    .gap_3()
                    .child(body(
                        p,
                        "The installer checked the saved key, new start, version and services. Open Applications on the car screen and launch Nactopus, then tell us what happened.",
                    ))
                    .child(
                        div()
                            .flex()
                            .flex_wrap()
                            .items_center()
                            .gap_2()
                            .child(
                                Button::new("user-check-opened")
                                    .primary()
                                    .label("It opened")
                                    .on_click(cx.listener(|this, _, window, cx| {
                                        this.troubleshooting = false;
                                        let effects = this.controller.restart_confirm_user_check();
                                        this.apply_and_sync_pub(effects, window, cx);
                                    })),
                            )
                            .child(
                                Button::new("user-check-not-open")
                                    .secondary()
                                    .label("It didn’t open")
                                    .on_click(cx.listener(|this, _, window, cx| {
                                        this.troubleshooting = true;
                                        this.after_change_pub(window, cx);
                                    })),
                            )
                            .child(
                                Button::new("user-check-later")
                                    .ghost()
                                    .small()
                                    .label("I’ll confirm later")
                                    .on_click(cx.listener(|this, _, window, cx| {
                                        let effects = this.controller.restart_finish_pending();
                                        this.apply_and_sync_pub(effects, window, cx);
                                    })),
                            ),
                    )
                    .child(hint(
                        p,
                        "“It didn’t open” shows troubleshooting steps first. It does not start recovery.",
                    )),
            );
        }
        RestartStatus::NeedsRecovery | RestartStatus::OutcomeUnknown => {
            let mut rec_card = card(p)
                .id("recovery-note")
                .test_support()
                .role(Role::Alert)
                .w_full()
                .p(px(16.))
                .gap_3();
            if let Some(err) = &app.controller.restart.error {
                rec_card = rec_card.child(notice_box(
                    p,
                    "restart-error",
                    Tone::Warning,
                    "Details",
                    err.message.clone(),
                ));
            }
            rec_card = rec_card.child(
                div()
                    .flex()
                    .items_center()
                    .gap_2()
                    .child(
                        Button::new("open-recovery")
                            .secondary()
                            .label("Recovery steps")
                            .on_click(cx.listener(|this, _, window, cx| {
                                this.controller.open_recovery();
                                this.after_change_pub(window, cx);
                            })),
                    )
                    .child(
                        Button::new("restart-diag")
                            .ghost()
                            .label("Run diagnostics")
                            .on_click(cx.listener(|this, _, window, cx| {
                                let effects = this.controller.request_diagnostics();
                                this.apply_and_sync_pub(effects, window, cx);
                            })),
                    ),
            );
            col = col.child(rec_card);
        }
    }

    if let Some(err) = &app.controller.restart.recredential_error {
        col = col.child(notice_box(
            p,
            "restart-recred",
            Tone::Warning,
            "Sign-in details required",
            err.clone(),
        ));
    }
    col.into_any_element()
}

fn finish_evidence_row(
    p: &Palette,
    title: &str,
    detail: &str,
    status: &str,
    tone: Tone,
) -> Div {
    let (fg, bg) = tone.colors(p);
    div()
        .flex()
        .flex_wrap()
        .items_start()
        .gap_3()
        .py(px(10.))
        .border_t_1()
        .border_color(p.border_subtle)
        .child(
            div()
                .flex_none()
                .size(px(24.))
                .rounded(px(7.))
                .bg(bg)
                .flex()
                .items_center()
                .justify_center()
                .child(
                    Icon::new(if matches!(tone, Tone::Positive) {
                        IconName::CircleCheck
                    } else {
                        IconName::CircleAlert
                    })
                    .small()
                    .text_color(fg),
                ),
        )
        .child(
            div()
                .flex_1()
                .min_w(px(180.))
                .flex()
                .flex_col()
                .gap_1()
                .child(
                    div()
                        .text_size(px(13.5))
                        .font_weight(FontWeight::MEDIUM)
                        .text_color(p.text_primary)
                        .child(title.to_string()),
                )
                .child(hint(p, detail.to_string())),
        )
        .child(status_pill(p, status.to_string(), tone))
}

fn render_finish(
    app: &mut InstallerApp,
    p: &Palette,
    _window: &mut Window,
    cx: &mut Context<InstallerApp>,
) -> AnyElement {
    let outcome = app.controller.finish.outcome;
    let awaiting_screen_check = app.controller.restart.status == RestartStatus::AwaitingUserCheck
        && matches!(
            outcome,
            Some(FinalOutcome::Verified) | Some(FinalOutcome::PendingUserCheck)
        );
    let tone = match outcome {
        Some(FinalOutcome::Verified) => Tone::Positive,
        Some(FinalOutcome::PendingUserCheck) => Tone::Warning,
        Some(FinalOutcome::NeedsRecovery) => Tone::Negative,
        None => Tone::Neutral,
    };
    let (title, message) = app.screen_copy();
    let mut col = div()
        .flex()
        .flex_col()
        .gap_4()
        .child(hero_card(
            title,
            message,
            include_bytes!("icons/monitor.svg"),
            tone,
            false,
            "finish-pulse",
            cx,
        ));

    if awaiting_screen_check {
        let user_confirmed = outcome == Some(FinalOutcome::Verified);
        col = col.child(
            card(p)
                .w_full()
                .p(px(16.))
                .gap_2()
                .child(section_heading(p, "Checks and your confirmation"))
                .child(finish_evidence_row(
                    p,
                    "Installer checks",
                    "Saved key, new start, version and services checked.",
                    "Checked",
                    Tone::Positive,
                ))
                .child(finish_evidence_row(
                    p,
                    "Your on-screen check",
                    if user_confirmed {
                        "You confirmed Nactopus opened from Applications."
                    } else {
                        "Open Applications › Nactopus and tell us what happened."
                    },
                    if user_confirmed { "Confirmed" } else { "Waiting for you" },
                    if user_confirmed { Tone::Positive } else { Tone::Warning },
                )),
        );
    } else if outcome == Some(FinalOutcome::PendingUserCheck) {
        col = col.child(
            card(p)
                .w_full()
                .p(px(16.))
                .gap_2()
                .child(section_heading(p, "What happens next"))
                .child(body(
                    p,
                    "Restart the NAC when convenient, then reopen this installer to verify. The saved receipt remembers this NAC; its saved key must match before anything else happens.",
                )),
        );
    } else if outcome == Some(FinalOutcome::NeedsRecovery) {
        col = col.child(notice_box(
            p,
            "finish-recovery-note",
            Tone::Negative,
            "Recovery required",
            "Automated checks did not confirm a safe outcome. Follow the reviewed recovery steps. Do not retry installation or restart automatically.",
        ));
    }

    let mut action_row = div()
        .flex()
        .flex_wrap()
        .items_center()
        .gap_2()
        .child(
            Button::new("open-tour")
                .secondary()
                .label(if app.controller.finish.tour_seen {
                    "Open tour again"
                } else {
                    "Take the 1-minute tour"
                })
                .on_click(cx.listener(|this, _, window, cx| {
                    this.controller.open_tour();
                    this.after_change_pub(window, cx);
                })),
        )
        .child(
            Button::new("save-report")
                .secondary()
                .label("Save report")
                .on_click(cx.listener(|this, _, window, cx| {
                    let effects = this.controller.export_report();
                    this.apply_and_sync_pub(effects, window, cx);
                })),
        );
    if outcome == Some(FinalOutcome::PendingUserCheck) && awaiting_screen_check {
        action_row = action_row
            .child(
                Button::new("finish-not-open")
                    .secondary()
                    .label("It didn’t open")
                    .on_click(cx.listener(|this, _, window, cx| {
                        this.troubleshooting = true;
                        this.after_change_pub(window, cx);
                    })),
            )
            .child(hint(
                p,
                "“It didn’t open” shows troubleshooting steps first — it does not jump straight to recovery.",
            ));
    }
    if outcome == Some(FinalOutcome::NeedsRecovery) {
        action_row = action_row.child(
            Button::new("finish-recovery")
                .secondary()
                .label("Recovery steps")
                .on_click(cx.listener(|this, _, window, cx| {
                    this.controller.open_recovery();
                    this.after_change_pub(window, cx);
                })),
        );
    }
    action_row = action_row.child(
        Button::new("finish-start-over")
            .ghost()
            .label("Start over")
            .on_click(cx.listener(|this, _, window, cx| {
                this.troubleshooting = false;
                let effects = this.controller.reset_to_prepare();
                this.apply_and_sync_pub(effects, window, cx);
            })),
    );

    col = col.child(
        card(p)
            .w_full()
            .p(px(16.))
            .gap_3()
            .child(action_row)
            .when(app.controller.finish.report_saved, |d| {
                d.child(status_pill(p, "Report saved locally", Tone::Positive))
            })
            .when_some(app.controller.finish.report_error.clone(), |d, error| {
                d.child(div().text_size(px(12.)).text_color(p.text_negative).child(error))
            }),
    );

    col.into_any_element()
}

pub(super) fn render_troubleshooting(
    app: &mut InstallerApp,
    p: &Palette,
    _window: &mut Window,
    cx: &mut Context<InstallerApp>,
) -> AnyElement {
    let placement = match app.controller.review.tile {
        TilePlacement::Tab => "Applications › Nactopus".to_string(),
        TilePlacement::Connectivity => "the Connectivity tile".to_string(),
        TilePlacement::Vehicle => "the Vehicle tile".to_string(),
    };
    let from_restart = app.controller.step == Step::Restart;
    let mut actions = div()
        .flex()
        .flex_wrap()
        .items_center()
        .gap_2()
        .child(
            Button::new("trouble-run-diagnostics")
                .primary()
                .label("Run diagnostics")
                .on_click(cx.listener(|this, _, window, cx| {
                    let effects = this.controller.request_diagnostics();
                    this.apply_and_sync_pub(effects, window, cx);
                })),
        )
        .child(
            Button::new("trouble-save-report")
                .secondary()
                .label("Save report")
                .on_click(cx.listener(|this, _, window, cx| {
                    let effects = this.controller.export_report();
                    this.apply_and_sync_pub(effects, window, cx);
                })),
        );
    if from_restart {
        actions = actions.child(
            Button::new("trouble-opened-after-all")
                .secondary()
                .label("It opened after all")
                .on_click(cx.listener(|this, _, window, cx| {
                    this.troubleshooting = false;
                    let effects = this.controller.restart_confirm_user_check();
                    this.apply_and_sync_pub(effects, window, cx);
                })),
        );
    } else {
        actions = actions.child(
            Button::new("trouble-back")
                .ghost()
                .label("Back to outcome")
                .on_click(cx.listener(|this, _, window, cx| {
                    this.troubleshooting = false;
                    this.after_change_pub(window, cx);
                })),
        );
    }

    div()
        .flex()
        .flex_col()
        .gap_4()
        .child(
            card(p)
                .id("trouble-steps")
                .test_support()
                .w_full()
                .p(px(16.))
                .gap_3()
                .child(section_heading(p, "Try these first"))
                .child(body(p, format!("1. Look in {placement} on the car’s display.")))
                .child(body(
                    p,
                    "2. If it’s not there, restart the NAC again — hold the phone button for 10 seconds, then release it.",
                ))
                .child(body(
                    p,
                    "3. Make sure the car is on the same Wi-Fi as this computer.",
                )),
        )
        .child(notice_box(
            p,
            "trouble-next",
            Tone::Info,
            "Still not working?",
            "Run diagnostics to check what the installer can see, or save a report to share with the project. These steps do not start recovery or change your NAC.",
        ))
        .child(actions)
        .when(app.controller.finish.report_saved, |d| {
            d.child(status_pill(p, "Report saved locally", Tone::Positive))
        })
        .when_some(app.controller.finish.report_error.clone(), |d, error| {
            d.child(div().text_size(px(12.)).text_color(p.text_negative).child(error))
        })
        .into_any_element()
}

fn retry_hint(class: RetryClass) -> &'static str {
    match class {
        RetryClass::FreshCheckRequired => {
            "No changes were written. Reconnect and run a fresh check before trying again."
        }
        RetryClass::UserAction => "Choose a different address or sign-in method, then try again.",
        RetryClass::RecoveryRequired => "Do not retry. Follow the reviewed recovery steps.",
        RetryClass::Permanent => "This build or release policy cannot retry this operation.",
    }
}
