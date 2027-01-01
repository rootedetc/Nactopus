//! GPUI window, event handling and worker bridge for the Nactopus Installer.

pub(crate) mod steps;
pub(crate) mod theme;
pub(crate) mod widgets;

use crate::controller::{
    BrowseStatus, ChecksStatus, CloseDecision, ConnectPhase, Controller, Dialog, Effect,
    ReleaseStatus, RestartStatus, WorkerEvent, WorkerEventPayload,
};
use crate::diagnostics::{export_report, now_unix};
use crate::hostkey::receipt_path;
use crate::model::*;
use crate::tour::TOUR_STEPS;
use crate::worker::{
    local_event, WorkerCommand, WorkerHandle,
};
use gpui_kit::base::{FocusTrapElement as _, TestSupportExt as _};
use gpui_kit::component::button::{Button, ButtonVariants as _};
use gpui_kit::component::input::{InputEvent, InputState};
use gpui_kit::component::live_region::LiveRegion;
use gpui_kit::component::scroll::ScrollableElement as _;
use gpui_kit::component::{Disableable as _, Icon, IconName, Sizable as _};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use std::fs;
use std::time::Duration;
use theme::{apply_kit_theme, palette, Palette};
use widgets::*;
use zeroize::Zeroizing;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AppearancePref {
    Auto,
    Light,
    Dark,
}

impl AppearancePref {
    pub fn label(self) -> &'static str {
        match self {
            AppearancePref::Auto => "Auto",
            AppearancePref::Light => "Light",
            AppearancePref::Dark => "Dark",
        }
    }
}

fn crest_image() -> std::sync::Arc<Image> {
        static CREST: std::sync::LazyLock<std::sync::Arc<Image>> = std::sync::LazyLock::new(|| {
            std::sync::Arc::new(Image::from_bytes(
                ImageFormat::Png,
                include_bytes!("../../../ui/assets/nactopus-logo.png").to_vec(),
            ))
        });
    CREST.clone()
}

fn step_icon(step: Step) -> &'static [u8] {
    match step {
            Step::Prepare => include_bytes!("icons/car-front.svg"),
            Step::Find => include_bytes!("icons/wifi.svg"),
            Step::Connect => include_bytes!("icons/lock-keyhole.svg"),
            Step::Check => include_bytes!("icons/shield-check.svg"),
            Step::Review | Step::Install => include_bytes!("icons/package.svg"),
            Step::Restart => include_bytes!("icons/activity.svg"),
            Step::Finish => include_bytes!("icons/monitor.svg"),
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct FocusContext {
    welcome: bool,
    step: Step,
    troubleshooting: bool,
}

pub struct InstallerApp {
    pub controller: Controller,
    worker: WorkerHandle,
    _worker_task: Task<()>,
    _tick_task: Task<()>,
    pub host_input: Entity<InputState>,
    pub port_input: Entity<InputState>,
    pub password_input: Entity<InputState>,
    pub key_path_input: Entity<InputState>,
    pub backup_dest_input: Entity<InputState>,
    pub backup_passphrase_input: Entity<InputState>,
    pub report_path_input: Entity<InputState>,
    _subs: Vec<Subscription>,
    pub appearance: AppearancePref,
    pub active_dark: bool,
    pub high_contrast: bool,
    modal_focus: FocusHandle,
    heading_focus: FocusHandle,
    dialog_initial_focus: FocusHandle,
    focus_before_dialog: Option<FocusHandle>,
    last_focus_context: Option<FocusContext>,
    _appearance_sub: Option<Subscription>,
    last_custom_dialog: Option<Dialog>,
    troubleshooting: bool,
    pub show_prepare_help: bool,
    pub show_release_details: bool,
    pub report_path_initialized: bool,
    pub has_receipt: bool,
    pub show_install_details: bool,
    pub show_checks: bool,
    pub show_connection: bool,
    pub show_changes: bool,
    pub show_manual: bool,
    pub networks_open: bool,
    welcome: bool,
    appearance_open: bool,
}

impl InstallerApp {
    pub fn new(window: &mut Window, cx: &mut Context<Self>) -> Self {
        let dark = window.appearance();
        let is_dark = matches!(window.appearance(), WindowAppearance::Dark | WindowAppearance::VibrantDark);
        let _ = dark;
        apply_kit_theme(cx, is_dark, false);
        let mut controller = Controller::new();
        if let Some(receipt) = load_receipt() {
            controller.load_receipt(Some(receipt));
        }
        let has_receipt = controller.receipt().is_some();
        let host_input = cx.new(|cx| {
            InputState::new(window, cx)
                .placeholder("192.168.4.2")
                .default_value("")
        });
        let port_input = cx.new(|cx| {
            InputState::new(window, cx)
                .placeholder("22")
                .default_value("22")
        });
        let password_input = cx.new(|cx| {
            InputState::new(window, cx)
                .masked(true)
                .placeholder("Session only — never stored")
                .default_value("")
        });
        let key_path_input = cx.new(|cx| {
            InputState::new(window, cx)
                .placeholder("~/.ssh/id_ed25519")
                .default_value("")
        });
        let backup_dest_input = cx.new(|cx| {
            InputState::new(window, cx)
                .placeholder("Encrypted backup file")
                .default_value(crate::controller::default_backup_path())
        });
        let backup_passphrase_input = cx.new(|cx| {
            InputState::new(window, cx)
                .masked(true)
                .placeholder("At least 8 characters — never stored")
                .default_value("")
        });
        let report_path_input = cx.new(|cx| {
            InputState::new(window, cx)
                .placeholder("Local report path")
                .default_value(crate::controller::default_report_path())
        });
        let (worker, events) = WorkerHandle::spawn();
        let worker_task = cx.spawn(async move |this, cx| {
            while let Ok(event) = events.recv().await {
                let _ = this.update(cx, |app, cx| {
                    app.handle_worker_event(event, cx);
                    cx.notify();
                });
            }
        });
        let tick_task = cx.spawn(async move |this, cx| loop {
            cx.background_executor()
                .timer(Duration::from_millis(500))
                .await;
            let _ = this.update(cx, |app, cx| {
                let active = app.controller.install.active;
                let ready = app.controller.checks.status == ChecksStatus::Ready;
                app.controller.tick();
                if active || ready {
                    cx.notify();
                }
            });
        });
        let mut app = Self {
            controller,
            worker,
            _worker_task: worker_task,
            _tick_task: tick_task,
            host_input,
            port_input,
            password_input,
            key_path_input,
            backup_dest_input,
            backup_passphrase_input,
            report_path_input,
            _subs: vec![],
            appearance: AppearancePref::Auto,
            active_dark: is_dark,
            high_contrast: false,
            modal_focus: cx.focus_handle(),
            heading_focus: cx.focus_handle(),
            dialog_initial_focus: cx.focus_handle(),
            focus_before_dialog: None,
            last_focus_context: None,
            _appearance_sub: None,
            last_custom_dialog: None,
            troubleshooting: false,
            show_prepare_help: false,
            show_release_details: false,
            report_path_initialized: false,
            has_receipt,
            show_install_details: false,
            show_checks: false,
            show_connection: false,
            show_changes: false,
            show_manual: false,
            networks_open: false,
            welcome: true,
            appearance_open: false,
        };
        app.subscribe_inputs(cx);
        app
    }

    fn subscribe_inputs(&mut self, cx: &mut Context<Self>) {
        let sub = cx.subscribe(&self.host_input.clone(), |this, _, event: &InputEvent, cx| {
            if matches!(event, InputEvent::Change) {
                let value = this.host_input.read(cx).value().to_string();
                let effects = this.controller.manual_set_host(&value);
                this.dispatch_effects_only(effects);
                cx.notify();
            }
        });
        self._subs.push(sub);
        let sub = cx.subscribe(&self.port_input.clone(), |this, _, event: &InputEvent, cx| {
            if matches!(event, InputEvent::Change) {
                let value = this.port_input.read(cx).value().to_string();
                let effects = this.controller.manual_set_port(&value);
                this.dispatch_effects_only(effects);
                cx.notify();
            }
        });
        self._subs.push(sub);
        let sub = cx.subscribe(&self.backup_dest_input.clone(), |this, _, event: &InputEvent, cx| {
            if matches!(event, InputEvent::Change) {
                let value = this.backup_dest_input.read(cx).value().to_string();
                this.controller.review_set_backup_dest(&value);
                cx.notify();
            }
        });
        self._subs.push(sub);
        let sub = cx.subscribe(&self.report_path_input.clone(), |this, _, event: &InputEvent, cx| {
            if matches!(event, InputEvent::Change) {
                let value = this.report_path_input.read(cx).value().to_string();
                this.controller.set_report_path(&value);
                cx.notify();
            }
        });
        self._subs.push(sub);
        let sub = cx.subscribe(&self.key_path_input.clone(), |this, _, event: &InputEvent, cx| {
            if matches!(event, InputEvent::Change) {
                let path = this.key_path_input.read(cx).value().to_string();
                if matches!(this.controller.connect.auth_choice, Some(AuthChoice::KeyFile { .. })) {
                    this.controller
                        .set_connect_auth_choice(AuthChoice::KeyFile { path });
                    cx.notify();
                }
            }
        });
        self._subs.push(sub);
    }

    pub fn attach_window(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let weak = cx.entity().downgrade();
        window.on_window_should_close(cx, move |_window, cx| {
            weak.update(cx, |app, cx| {
                let decision = app.controller.close_requested();
                cx.notify();
                decision == CloseDecision::Allow
            })
            .unwrap_or(true)
        });
        let weak2 = cx.entity().downgrade();
        let appearance_sub = window.observe_window_appearance(move |window, cx| {
            let is_dark = matches!(
                window.appearance(),
                WindowAppearance::Dark | WindowAppearance::VibrantDark
            );
            let _ = weak2.update(cx, |app, cx| {
                if app.appearance == AppearancePref::Auto && app.active_dark != is_dark {
                    app.active_dark = is_dark;
                    apply_kit_theme(cx, app.active_dark, app.high_contrast);
                    cx.notify();
                }
            });
        });
        self._appearance_sub = Some(appearance_sub);
        let effects = self.controller.begin();
        self.dispatch_effects_only(effects);
        window.focus(&self.heading_focus, cx);
    }

    pub(crate) fn apply_and_sync_pub(
        &mut self,
        effects: Vec<Effect>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        self.apply_and_sync(effects, window, cx);
    }

    pub(crate) fn after_change_pub(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.after_change(window, cx);
    }

    pub(crate) fn submit_backup_pub(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.submit_backup(window, cx);
    }

    fn current_palette(&self) -> Palette {
        palette(self.active_dark, self.high_contrast)
    }

    fn set_theme(&mut self, appearance: AppearancePref, high_contrast: bool, window: &mut Window, cx: &mut Context<Self>) {
        self.appearance = appearance;
        self.high_contrast = high_contrast;
        self.active_dark = match appearance {
            AppearancePref::Auto => matches!(
                window.appearance(),
                WindowAppearance::Dark | WindowAppearance::VibrantDark
            ),
            AppearancePref::Light => false,
            AppearancePref::Dark => true,
        };
        apply_kit_theme(cx, self.active_dark, self.high_contrast);
        cx.notify();
    }

    // ------------------------------------------------------------------
    // Worker events and effects
    // ------------------------------------------------------------------

    fn handle_worker_event(&mut self, event: WorkerEvent, cx: &mut Context<Self>) {
        let effects = self.controller.apply_worker_event(event);
        self.dispatch_effects_only(effects);
        cx.notify();
    }

    fn dispatch_effects_only(&mut self, effects: Vec<Effect>) {
        for effect in effects {
            self.dispatch_effect_no_window(effect);
        }
    }

    fn dispatch_effect_no_window(&mut self, effect: Effect) {
        match effect {
            Effect::VerifyRelease => {
                let run_id = self
                    .controller
                    .release_check_run
                    .clone()
                    .unwrap_or_else(|| "release".into());
                self.worker.send(WorkerCommand::VerifyRelease { run_id });
            }
            Effect::RefreshInterfaces => {
                self.worker.send(WorkerCommand::RefreshInterfaces {
                    run_id: format!("interfaces-{}", now_unix()),
                });
            }
            Effect::BrowseServices { run_id, interface } => {
                self.worker.send(WorkerCommand::BrowseServices { run_id, interface });
            }
            Effect::ProbeHostKey {
                run_id,
                endpoint,
                interface,
            } => {
                self.worker.send(WorkerCommand::ProbeHostKey {
                    run_id,
                    endpoint,
                    interface,
                });
            }
            Effect::PinHostKey {
                endpoint,
                key,
                replace,
            } => {
                self.worker.send(WorkerCommand::PinHostKey {
                    run_id: format!("pin-{}", now_unix()),
                    endpoint,
                    key,
                    replace,
                });
            }
            Effect::Connect {
                run_id,
                endpoint,
                pin,
                auth,
                password,
            } => {
                self.worker.send(WorkerCommand::Connect {
                    run_id,
                    endpoint,
                    pin,
                    auth,
                    password,
                });
            }
            Effect::RunChecks {
                run_id,
                endpoint,
                pin,
            } => {
                self.worker.send(WorkerCommand::RunChecks {
                    run_id,
                    endpoint,
                    pin,
                });
            }
            Effect::RunBackup {
                run_id,
                destination,
                passphrase,
            } => {
                self.worker.send(WorkerCommand::RunBackup {
                    run_id,
                    destination,
                    passphrase,
                });
            }
            Effect::RunInstall {
                run_id,
                mode,
                tile,
                release_digest,
                stock_sha256,
                state_digest,
                expected_version,
            } => {
                self.worker.send(WorkerCommand::RunInstall {
                    run_id,
                    mode,
                    tile,
                    release_digest,
                    stock_sha256,
                    state_digest,
                    expected_version,
                });
            }
            Effect::CancelJob { run_id } => {
                self.worker.cancel(&run_id);
            }
            Effect::ReadDiagnostics { run_id } => {
                self.worker.send(WorkerCommand::ReadDiagnostics { run_id });
            }
            Effect::Reconnect {
                run_id,
                endpoint,
                pin,
                auth,
                password,
                boot_before,
                expected_version,
            } => {
                self.worker.send(WorkerCommand::Reconnect {
                    run_id,
                    endpoint,
                    pin,
                    auth,
                    password,
                    boot_before,
                    expected_version,
                });
            }
            Effect::InspectOutcome { run_id } => {
                let expected_version = self
                    .controller
                    .receipt()
                    .map(|r| r.expected_version.clone())
                    .unwrap_or_else(|| APP_VERSION.into());
                self.worker.send(WorkerCommand::InspectOutcome {
                    run_id,
                    expected_version,
                });
            }
            Effect::ListAgentIdentities { run_id } => {
                self.worker.send(WorkerCommand::ListAgentIdentities { run_id });
            }
            Effect::SaveReceipt(receipt) => {
                if let Err(_) = save_receipt(&receipt) {
                    self.controller.status_message =
                        Some("Could not save the private resumable receipt.".into());
                }
            }
            Effect::ClearReceipt => {
                let _ = fs::remove_file(receipt_path());
                self.has_receipt = false;
            }
            Effect::SaveReport { path, contents } => {
                let event = match export_report(&path, &contents) {
                    Ok(()) => local_event("local-report", WorkerEventPayload::ReportSaved { path }),
                    Err(err) => local_event("local-report", WorkerEventPayload::ReportSaveFailed(err)),
                };
                let effects = self.controller.apply_worker_event(event);
                self.dispatch_effects_only(effects);
            }
        }
    }

    fn apply_and_sync(
        &mut self,
        effects: Vec<Effect>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        self.dispatch_effects_only(effects);
        self.after_change(window, cx);
    }

    fn after_change(&mut self, _window: &mut Window, cx: &mut Context<Self>) {
        if self.troubleshooting && !self.troubleshooting_active() {
            self.troubleshooting = false;
        }
        cx.notify();
    }

    fn welcome_active(&self) -> bool {
        self.controller.step == Step::Prepare
            && self.welcome
            && self.controller.receipt().is_none()
    }

    fn troubleshooting_active(&self) -> bool {
        self.troubleshooting
            && match self.controller.step {
                Step::Restart => {
                    self.controller.restart.status == RestartStatus::AwaitingUserCheck
                }
                Step::Finish => {
                    self.controller.finish.outcome == Some(FinalOutcome::PendingUserCheck)
                        && self.controller.restart.status == RestartStatus::AwaitingUserCheck
                }
                _ => false,
            }
    }

    fn sync_focus(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if self.troubleshooting && !self.troubleshooting_active() {
            self.troubleshooting = false;
        }
        let context = FocusContext {
            welcome: self.welcome_active(),
            step: self.controller.step,
            troubleshooting: self.troubleshooting_active(),
        };
        let dialog = self.controller.dialog.clone();

        if dialog != self.last_custom_dialog {
            if dialog.is_some() {
                if self.last_custom_dialog.is_none() {
                    self.focus_before_dialog = window.focused(cx);
                }
                window.focus(&self.dialog_initial_focus, cx);
            } else {
                let restore = self
                    .focus_before_dialog
                    .take()
                    .filter(|handle| handle.is_rendered(window));
                if let Some(handle) = restore {
                    window.focus(&handle, cx);
                } else {
                    window.focus(&self.heading_focus, cx);
                }
            }
        } else if dialog.is_none() && self.last_focus_context != Some(context) {
            window.focus(&self.heading_focus, cx);
        }

        self.last_custom_dialog = dialog;
        self.last_focus_context = Some(context);
    }

    fn modal_about(
        &mut self,
        p: &Palette,
        _window: &mut Window,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let credit = |id: &'static str, label: &'static str, url: &'static str| {
            Button::new(id)
                .ghost()
                .small()
                .label(label)
                .icon(IconName::ExternalLink)
                .tooltip(url)
                .on_click(move |_, _, cx| cx.open_url(url))
        };
        let content = div()
            .flex()
            .flex_col()
            .gap_3()
            .text_size(px(14.))
            .line_height(px(21.))
            .text_color(p.text_primary)
            .child("Nactopus lets you install, update and configure homebrew apps and tweaks on your car’s display.")
            .child(
                div()
                    .text_color(p.text_secondary)
                    .child("Connect to your NAC over Wi-Fi to check compatibility. The installer checks your exact hardware and firmware before installing."),
            )
            .child(
                div()
                    .flex()
                    .flex_wrap()
                    .items_center()
                    .justify_between()
                    .gap_2()
                    .child(
                        Button::new("about-repository")
                            .secondary()
                            .icon(IconName::Github)
                            .label("View on GitHub")
                            .on_click(|_, _, cx| {
                                cx.open_url("https://github.com/rootedetc/Nactopus")
                            }),
                    )
                    .child(hint(p, format!("Version {APP_VERSION}"))),
            )
            .child(divider(p))
            .child(section_heading(p, "Credits"))
            .child(
                div()
                    .flex()
                    .flex_col()
                    .gap_1()
                    .child(hint(p, "Nactopus by rootedetc"))
                    .child(hint(
                        p,
                        "Built with Rust, GPUI and Longbridge GPUI Kit. Icons by Lucide.",
                    )),
            );
        let close = Button::new("about-close")
            .secondary()
            .track_focus(&self.dialog_initial_focus)
            .label("Close")
            .on_click(cx.listener(|this, _, window, cx| {
                this.controller.dismiss_dialog();
                this.after_change(window, cx);
            }));
        self.modal_shell(p, cx, 540., "About Nactopus", content, close)
    }

    fn modal_report(
        &mut self,
        p: &Palette,
        _window: &mut Window,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let report_text = self
            .controller
            .finish
            .report_preview
            .clone()
            .unwrap_or_else(|| "{}".into());
        let content = div()
            .id("report-preview-inner")
            .test_support()
            .max_h(px(360.))
            .overflow_y_scrollbar()
            .p(px(12.))
            .rounded(px(8.))
            .bg(p.bg_secondary)
            .border_1()
            .border_color(p.border_subtle)
            .text_size(px(12.))
            .line_height(px(18.))
            .child(mono(p, report_text));
        let close = Button::new("report-preview-close")
            .secondary()
            .track_focus(&self.dialog_initial_focus)
            .label("Close")
            .on_click(cx.listener(|this, _, window, cx| {
                this.controller.dismiss_dialog();
                this.after_change(window, cx);
            }));
        self.modal_shell(p, cx, 620., "Report preview", content, close)
    }

    // ------------------------------------------------------------------
    // Render
    // ------------------------------------------------------------------

    fn render_tools(&self, welcome: bool, cx: &mut Context<Self>) -> Div {
        div()
            .flex()
            .items_center()
            .justify_center()
            .gap_1()
            .when(welcome && self.appearance_open, |row| {
                row.child(
                    Button::new("footer-cancel")
                        .ghost()
                        .icon(IconName::CircleX)
                        .accessibility_label("Cancel")
                        .tooltip("Cancel")
                        .on_click(cx.listener(|this, _, window, cx| {
                            let effects = this.controller.request_cancel();
                            this.apply_and_sync(effects, window, cx);
                        })),
                )
            })
            .child(
                Button::new("appearance-toggle")
                    .ghost()
                    .icon(IconName::Settings)
                    .accessibility_label("Settings")
                    .tooltip("Settings")
                    .on_click(cx.listener(|this, _, _, cx| {
                        this.appearance_open = !this.appearance_open;
                        cx.notify();
                    })),
            )
            .child(
                Button::new("diagnostics-button")
                    .ghost()
                    .icon(IconName::FileText)
                    .accessibility_label("Diagnostics")
                    .tooltip("Diagnostics")
                    .on_click(cx.listener(|this, _, window, cx| {
                        let effects = this.controller.request_diagnostics();
                        this.apply_and_sync(effects, window, cx);
                    })),
            )
            .child(
                Button::new("about-button")
                    .ghost()
                    .icon(IconName::Info)
                    .accessibility_label("About and credits")
                    .tooltip("About and credits")
                    .on_click(cx.listener(|this, _, window, cx| {
                        this.controller.open_about();
                        this.after_change(window, cx);
                    })),
            )
    }

    fn render_shell(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let p = self.current_palette();
        let step = self.controller.step;
        let welcome = self.welcome_active();
        let compact = window.viewport_size().width < px(860.);
        let show_sidebar = !welcome && !compact;
        let target_strip = self.controller.target.clone();
        let status_line = self.live_status();
        let crest = crest_image();
        let inset = cfg!(target_os = "macos") && !window.is_fullscreen();

        let sidebar = div()
            .id("step-rail")
            .test_support()
            .flex()
            .flex_col()
            .flex_none()
            .h_full()
            .w(px(196.))
            .p_3()
            .gap_1()
            .when(inset, |d| d.pt(px(40.)))
            .bg(p.bg_secondary)
            .border_r_1()
            .border_color(p.border_subtle)
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap_2()
                    .px_2()
                    .py_1()
                    .child(img(crest.clone()).size(px(28.)))
                    .child(
                        div()
                            .font_weight(FontWeight::SEMIBOLD)
                            .text_size(px(16.))
                            .child("Nactopus"),
                    ),
            )
            .children(Step::ALL.into_iter().map(|item| {
                let active = step == item;
                let done = item < step;
                let fg = if active {
                    p.text_on_color
                } else if done {
                    p.text_positive
                } else {
                    p.text_secondary
                };
                let group = match item {
                    Step::Prepare => Some("Your NAC"),
                    Step::Review => Some("Installation"),
                    _ => None,
                };
                div()
                    .flex()
                    .flex_col()
                    .when_some(group, |d, title| {
                        d.child(
                            div()
                                .px_2()
                                .pt_2()
                                .pb_1()
                                .text_size(px(12.))
                                .text_color(p.text_secondary)
                                .child(title),
                        )
                    })
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .gap_3()
                            .px_3()
                            .h(px(32.))
                            .rounded(px(7.))
                            .when(active, |d| d.bg(p.bg_accent))
                            .child(symbol(step_icon(item), 17., fg))
                            .child(
                                div()
                                    .text_size(px(14.))
                                    .text_color(if active { fg } else { p.text_primary })
                                    .font_weight(FontWeight::MEDIUM)
                                    .child(item.label()),
                            ),
                    )
            }))
            .child(div().flex_1())
            .child(
                div()
                    .id("rail-utilities")
                    .test_support()
                    .border_t_1()
                    .border_color(p.border_subtle)
                    .pt_2()
                    .child(self.render_tools(welcome, cx)),
            );

        let compact_header = div()
            .id("compact-step-header")
            .test_support()
            .flex()
            .flex_none()
            .items_center()
            .justify_between()
            .gap_3()
            .pl(px(if inset { 86. } else { 20. }))
            .pr(px(20.))
            .py(px(10.))
            .when(!welcome, |d| {
                d.bg(p.bg_secondary)
                    .border_b_1()
                    .border_color(p.border_subtle)
            })
            .when(welcome, |d| d.h(px(40.)))
            .when(!welcome, |d| {
                d.child(
                    div()
                        .text_size(px(13.))
                        .font_weight(FontWeight::MEDIUM)
                        .text_color(p.text_secondary)
                        .child(format!("Step {} of 8 · {}", step.number(), step.label())),
                )
                .child(
                    div()
                        .flex()
                        .items_center()
                        .gap_1()
                        .children(Step::ALL.into_iter().map(|item| {
                            let active = item == step;
                            let done = item < step;
                            div()
                                .h(px(7.))
                                .w(px(if active { 18. } else { 7. }))
                                .rounded_full()
                                .bg(if active {
                                    p.bg_accent
                                } else if done {
                                    p.text_positive
                                } else {
                                    p.border_strong
                                })
                        })),
                )
            });

        let appearance = div()
            .id("appearance-options")
            .test_support()
            .flex()
            .flex_wrap()
            .flex_none()
            .justify_end()
            .items_center()
            .gap_2()
            .px_4()
            .pb_2()
            .child(
                div().flex().items_center().gap_1().children(
                    [AppearancePref::Auto, AppearancePref::Light, AppearancePref::Dark]
                        .into_iter()
                        .map(|pref| {
                            let selected = self.appearance == pref;
                            let mut button = Button::new(("appearance", pref as usize))
                                .label(pref.label())
                                .h(px(26.))
                                .small();
                            button = if selected { button.primary() } else { button.ghost() };
                            button.on_click(cx.listener(move |this, _, window, cx| {
                                this.set_theme(pref, this.high_contrast, window, cx);
                            }))
                        }),
                ),
            )
            .child(
                Button::new("contrast-toggle")
                    .label(if self.high_contrast {
                        "High contrast: on"
                    } else {
                        "High contrast"
                    })
                    .h(px(26.))
                    .small()
                    .when(self.high_contrast, |b| b.primary())
                    .on_click(cx.listener(|this, _, window, cx| {
                        let hc = !this.high_contrast;
                        this.set_theme(this.appearance, hc, window, cx);
                    })),
            );

        let strip = target_strip.map(|t| {
            div()
                .id("target-strip")
                .test_support()
                .aria_label("Selected NAC")
                .flex()
                .flex_wrap()
                .items_center()
                .gap_2()
                .px(px(20.))
                .py(px(8.))
                .flex_none()
                .bg(p.bg_primary)
                .border_b_1()
                .border_color(p.border_subtle)
                .child(
                    div()
                        .flex()
                        .items_center()
                        .gap_1()
                        .child(div().text_size(px(12.)).text_color(p.text_secondary).child("NAC"))
                        .child(div().text_size(px(12.5)).font_weight(FontWeight::MEDIUM).text_color(p.text_primary).child(t.address)),
                )
                .child(div().text_size(px(12.)).text_color(p.text_tertiary).child("·"))
                .child(
                    div()
                        .flex()
                        .items_center()
                        .gap_1()
                        .child(div().text_size(px(12.)).text_color(p.text_secondary).child("Firmware"))
                        .child(div().text_size(px(12.5)).font_weight(FontWeight::MEDIUM).text_color(p.text_primary).child(t.firmware)),
                )
                .child(div().text_size(px(12.)).text_color(p.text_tertiary).child("·"))
                .child(
                    div()
                        .flex()
                        .items_center()
                        .gap_1()
                        .child(div().text_size(px(12.)).text_color(p.text_secondary).child("Nactopus"))
                        .child(div().text_size(px(12.5)).font_weight(FontWeight::MEDIUM).text_color(p.text_primary).child(t.version)),
                )
                .when_some(t.mode, |d, m| {
                    d.child(div().text_size(px(12.)).text_color(p.text_tertiary).child("·"))
                        .child(
                            div()
                                .flex()
                                .items_center()
                                .gap_1()
                                .child(div().text_size(px(12.)).text_color(p.text_secondary).child("Mode"))
                                .child(div().text_size(px(12.5)).font_weight(FontWeight::MEDIUM).text_color(p.text_primary).child(m.label())),
                        )
                })
        });

        let content = if welcome {
            self.welcome_screen(&p, crest.clone(), window, cx)
        } else {
            self.render_step_content(&p, window, cx)
        };
        let live = LiveRegion::new("installer-status", status_line)
            .absolute()
            .size_0()
            .overflow_hidden();

        let pane = div()
            .flex()
            .flex_col()
            .flex_1()
            .min_w_0()
            .h_full()
            .when(!show_sidebar, |d| d.child(compact_header))
            .when(!welcome, |d| d.when_some(strip, |d, strip| d.child(strip)))
            .child(div().flex().flex_1().min_h_0().child(content))
            .when(!welcome, |d| d.child(self.render_footer(&p, window, cx)))
            .when(!show_sidebar, |d| {
                d.child(
                    div()
                        .id("rail-utilities")
                        .test_support()
                        .border_t_1()
                        .border_color(p.border_subtle)
                        .py_1()
                        .child(self.render_tools(welcome, cx)),
                )
            })
            .when(self.appearance_open, |d| d.child(appearance));

        let mut root = div()
            .id("installer-root")
            .test_support()
            .relative()
            .flex()
            .size_full()
            .when(show_sidebar, |d| d.flex_row_reverse())
            .bg(p.bg_body)
            .text_color(p.text_primary)
            .on_key_down(cx.listener(|this, event: &KeyDownEvent, window, cx| {
                if event.keystroke.key == "enter"
                    && !event.keystroke.modifiers.modified()
                    && !window.default_prevented()
                {
                    this.activate_enter(window, cx);
                }
            }))
            .child(pane)
            .when(show_sidebar, |d| d.child(sidebar))
            .when(inset, |d| {
                d.child(
                    div()
                        .absolute()
                        .top_0()
                        .left_0()
                        .right_0()
                        .h(px(30.))
                        .on_mouse_down(MouseButton::Left, |event, window, _| {
                            if event.click_count == 2 {
                                window.zoom_window();
                            } else {
                                window.start_window_move();
                            }
                        }),
                )
            })
            .child(live);
        if let Some(overlay) = self.render_modal(&p, window, cx) {
            root = root.child(overlay);
        }
        root
    }

    fn welcome_screen(&self, p: &Palette, crest: std::sync::Arc<Image>, window: &Window, cx: &mut Context<Self>) -> AnyElement {
        let compact = window.viewport_size().height < px(630.) || window.viewport_size().width < px(860.);
        let dots = || div().flex().items_center().gap(px(6.)).children(
            (0..3).map(|_| div().size(px(3.)).rounded_full().bg(p.text_tertiary)));
        div().id("welcome-scroll").test_support().flex().flex_col().size_full().items_center()
            .overflow_y_scrollbar().px(px(20.))
            .child(div().flex_1().flex().flex_col().justify_center().items_center()
                .child(div().flex().items_center().gap(px(20.)).mb(px(if compact { 18. } else { 36. }))
                    .child(symbol(include_bytes!("icons/laptop.svg"), 46., p.text_primary))
                    .child(dots())
                    .child(img(crest).size(px(72.)))
                    .child(dots())
                    .child(symbol(include_bytes!("icons/car-front.svg"), 46., p.text_primary)))
                .child(
                    div()
                        .id("step-heading")
                        .test_support()
                        .track_focus(&self.heading_focus)
                        .role(Role::Heading)
                        .aria_level(1)
                        .aria_label("Nactopus for your NAC")
                        .text_size(px(if compact { 36. } else { 46. }))
                        .line_height(px(56.))
                        .font_weight(FontWeight::SEMIBOLD)
                        .child("Nactopus for your NAC"),
                )
                .child(div().mt_2().text_size(px(17.)).line_height(px(25.))
                    .child("Install and manage apps on your car’s display."))
                .child(div().mt_3().text_size(px(14.)).text_color(p.text_secondary)
                    .child("Park safely and connect both devices to the same Wi-Fi."))
                .child(div().mt(px(24.))
                    .child(button_primary("welcome-action", "Get started", true).h(px(42.)).px_6()
                        .on_click(cx.listener(|this, _, _, cx| {
                            this.welcome = false;
                            this.troubleshooting = false;
                            this.appearance_open = false;
                            cx.notify();
                        }))))
                .child(Button::new("access-help").mt_3().ghost().label("What do I need?")
                    .on_click(cx.listener(|this, _, window, cx| {
                        this.controller.dialog = Some(Dialog::AuthHelp);
                        this.apply_and_sync_pub(vec![], window, cx);
                    }))))
            .child(div().mb_5().child(hint(p, "Requires authorized root SSH. The installer checks your exact hardware and firmware before installation.")))
            .into_any_element()
    }

    fn screen_copy(&self) -> (String, String) {
        if self.troubleshooting_active() {
            return (
                "Nactopus didn’t open — let’s check a few things".into(),
                "The installer’s own checks passed. This is about what you see on the car’s display.".into(),
            );
        }

        let c = &self.controller;
        match c.step {
            Step::Prepare => {
                let title = if c.release.status == ReleaseStatus::Failed && !c.discovery_only() {
                    "Installation unavailable"
                } else {
                    "Prepare your NAC"
                };
                let subtitle = match c.release.status {
                    ReleaseStatus::Pending | ReleaseStatus::Verifying => {
                        "Checking the installer on this computer…"
                    }
                    ReleaseStatus::Failed if !c.discovery_only() => {
                        "This build cannot install Nactopus. No changes have been made."
                    }
                    _ => "Confirm these three things before connecting.",
                };
                (title.into(), subtitle.into())
            }
            Step::Find => (
                "Find your NAC".into(),
                "Connect your computer and car to the same Wi-Fi.".into(),
            ),
            Step::Connect => match c.connect.phase {
                ConnectPhase::Idle => (
                    "Connect and verify".into(),
                    "Verify the fingerprint before sharing a password or key.".into(),
                ),
                ConnectPhase::ProbingIdentity => (
                    "Connecting to your NAC…".into(),
                    "Reading the fingerprint before any password or key is sent.".into(),
                ),
                ConnectPhase::FirstUseTrust => (
                    "Verify your NAC".into(),
                    "Compare the fingerprint before any password or key is sent.".into(),
                ),
                ConnectPhase::AwaitingCredentials => (
                    "Sign in to your NAC".into(),
                    "The fingerprint was checked. Choose how to sign in.".into(),
                ),
                ConnectPhase::Authenticating => (
                    "Signing in…".into(),
                    "The installer is checking the signed-in account and NAC details.".into(),
                ),
                ConnectPhase::Connected => (
                    "Connected to your NAC".into(),
                    "Signed in with authorized root SSH.".into(),
                ),
                ConnectPhase::HostKeyChanged => (
                    "Host key changed".into(),
                    "The fingerprint does not match the saved key. Connection is blocked.".into(),
                ),
                ConnectPhase::InsufficientPermissions => (
                    "Root access required".into(),
                    "This account signed in but does not have root permission.".into(),
                ),
                ConnectPhase::Failed => (
                    "Could not connect".into(),
                    "Check the address and Wi-Fi, then try again.".into(),
                ),
            },
            Step::Check => {
                let total = c.checks.checks.len();
                if c.checks.status == ChecksStatus::Running {
                    (
                        "Checking your NAC…".into(),
                        "Running read-only checks. Nothing is being changed.".into(),
                    )
                } else if c.checks.error.is_some() {
                    (
                        "Checks could not complete".into(),
                        "Review the error and try again. Nothing was changed on the unit.".into(),
                    )
                } else if c.checks.expired {
                    (
                        "Checks expired".into(),
                        "Run the checks again before installing.".into(),
                    )
                } else if total > 0 && c.checks_passed() {
                    (
                        "Your NAC is ready".into(),
                        format!("All {total} checks passed. Nothing was changed on the unit."),
                    )
                } else if total > 0 {
                    (
                        "Nactopus can’t be installed on this NAC yet".into(),
                        format!(
                            "{} checks need attention. Nothing was changed on the unit.",
                            c.blocking_checks().len()
                        ),
                    )
                } else {
                    (
                        "Check your NAC".into(),
                        "Review read-only compatibility results before continuing.".into(),
                    )
                }
            }
            Step::Review => (
                "Protect and review".into(),
                "Nothing has been written yet. Check the backup and planned changes.".into(),
            ),
            Step::Install => {
                if c.install.lock_cancel {
                    (
                        "Finishing a safe step".into(),
                        "Keep the car on and this window open. Cancellation is paused for safety.".into(),
                    )
                } else if c.install.error.is_some() {
                    (
                        "Install stopped".into(),
                        "Review what happened and the next safe action.".into(),
                    )
                } else {
                    (
                        "Install Nactopus".into(),
                        "Keep the NAC powered and connected while installation is in progress.".into(),
                    )
                }
            }
            Step::Restart => match c.restart.status {
                RestartStatus::AwaitRestart => (
                    "Restart your NAC".into(),
                    "Keep the vehicle parked and the NAC powered.".into(),
                ),
                RestartStatus::AwaitingReconnect => (
                    "Reconnect to your NAC".into(),
                    "Once the car rejoins Wi-Fi, reconnect to verify the installation.".into(),
                ),
                RestartStatus::Reconnecting => (
                    "Checking the restart…".into(),
                    "Checking the saved key, new start, version and services.".into(),
                ),
                RestartStatus::AwaitingUserCheck => (
                    "Open Nactopus on your NAC".into(),
                    "The installer’s checks passed. Confirm what you see on the car’s display.".into(),
                ),
                RestartStatus::NeedsRecovery => (
                    "Your NAC needs recovery".into(),
                    "Automated checks did not confirm a safe outcome. Do not retry installation.".into(),
                ),
                RestartStatus::OutcomeUnknown => (
                    "The outcome is unknown".into(),
                    "Inspect the NAC read-only before trying again.".into(),
                ),
            },
            Step::Finish => match c.finish.outcome {
                Some(FinalOutcome::Verified) => (
                    "Nactopus is installed!".into(),
                    "Installer checks and your on-screen check are complete.".into(),
                ),
                Some(FinalOutcome::PendingUserCheck)
                    if c.restart.status == RestartStatus::AwaitingUserCheck =>
                {
                    (
                        "Almost done".into(),
                        "The installer confirmed what it can see. Now check the car’s display.".into(),
                    )
                }
                Some(FinalOutcome::PendingUserCheck) => (
                    "Installed — restart when convenient".into(),
                    "Nactopus loads after the next restart.".into(),
                ),
                Some(FinalOutcome::NeedsRecovery) => (
                    "Nactopus needs recovery".into(),
                    "Follow the reviewed recovery steps. Do not retry installation.".into(),
                ),
                None => (
                    "Finish setup".into(),
                    "Review the outcome and save a copy of the report.".into(),
                ),
            },
        }
    }

    fn render_step_content(
        &mut self,
        p: &Palette,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let step = self.controller.step;
        let compact = window.viewport_size().width < px(860.);
        let troubleshooting = self.troubleshooting_active();
        let (title, subtitle) = self.screen_copy();
        let has_hero = !troubleshooting && matches!(step, Step::Connect | Step::Finish);
        let header = (!has_hero).then(|| {
            div()
                .flex()
                .flex_wrap()
                .items_center()
                .gap_4()
                .justify_between()
                .child(
                    div()
                        .flex()
                        .flex_col()
                        .gap_1()
                        .child(
                            div()
                                .id("step-heading")
                                .test_support()
                                .track_focus(&self.heading_focus)
                                .role(Role::Heading)
                                .aria_level(1)
                                .aria_label(title.clone())
                                .text_size(px(28.))
                                .line_height(px(35.))
                                .font_weight(FontWeight::SEMIBOLD)
                                .child(title.clone()),
                        )
                        .child(
                            div()
                                .id("step-subtitle")
                                .test_support()
                                .text_size(px(14.))
                                .line_height(px(21.))
                                .text_color(p.text_secondary)
                                .child(subtitle),
                        ),
                )
        });
        let body = if troubleshooting {
            steps::render_troubleshooting(self, p, window, cx)
        } else {
            steps::render_step(self, p, window, cx)
        };
        let content_body = if has_hero {
            div()
                .id("step-heading")
                .test_support()
                .track_focus(&self.heading_focus)
                .role(Role::Heading)
                .aria_level(1)
                .aria_label(title.clone())
                .child(body)
                .into_any_element()
        } else {
            div().child(body).into_any_element()
        };
        div()
            .id(("content-scroll", step.index()))
            .test_support()
            .flex()
            .flex_col()
            .flex_1()
            .min_h_0()
            .overflow_y_scrollbar()
            .child(
                div()
                    .flex()
                    .flex_col()
                    .gap_4()
                    .w_full()
                    .flex_none()
                    .max_w(px(760.))
                    .mx_auto()
                    .px(px(if compact { 20. } else { 24. }))
                    .pt(px(if compact {
                        20.
                    } else if cfg!(target_os = "macos") {
                        34.
                    } else {
                        24.
                    }))
                    .pb(px(16.))
                    .when_some(header, |d, header| d.child(header))
                    .child(content_body)
                    .with_animation(
                        ("enter-step", step.index()),
                        Animation::new(Duration::from_millis(if cx.reduce_motion() {
                            1
                        } else {
                            240
                        })),
                        |d, t| {
                            d.opacity(0.35 + t * 0.65)
                                .relative()
                                .top(px(9. * (1. - t).powi(3)))
                        },
                    ),
            )
            .into_any_element()
    }

    fn render_footer(
        &mut self,
        p: &Palette,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> gpui_kit::base::ObservedElement<Stateful<Div>> {
        let step = self.controller.step;
        let compact = window.viewport_size().width < px(860.);
        let back_enabled = matches!(
            step,
            Step::Find | Step::Connect | Step::Check | Step::Review
        );
        let cancel_enabled = self.controller.dialog != Some(Dialog::FinishingSafeStep)
            && !(step == Step::Install
                && self.controller.install.active
                && (self.controller.install.lock_cancel
                    || self.controller.install.phase.is_commit_or_later()));
        let message = self
            .controller
            .status_message
            .clone()
            .or_else(|| self.controller.install.notice.clone())
            .or_else(|| self.controller.find.notice.clone())
            .unwrap_or_default();

        let mut back = Button::new("footer-back")
            .secondary()
            .label("Back")
            .h(px(34.))
            .disabled(!back_enabled);
        if back_enabled {
            back = back.on_click(cx.listener(|this, _, window, cx| {
                this.troubleshooting = false;
                let effects = this.controller.go_back();
                this.apply_and_sync(effects, window, cx);
            }));
        }

        let mut cancel = Button::new("footer-cancel")
            .ghost()
            .label("Cancel")
            .h(px(34.))
            .disabled(!cancel_enabled);
        if cancel_enabled {
            cancel = cancel.on_click(cx.listener(|this, _, window, cx| {
                let effects = this.controller.request_cancel();
                this.apply_and_sync(effects, window, cx);
            }));
        }

        let (primary_label, primary_enabled, primary_kind) = self.primary_action();
        let primary = if step == Step::Prepare && !self.controller.discovery_only() && self.controller.release.status == ReleaseStatus::Failed {
            button_primary("release-retry", "Retry verification", true)
                .on_click(cx.listener(|this, _, window, cx| {
                    let effects = this.controller.retry_release_verification();
                    this.apply_and_sync_pub(effects, window, cx);
                }))
        } else {
            self.render_primary_button(
            &primary_label,
            primary_enabled,
            primary_kind,
            p,
            window,
            cx,
        )};

        div()
            .id("step-footer")
            .test_support()
            .flex()
            .flex_wrap()
            .items_center()
            .gap_2()
            .w_full()
            .max_w(px(760.))
            .mx_auto()
            .min_h(px(68.))
            .px(px(if compact { 16. } else { 20. }))
            .py(px(10.))
            .flex_none()
            .border_t_1()
            .border_color(p.border_subtle)
            .child(
                div()
                    .when(compact, |d| d.w_full().flex_none())
                    .when(!compact, |d| d.flex_1())
                    .min_w_0()
                    .text_size(px(12.))
                    .line_height(px(16.))
                    .text_color(p.text_secondary)
                    .child(message),
            )
            .child(cancel)
            .when(step == Step::Prepare && self.controller.receipt().is_none(), |row| {
                row.child(
                    Button::new("welcome-back")
                        .secondary()
                        .label("Back")
                        .on_click(cx.listener(|this, _, _, cx| {
                            this.welcome = true;
                            this.troubleshooting = false;
                            cx.notify();
                        })),
                )
            })
            .when(step != Step::Prepare, |row| row.child(back))
            .child(primary)
    }

    fn render_primary_button(
        &self,
        label: &str,
        enabled: bool,
        _kind: PrimaryKind,
        _p: &Palette,
        _window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Button {
        let mut button = button_primary("footer-primary", label.to_string(), enabled);
        if enabled {
            button = button.on_click(cx.listener(|this, _, window, cx| {
                this.activate_primary(window, cx);
            }));
        }
        button
    }

    fn activate_enter(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if window.default_prevented() || self.controller.dialog.is_some() {
            return;
        }
        let editing = [
            &self.host_input,
            &self.port_input,
            &self.password_input,
            &self.key_path_input,
            &self.backup_dest_input,
            &self.backup_passphrase_input,
            &self.report_path_input,
        ]
        .into_iter()
        .any(|input| input.read(cx).focus_handle(cx).is_focused(window));
        if editing {
            return;
        }
        if self.welcome_active() {
            self.welcome = false;
            self.troubleshooting = false;
            self.appearance_open = false;
            cx.notify();
            return;
        }
        self.activate_primary(window, cx);
    }

    fn activate_primary(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if self.controller.step == Step::Prepare
            && !self.controller.discovery_only()
            && self.controller.release.status == ReleaseStatus::Failed
        {
            let effects = self.controller.retry_release_verification();
            self.apply_and_sync(effects, window, cx);
            return;
        }

        let (_, enabled, kind) = self.primary_action();
        if !enabled {
            return;
        }
        match kind {
            PrimaryKind::PrepareContinue => {
                let effects = self.controller.prepare_continue();
                self.apply_and_sync(effects, window, cx);
            }
            PrimaryKind::FindConnect => {
                let effects = self.controller.find_confirm_connect();
                self.apply_and_sync(effects, window, cx);
            }
            PrimaryKind::ConfirmTrust => {
                let effects = self.controller.confirm_first_use_trust();
                self.apply_and_sync(effects, window, cx);
            }
            PrimaryKind::ReplaceKey => {
                let effects = self.controller.request_replace_host_key();
                self.apply_and_sync(effects, window, cx);
            }
            PrimaryKind::Authenticate => self.submit_credentials(window, cx),
            PrimaryKind::RetryProbe => {
                let effects = self.controller.connect_retry_probe();
                self.apply_and_sync(effects, window, cx);
            }
            PrimaryKind::ChangeAddress => {
                let effects = self.controller.connect_change_address();
                self.apply_and_sync(effects, window, cx);
            }
            PrimaryKind::ChecksContinue => {
                let effects = self.controller.checks_continue();
                self.apply_and_sync(effects, window, cx);
            }
            PrimaryKind::ReviewInstall => {
                let effects = self.controller.review_request_install();
                self.apply_and_sync(effects, window, cx);
            }
            PrimaryKind::ManualRestartDone => {
                self.controller.manual_restart_done();
                self.after_change(window, cx);
            }
            PrimaryKind::Reconnect => {
                let raw = self.password_input.read(cx).value().to_string();
                let password = if raw.is_empty() {
                    None
                } else {
                    Some(Zeroizing::new(raw))
                };
                let effects = self.controller.restart_reconnect(password);
                self.apply_and_sync(effects, window, cx);
            }
            PrimaryKind::ConfirmUserCheck => {
                self.troubleshooting = false;
                let effects = self.controller.restart_confirm_user_check();
                self.apply_and_sync(effects, window, cx);
            }
            PrimaryKind::InspectOutcome => {
                let effects = self.controller.inspect_outcome();
                self.apply_and_sync(effects, window, cx);
            }
            PrimaryKind::RecoveryFinish => {
                let effects = self.controller.restart_continue_recovery();
                self.apply_and_sync(effects, window, cx);
            }
            PrimaryKind::Close => cx.quit(),
            PrimaryKind::None => {}
        }
    }

    fn render_modal(
        &mut self,
        p: &Palette,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Option<AnyElement> {
        let dialog = self.controller.dialog.clone()?;
        match dialog {
            Dialog::About => Some(self.modal_about(p, window, cx)),
            Dialog::PreviewReport => Some(self.modal_report(p, window, cx)),
            Dialog::ConfirmInstall => Some(self.modal_confirm_install(p, window, cx)),
            Dialog::ConfirmCancel => Some(self.modal_confirm_cancel(p, window, cx)),
            Dialog::ReplaceHostKey { new_key } => {
                Some(self.modal_replace_host_key(p, new_key, window, cx))
            }
            Dialog::FinishingSafeStep => Some(self.modal_finishing(p, window, cx)),
            Dialog::Diagnostics => Some(self.modal_diagnostics(p, window, cx)),
            Dialog::Tour => Some(self.modal_tour(p, window, cx)),
            Dialog::RecoveryInstructions => Some(self.modal_recovery(p, window, cx)),
            Dialog::AuthHelp => Some(self.modal_auth_help(p, window, cx)),
        }
    }

    fn modal_shell(
        &self,
        p: &Palette,
        cx: &mut Context<Self>,
        width: f32,
        title: &str,
        body: impl IntoElement,
        footer: impl IntoElement,
    ) -> AnyElement {
        div()
            .id("modal-overlay")
            .absolute()
            .top_0()
            .left_0()
            .right_0()
            .bottom_0()
            .flex()
            .items_center()
            .justify_center()
            .p(px(20.))
            .bg(p.overlay)
            .role(Role::AlertDialog)
            .aria_label(title.to_string())
            .on_key_down(cx.listener(|this, event: &KeyDownEvent, window, cx| {
                if event.keystroke.key == "escape" {
                    if !matches!(this.controller.dialog, Some(Dialog::FinishingSafeStep)) {
                        window.prevent_default();
                        cx.stop_propagation();
                        this.controller.dismiss_dialog();
                        this.after_change(window, cx);
                    }
                } else if event.keystroke.key == "enter"
                    && !event.keystroke.modifiers.modified()
                    && !window.default_prevented()
                {
                    window.prevent_default();
                    cx.stop_propagation();
                }
            }))
            .child(
                div()
                    .flex()
                    .flex_col()
                    .gap_4()
                    .w(px(width))
                    .max_w_full()
                    .max_h_full()
                    .p(px(22.))
                    .rounded(px(14.))
                    .bg(p.bg_primary)
                    .border_1()
                    .border_color(p.border_primary)
                    .child(
                        div()
                            .id("modal-title")
                            .test_support()
                            .role(Role::Heading)
                            .aria_level(2)
                            .aria_label(title.to_string())
                            .text_size(px(17.))
                            .font_weight(FontWeight::SEMIBOLD)
                            .text_color(p.text_primary)
                            .child(title.to_string()),
                    )
                    .child(
                        div()
                            .id("modal-body-scroll")
                            .test_support()
                            .flex()
                            .flex_col()
                            .gap_3()
                            .overflow_y_scrollbar()
                            .max_h(px(360.))
                            .min_h_0()
                            .text_size(px(13.))
                            .line_height(px(19.))
                            .text_color(p.text_primary)
                            .child(body),
                    )
                    .child(
                        div()
                            .flex()
                            .flex_wrap()
                            .items_center()
                            .justify_end()
                            .gap_2()
                            .child(footer),
                    ),
            )
            .focus_trap("modal-overlay", &self.modal_focus)
            .test_support()
            .into_any_element()
    }

    fn modal_confirm_install(&mut self, p: &Palette, _window: &mut Window, cx: &mut Context<Self>) -> AnyElement {
        let mode = self.controller.review.mode;
        let label = match mode {
            InstallMode::Fresh => "Install Nactopus",
            InstallMode::Reinstall => "Reinstall Nactopus and keep my data",
        };
        let target = self
            .controller
            .target
            .as_ref()
            .map(|t| format!("{} · {} · {}", t.address, t.fingerprint, t.firmware))
            .unwrap_or_else(|| "the selected NAC".into());
        let title = match mode {
            InstallMode::Fresh => "Confirm fresh installation",
            InstallMode::Reinstall => "Confirm reinstall and keep my data",
        };
        let body = div()
            .flex()
            .flex_col()
            .gap_2()
            .child(body(p, format!("Target: {target}")))
            .child(body(p, match mode {
                InstallMode::Fresh => "This writes Nactopus to /opt/nactopus, installs system services and replaces the Applications page. It does not change firmware or restart automatically.".to_string(),
                InstallMode::Reinstall => "Nactopus code, services and generated pages are replaced. Your sources, keys, settings, packages and state are preserved. A verified encrypted backup is saved off the NAC first.".to_string(),
            }))
            .child(hint(p, "Enter activates only the focused button. Esc goes back."));
        let cancel = Button::new("confirm-install-cancel")
            .secondary()
            .track_focus(&self.dialog_initial_focus)
            .label("Go back")
            .on_click(cx.listener(|this, _, window, cx| {
                this.controller.dismiss_dialog();
                this.after_change(window, cx);
            }));
        let confirm = Button::new("confirm-install-ok")
            .primary()
            .label(label)
            .on_click(cx.listener(|this, _, window, cx| {
                let effects = this.controller.confirm_install_dialog();
                this.apply_and_sync(effects, window, cx);
            }));
        self.modal_shell(
            p,
            cx,
            540.,
            title,
            body,
            div().flex().gap_2().child(cancel).child(confirm),
        )
    }

    fn modal_confirm_cancel(&mut self, p: &Palette, _window: &mut Window, cx: &mut Context<Self>) -> AnyElement {
        let in_install = self.controller.step == Step::Install && self.controller.install.active;
        let body = div()
            .flex()
            .flex_col()
            .gap_2()
            .child(body(p, if in_install {
                "Cancel the installation before any target change? The lock and private staging are released and you can recheck."
            } else {
                "Cancel this wizard session? No target changes are requested by cancelling. Pinned host keys stay in the private store; a deferred-restart receipt stays resumable."
            }))
            .child(hint(p, "Enter activates only the focused button. Esc goes back."));
        let cancel = Button::new("cancel-dialog-no")
            .secondary()
            .track_focus(&self.dialog_initial_focus)
            .label("Keep going")
            .on_click(cx.listener(|this, _, window, cx| {
                this.controller.dismiss_dialog();
                this.after_change(window, cx);
            }));
        let confirm = Button::new("cancel-dialog-yes")
            .danger()
            .label(if in_install { "Cancel install" } else { "Cancel wizard" })
            .on_click(cx.listener(|this, _, window, cx| {
                let effects = this.controller.confirm_cancel_dialog();
                this.apply_and_sync(effects, window, cx);
            }));
        self.modal_shell(
            p,
            cx,
            500.,
            "Cancel Nactopus setup?",
            body,
            div().flex().gap_2().child(cancel).child(confirm),
        )
    }

    fn modal_replace_host_key(
        &mut self,
        p: &Palette,
        new_key: HostKey,
        _window: &mut Window,
        cx: &mut Context<Self>,
    ) -> AnyElement {
        let pinned = self
            .controller
            .connect
            .pinned_key
            .as_ref()
            .map(|k| k.fingerprint.clone())
            .unwrap_or_else(|| "unknown".into());
        let body = div()
            .flex()
            .flex_col()
            .gap_3()
            .child(notice_box(
                p,
                "replace-warning",
                Tone::Warning,
                "Host key changed",
                "A changed key can mean a different device or someone intercepting the connection. Do not replace it unless you independently checked the new fingerprint on the NAC itself.",
            ))
            .child(kv_row(p, "Pinned fingerprint", pinned))
            .child(kv_row(p, "Presented algorithm", new_key.algorithm.clone()))
            .child(kv_row(p, "Presented fingerprint", new_key.fingerprint.clone()))
            .child(hint(p, "Enter activates only the focused button. Esc goes back."));
        let cancel = Button::new("replace-key-cancel")
            .secondary()
            .track_focus(&self.dialog_initial_focus)
            .label("Keep pin and block")
            .on_click(cx.listener(|this, _, window, cx| {
                this.controller.dismiss_dialog();
                this.after_change(window, cx);
            }));
        let confirm = Button::new("replace-key-ok")
            .danger()
            .label("Replace pinned key")
            .on_click(cx.listener(|this, _, window, cx| {
                let effects = this.controller.confirm_replace_host_key();
                this.apply_and_sync(effects, window, cx);
            }));
        self.modal_shell(
            p,
            cx,
            540.,
            "Replace the pinned host key?",
            body,
            div().flex().gap_2().child(cancel).child(confirm),
        )
    }

    fn modal_finishing(&mut self, p: &Palette, _window: &mut Window, cx: &mut Context<Self>) -> AnyElement {
        let body = div()
            .flex()
            .flex_col()
            .gap_2()
            .child(notice_box(
                p,
                "finishing-safe",
                Tone::Warning,
                "Finishing a safe step",
                "The target is completing or unwinding its current change. Closing and cancellation are disabled so a mount or unit change cannot be interrupted. The installer will never resend install or reboot automatically.",
            ))
            .child(hint(p, "You can keep this window open; status will update when the target finishes."));
        let ok = Button::new("finishing-ok")
            .secondary()
            .track_focus(&self.dialog_initial_focus)
            .label("Wait")
            .on_click(cx.listener(|this, _, window, cx| {
                this.controller.dialog = None;
                this.after_change(window, cx);
            }));
        self.modal_shell(p, cx, 500., "Please wait", body, ok)
    }

    fn modal_diagnostics(&mut self, p: &Palette, _window: &mut Window, cx: &mut Context<Self>) -> AnyElement {
        let mut facts: Vec<AnyElement> = vec![];
        if let Some(diag) = &self.controller.diagnostics {
            let mut keys: Vec<_> = diag.facts.keys().cloned().collect();
            keys.sort();
            for key in keys {
                if let Some(value) = diag.facts.get(&key) {
                    facts.push(kv_row(p, key.clone(), value.clone()).into_any_element());
                }
            }
            if facts.is_empty() {
                facts.push(hint(p, "No safe facts were returned.").into_any_element());
            }
        } else if let Some(err) = &self.controller.diagnostics_error {
            facts.push(notice_box(p, "diag-error", Tone::Warning, "Diagnostics unavailable", err.message.clone()).into_any_element());
        } else {
            facts.push(hint(p, "Reading bounded read-only facts from the target…").into_any_element());
        }
        let body = div()
            .flex()
            .flex_col()
            .gap_2()
            .child(hint(p, "Read-only diagnostics modeled on deploy.py status, rescue-status and diag. Raw remote output, logs, addresses, keys and stock content are not shown or uploaded."))
            .children(facts);
        let refresh = Button::new("diag-refresh")
            .secondary()
            .label("Refresh")
            .on_click(cx.listener(|this, _, window, cx| {
                this.controller.diagnostics = None;
                let effects = this.controller.request_diagnostics();
                this.apply_and_sync(effects, window, cx);
            }));
        let close = Button::new("diag-close")
            .secondary()
            .track_focus(&self.dialog_initial_focus)
            .label("Close")
            .on_click(cx.listener(|this, _, window, cx| {
                this.controller.dismiss_dialog();
                this.after_change(window, cx);
            }));
        self.modal_shell(
            p,
            cx,
            620.,
            "Read-only diagnostics",
            body,
            div().flex().gap_2().child(refresh).child(close),
        )
    }

    fn modal_tour(&mut self, p: &Palette, _window: &mut Window, cx: &mut Context<Self>) -> AnyElement {
        let total = TOUR_STEPS.len();
        let index = self.controller.finish.tour_step.min(total.saturating_sub(1));
        let step = &TOUR_STEPS[index];
        let body = div()
            .flex()
            .flex_col()
            .gap_3()
            .child(
                div()
                    .text_size(px(12.))
                    .font_weight(FontWeight::MEDIUM)
                    .text_color(p.text_secondary)
                    .child(format!("Tour {} of {}", index + 1, total)),
            )
            .child(body(p, step.summary))
            .child(
                div()
                    .flex()
                    .flex_col()
                    .gap_2()
                    .children(step.details.iter().map(|detail| {
                        div()
                            .flex()
                            .gap_2()
                            .items_start()
                            .child(Icon::new(IconName::Check).xsmall().text_color(p.text_positive).mt(px(1.)))
                            .child(div().text_size(px(13.)).line_height(px(19.)).text_color(p.text_primary).child(*detail))
                    })),
            )
            .child(notice_box(
                p,
                "tour-no-changes",
                Tone::Info,
                "Informational tour",
                "This tour performs no package, source, configuration or target changes.",
            ));
        let back_btn = Button::new("tour-back")
            .secondary()
            .label("Back")
            .disabled(index == 0)
            .on_click(cx.listener(|this, _, window, cx| {
                this.controller.tour_prev();
                this.after_change(window, cx);
            }));
        let next_btn = if index + 1 < total {
            Button::new("tour-next")
                .primary()
                .label("Next")
                .on_click(cx.listener(|this, _, window, cx| {
                    this.controller.tour_next();
                    this.after_change(window, cx);
                }))
        } else {
            Button::new("tour-done")
                .primary()
                .label("Finish tour")
                .on_click(cx.listener(|this, _, window, cx| {
                    this.controller.dismiss_dialog();
                    this.after_change(window, cx);
                }))
        };
        let close = Button::new("tour-close")
            .ghost()
            .track_focus(&self.dialog_initial_focus)
            .label("Close")
            .on_click(cx.listener(|this, _, window, cx| {
                this.controller.dismiss_dialog();
                this.after_change(window, cx);
            }));
        self.modal_shell(
            p,
            cx,
            560.,
            step.title,
            body,
            div().flex().gap_2().child(close).child(back_btn).child(next_btn),
        )
    }

    fn modal_recovery(&mut self, p: &Palette, _window: &mut Window, cx: &mut Context<Self>) -> AnyElement {
        let info = self
            .controller
            .recovery
            .clone()
            .unwrap_or_else(crate::controller::default_recovery_info);
        let body = div()
            .flex()
            .flex_col()
            .gap_3()
            .child(body(p, info.summary.clone()))
            .child(
                div()
                    .flex()
                    .flex_col()
                    .gap_2()
                    .children(info.instructions.iter().enumerate().map(|(i, line)| {
                        div()
                            .flex()
                            .gap_2()
                            .items_start()
                            .child(
                                div()
                                    .flex_none()
                                    .size(px(20.))
                                    .rounded(px(6.))
                                    .bg(p.bg_neutral_subtle)
                                    .flex()
                                    .items_center()
                                    .justify_center()
                                    .text_size(px(11.5))
                                    .font_weight(FontWeight::SEMIBOLD)
                                    .child(format!("{}", i + 1)),
                            )
                            .child(div().text_size(px(12.5)).line_height(px(18.5)).text_color(p.text_primary).child(line.clone()))
                    })),
            )
            .when_some(info.rescue, |d, rescue| {
                let mut keys: Vec<_> = rescue.facts.keys().cloned().collect();
                keys.sort();
                d.child(
                    div()
                        .flex()
                        .flex_col()
                        .gap_1()
                        .p(px(10.))
                        .rounded(px(8.))
                        .bg(p.bg_secondary)
                        .children(keys.into_iter().filter_map(|k| {
                            rescue.facts.get(&k).map(|v| kv_row(p, k, v.clone()))
                        })),
                )
            });
        let close = Button::new("recovery-close")
            .secondary()
            .track_focus(&self.dialog_initial_focus)
            .label("Close")
            .on_click(cx.listener(|this, _, window, cx| {
                this.controller.dismiss_dialog();
                this.after_change(window, cx);
            }));
        let diag = Button::new("recovery-diagnostics")
            .secondary()
            .label("Open diagnostics")
            .on_click(cx.listener(|this, _, window, cx| {
                let effects = this.controller.request_diagnostics();
                this.apply_and_sync(effects, window, cx);
            }));
        self.modal_shell(
            p,
            cx,
            620.,
            "Reviewed recovery instructions",
            body,
            div().flex().gap_2().child(diag).child(close),
        )
    }

    fn modal_auth_help(&mut self, p: &Palette, _window: &mut Window, cx: &mut Context<Self>) -> AnyElement {
        let body = div()
            .flex()
            .flex_col()
            .gap_2()
            .child(body(p, "Park safely and keep the NAC powered. Connect this computer and the NAC to the same Wi-Fi network."))
            .child(body(p, "You need authorized root SSH access on your NAC. If you haven’t set that up yet, open the setup guide. The installer won’t create access or save your password."))
            .child(hint(p, "https://github.com/ludwig-v/open-my-nac#readme"));
        let close = Button::new("auth-help-close")
            .secondary()
            .track_focus(&self.dialog_initial_focus)
            .label("Close")
            .on_click(cx.listener(|this, _, window, cx| {
                this.controller.dismiss_dialog();
                this.after_change(window, cx);
            }));
        let open = Button::new("auth-help-open")
            .primary()
            .label("Open setup docs")
            .on_click(cx.listener(|_, _, _window, cx| {
                cx.open_url(OPEN_MY_NAC_URL);
            }));
        self.modal_shell(
            p,
            cx,
            540.,
            "Before you connect",
            body,
            div().flex().gap_2().child(close).child(open),
        )
    }

    // ------------------------------------------------------------------
    // Small helpers used by steps.rs
    // ------------------------------------------------------------------

    pub(crate) fn submit_credentials(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let mut auth = self.controller.connect.auth_choice.clone();
        if matches!(auth, Some(AuthChoice::KeyFile { .. })) {
            let path = self.key_path_input.read(cx).value().to_string();
            auth = Some(AuthChoice::KeyFile { path });
            if let Some(choice) = auth.clone() {
                self.controller.set_connect_auth_choice(choice);
            }
        }
        let raw_password = self.password_input.read(cx).value().to_string();
        let password = if matches!(auth, Some(AuthChoice::Agent { .. })) {
            None
        } else if !raw_password.is_empty() {
            Some(Zeroizing::new(raw_password))
        } else {
            None
        };
        let effects = self.controller.connect_authenticate(password);
        let password_input = self.password_input.clone();
        let _ = password_input.update(cx, |state, cx| state.set_value("", window, cx));
        self.apply_and_sync(effects, window, cx);
    }

    pub(crate) fn submit_backup(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let passphrase = Zeroizing::new(self.backup_passphrase_input.read(cx).value().to_string());
        let effects = self.controller.review_start_backup(passphrase);
        let input = self.backup_passphrase_input.clone();
        let _ = input.update(cx, |state, cx| state.set_value("", window, cx));
        self.apply_and_sync(effects, window, cx);
    }

    fn live_status(&self) -> String {
        if self.troubleshooting_active() {
            return "Troubleshooting: Nactopus didn’t open. No recovery action has been started.".into();
        }
        let c = &self.controller;
        match c.step {
            Step::Prepare => match c.release.status {
                ReleaseStatus::Pending | ReleaseStatus::Verifying => "Verifying local release".into(),
                ReleaseStatus::Verified => "Installer files verified. Find my NAC is available once readiness is confirmed.".into(),
                ReleaseStatus::Failed if self.controller.discovery_only() => "Installation is blocked. You can still find and check your NAC.".into(),
                ReleaseStatus::Failed => "Installation unavailable. Open Diagnostics for details.".into(),
            },
            Step::Find => match c.find.browse {
                BrowseStatus::Listening => "Looking for your NAC on Wi-Fi for up to 15 seconds.".into(),
                BrowseStatus::Candidates => format!("{} NAC(s) found. Select one.", c.find.candidates.len()),
                BrowseStatus::Empty => "No NAC found on Wi-Fi. You can enter its address manually.".into(),
                BrowseStatus::Failed => "Wi-Fi search is unavailable. Enter the NAC address manually.".into(),
                BrowseStatus::Idle => "Find your NAC".into(),
            },
            Step::Connect => self.screen_copy().0,
            Step::Check => {
                if c.checks.status == ChecksStatus::Running {
                    "Running read-only compatibility checks".into()
                } else if c.checks.expired {
                    "Checks expired. Recheck before continuing.".into()
                } else if c.checks_passed() {
                    "All mandatory checks passed. Review is available.".into()
                } else if c.checks.status == ChecksStatus::Ready {
                    format!("{} mandatory check(s) block Continue.", c.blocking_checks().len())
                } else {
                    "Compatibility checks".into()
                }
            }
            Step::Review => "Protect and review installation".into(),
            Step::Install => format!("Install: {}", c.install.phase.label()),
            Step::Restart | Step::Finish => self.screen_copy().0,
        }
    }

    fn primary_action(&self) -> (String, bool, PrimaryKind) {
        let c = &self.controller;
        match c.step {
            Step::Prepare => (
                "Find my NAC".into(),
                c.prepare_can_continue(),
                PrimaryKind::PrepareContinue,
            ),
            Step::Find => (
                "Connect".into(),
                c.find.selected.is_some(),
                PrimaryKind::FindConnect,
            ),
            Step::Connect => match c.connect.phase {
                ConnectPhase::FirstUseTrust => (
                    "Confirm fingerprint and continue".into(),
                    c.connect.trust_compared && c.connect.host_key.is_some(),
                    PrimaryKind::ConfirmTrust,
                ),
                ConnectPhase::HostKeyChanged => (
                    "Verify and replace saved key…".into(),
                    true,
                    PrimaryKind::ReplaceKey,
                ),
                ConnectPhase::AwaitingCredentials => {
                    let ready = match &c.connect.auth_choice {
                        Some(AuthChoice::Agent { identity }) => !identity.is_empty(),
                        Some(AuthChoice::KeyFile { path }) => !path.trim().is_empty(),
                        Some(AuthChoice::Password) => true,
                        None => false,
                    };
                    ("Connect".into(), ready, PrimaryKind::Authenticate)
                }
                ConnectPhase::Failed => (
                    "Try connection again".into(),
                    c.find.selected.is_some(),
                    PrimaryKind::RetryProbe,
                ),
                ConnectPhase::InsufficientPermissions => (
                    "Choose another connection".into(),
                    true,
                    PrimaryKind::ChangeAddress,
                ),
                ConnectPhase::ProbingIdentity => ("Connecting…".into(), false, PrimaryKind::None),
                ConnectPhase::Authenticating => ("Signing in…".into(), false, PrimaryKind::None),
                ConnectPhase::Connected => ("Connected".into(), false, PrimaryKind::None),
                ConnectPhase::Idle => ("Connect".into(), false, PrimaryKind::None),
            },
            Step::Check => (
                "Continue to review".into(),
                c.checks_passed(),
                PrimaryKind::ChecksContinue,
            ),
            Step::Review => {
                let label = match c.review.mode {
                    InstallMode::Fresh => "Install Nactopus",
                    InstallMode::Reinstall => "Reinstall Nactopus and keep my data",
                };
                (label.into(), c.review_can_install(), PrimaryKind::ReviewInstall)
            }
            Step::Install => (
                if c.install.active {
                    format!("{}…", c.install.phase.label())
                } else if c.install.outcome_unknown {
                    "Outcome unknown".into()
                } else {
                    "Install stopped".into()
                },
                false,
                PrimaryKind::None,
            ),
            Step::Restart => match c.restart.status {
                RestartStatus::AwaitRestart => (
                    "My NAC has restarted".into(),
                    true,
                    PrimaryKind::ManualRestartDone,
                ),
                RestartStatus::AwaitingReconnect => (
                    "Reconnect to the NAC".into(),
                    true,
                    PrimaryKind::Reconnect,
                ),
                RestartStatus::Reconnecting => ("Reconnecting…".into(), false, PrimaryKind::None),
                RestartStatus::AwaitingUserCheck => (
                    "I opened Nactopus on the NAC".into(),
                    true,
                    PrimaryKind::ConfirmUserCheck,
                ),
                RestartStatus::NeedsRecovery => (
                    "Continue to recovery report".into(),
                    true,
                    PrimaryKind::RecoveryFinish,
                ),
                RestartStatus::OutcomeUnknown => (
                    "Inspect NAC read-only".into(),
                    true,
                    PrimaryKind::InspectOutcome,
                ),
            },
            Step::Finish => ("Close".into(), true, PrimaryKind::Close),
        }
    }
}

#[derive(Clone, Copy)]
pub(crate) enum PrimaryKind {
    None,
    PrepareContinue,
    FindConnect,
    ConfirmTrust,
    ReplaceKey,
    Authenticate,
    RetryProbe,
    ChangeAddress,
    ChecksContinue,
    ReviewInstall,
    ManualRestartDone,
    Reconnect,
    ConfirmUserCheck,
    InspectOutcome,
    RecoveryFinish,
    Close,
}

impl Render for InstallerApp {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        self.sync_focus(window, cx);
        self.render_shell(window, cx)
    }
}

fn load_receipt() -> Option<Receipt> {
    let path = receipt_path();
    let data = fs::read(path).ok()?;
    let receipt: Receipt = serde_json::from_slice(&data).ok()?;
    if receipt.format_version != 1 {
        return None;
    }
    Some(receipt)
}

fn save_receipt(receipt: &Receipt) -> Result<(), String> {
    let path = receipt_path();
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    }
    let body = serde_json::to_vec_pretty(receipt).map_err(|e| e.to_string())?;
    let tmp = path.with_extension(format!("tmp{}", std::process::id()));
    {
        use std::io::Write;
        let mut options = fs::OpenOptions::new();
        options.create(true).truncate(true).write(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut file = options.open(&tmp).map_err(|e| e.to_string())?;
        file.write_all(&body).map_err(|e| e.to_string())?;
        file.sync_all().map_err(|e| e.to_string())?;
    }
    fs::rename(&tmp, &path).map_err(|e| e.to_string())?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(&path, fs::Permissions::from_mode(0o600));
    }
    Ok(())
}

#[cfg(target_os = "macos")]
gpui_kit::actions!(nactopus, [QuitInstaller]);

pub fn run_gui() {
    gpui_kit::application()
        .with_assets(crate::AppAssets)
        .run(|cx: &mut App| {
            gpui_kit::init(cx);
            cx.activate(true);
            let bounds = Bounds::centered(None, size(px(960.), px(556.)), cx);
            let options = WindowOptions {
                window_bounds: Some(WindowBounds::Windowed(bounds)),
                titlebar: Some(TitlebarOptions {
                    title: Some("Nactopus Installer".into()),
                    appears_transparent: cfg!(target_os = "macos"),
                    traffic_light_position: cfg!(target_os = "macos").then(|| point(px(16.), px(14.))),
                }),
                window_min_size: Some(size(px(680.), px(540.))),
                app_id: Some("design.nactopus.NactopusInstaller".into()),
                is_resizable: true,
                ..Default::default()
            };
            gpui_kit::open_window(options, cx, |window, cx| {
                let app = cx.new(|cx| InstallerApp::new(window, cx));
                app.update(cx, |app, cx| {
                    app.attach_window(window, cx);
                    #[cfg(debug_assertions)]
                    if let Ok(preview) = std::env::var("NACTOPUS_PREVIEW_STEP") {
                        match preview.as_str() {
                            "welcome" => {
                                app.welcome = true;
                            }
                            "prepare" => {
                                app.welcome = false;
                                app.controller.step = Step::Prepare;
                            }
                            "connect" => {
                                app.welcome = false;
                                app.controller.step = Step::Connect;
                                app.controller.connect.endpoint = Some(crate::endpoint::Endpoint {
                                    host: "192.168.1.42".into(),
                                    port: 22,
                                });
                                app.controller.connect.phase = ConnectPhase::FirstUseTrust;
                                app.controller.connect.host_key = Some(crate::model::HostKey {
                                    algorithm: "ssh-ed25519".into(),
                                    fingerprint: "SHA256:example-preview-fingerprint-not-a-real-key".into(),
                                    public_key: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExamplePreviewKey".into(),
                                });
                                app.controller.target = Some(crate::controller::TargetStrip {
                                    address: "192.168.1.42:22".into(),
                                    fingerprint: "SHA256:example-preview-fingerprint".into(),
                                    algorithm: "ssh-ed25519".into(),
                                    firmware: TARGET_FIRMWARE.into(),
                                    version: APP_VERSION.into(),
                                    mode: Some(InstallMode::Fresh),
                                });
                            }
                            "finish" => {
                                app.welcome = false;
                                app.controller.step = Step::Finish;
                                app.controller.finish.outcome = Some(FinalOutcome::Verified);
                                app.controller.target = Some(crate::controller::TargetStrip {
                                    address: "192.168.1.42:22".into(),
                                    fingerprint: "SHA256:example-preview-fingerprint".into(),
                                    algorithm: "ssh-ed25519".into(),
                                    firmware: TARGET_FIRMWARE.into(),
                                    version: APP_VERSION.into(),
                                    mode: Some(InstallMode::Fresh),
                                });
                            }
                            _ => {}
                        }
                        cx.notify();
                    }
                });
                #[cfg(target_os = "macos")]
                {
                    let installer = app.downgrade();
                    cx.bind_keys([KeyBinding::new("cmd-q", QuitInstaller, None)]);
                    cx.on_action(move |_: &QuitInstaller, cx| {
                        let allow = installer.update(cx, |app, cx| {
                            // A quit request also closes informational dialogs.
                            if !app.controller.install.active {
                                app.controller.dismiss_dialog();
                            }
                            let decision = app.controller.close_requested();
                            cx.notify();
                            decision == CloseDecision::Allow
                        }).unwrap_or(true);
                        if allow { cx.quit(); }
                    });
                    cx.set_menus([Menu::new("Nactopus Installer").items([
                        MenuItem::action("Quit Nactopus Installer", QuitInstaller),
                    ])]);
                }
                app
            })
            .detach_and_log_err(cx);
        });
}
