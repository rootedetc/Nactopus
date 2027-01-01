//! Headless render smoke tests for the GPUI wizard. They do not open a real
//! window or dispatch worker commands. The native app checks the local release
//! when the window is attached.

extern crate gpui_kit as gpui;

use gpui_kit::base::Root;
use gpui_kit::test::{TestQueryExt as _, TestWindowExt as _};
use gpui_kit::{AppContext, Entity, Role, TestAppContext, WindowHandle, px, size};
use nactopus_installer::controller::{
    Dialog, ReleaseStatus, RestartStatus, TargetStrip,
};
use nactopus_installer::endpoint::Endpoint;
use nactopus_installer::model::*;
use nactopus_installer::ui::InstallerApp;

fn open_app(
    cx: &mut TestAppContext,
) -> (WindowHandle<Root>, Entity<InstallerApp>) {
    open_sized(cx, 900., 620.)
}

fn open_sized(cx: &mut TestAppContext, width: f32, height: f32)
    -> (WindowHandle<Root>, Entity<InstallerApp>) {
    cx.update(gpui_kit::init);
    let mut view_slot: Option<Entity<InstallerApp>> = None;
    let view_slot_ref = &mut view_slot;
    let window = cx.open_window(size(px(width), px(height)), |window, cx| {
        let view = cx.new(|cx| InstallerApp::new(window, cx));
        // Render fixtures without starting local verification or interface enumeration.
        *view_slot_ref = Some(view.clone());
        Root::new(view, window, cx)
    });
    (window, view_slot.unwrap())
}

fn start_wizard(window: &mut gpui_kit::Window, cx: &mut gpui_kit::App) {
    window.render_frame(cx);
    window.click("welcome-action", cx);
    window.render_frame(cx);
}

fn candidate(host: &str) -> Candidate {
    Candidate {
        endpoint: Endpoint {
            host: host.into(),
            port: 22,
        },
        interface: "en0".into(),
        advertised_name: format!("nac-{host}"),
        last_seen_ms: 0,
        source: "fixture".into(),
    }
}

fn target_strip() -> TargetStrip {
    TargetStrip {
        address: "192.168.1.42:22".into(),
        fingerprint: "SHA256:fixture-fingerprint".into(),
        algorithm: "ssh-ed25519".into(),
        firmware: TARGET_FIRMWARE.into(),
        version: APP_VERSION.into(),
        mode: Some(InstallMode::Fresh),
    }
}

#[gpui_kit::test]
fn renders_every_step_and_about_without_panicking(cx: &mut TestAppContext) {
    let (window, view) = open_app(cx);
    cx.update_window(window.into(), |_, window, cx| {
        window.render_frame(cx);
        assert!(window.try_find("welcome-action").is_some());
        assert!(window.try_find("access-help").is_some());
        assert!(window.try_find("footer-primary").is_none());
        window.click("appearance-toggle", cx);
        window.render_frame(cx);
        assert!(window.try_find("contrast-toggle").is_some());
        assert!(window.try_find("footer-cancel").is_some());
        window.click("welcome-action", cx);
        window.render_frame(cx);
        assert!(window.try_find("footer-cancel").is_some());
    })
    .unwrap();

    for step in Step::ALL {
        view.update(cx, |app, cx| {
            app.controller.step = step;
            cx.notify();
        });
        cx.update_window(window.into(), |_, window, cx| {
            window.render_frame(cx);
            assert!(
                window.try_find("footer-primary").is_some(),
                "footer primary missing on {step:?}"
            );
            let heading = window.find("step-heading");
            assert_eq!(heading.role(), Some(Role::Heading), "heading role on {step:?}");
            assert!(heading.label().is_some(), "heading name missing on {step:?}");
        })
        .unwrap();
    }

    // Dialogs use custom modal overlays with no default confirmation.
    view.update(cx, |app, cx| {
        app.controller.step = Step::Review;
        app.controller.dialog = Some(Dialog::ConfirmInstall);
        cx.notify();
    });
    cx.update_window(window.into(), |_, window, cx| {
        window.render_frame(cx);
        assert!(window.try_find("confirm-install-ok").is_some());
        assert!(window.try_find("confirm-install-cancel").is_some());
    })
    .unwrap();

    view.update(cx, |app, cx| {
        app.controller.dialog = Some(Dialog::About);
        cx.notify();
    });
    cx.update_window(window.into(), |_, window, cx| {
        window.render_frame(cx);
        assert!(window.try_find("about-close").is_some());
        assert!(window.find_all_by_role(Role::Heading).iter().any(|heading| {
            heading.label() == Some("About Nactopus")
        }));
        assert_eq!(window.find("about-close").focused(), Some(true));
    })
    .unwrap();
}

#[gpui_kit::test]
fn release_blocked_prepare_preserves_guards_and_shows_guidance(cx: &mut TestAppContext) {
    let (window, view) = open_app(cx);
    view.update(cx, |app, cx| {
        app.controller.release.status = ReleaseStatus::Failed;
        app.controller.prepare.ack_parked = true;
        app.controller.prepare.ack_power = true;
        app.controller.prepare.ack_permission = true;
        cx.notify();
    });
    cx.update_window(window.into(), |_, window, cx| {
        window.render_frame(cx);
        window.click("welcome-action", cx);
        window.render_frame(cx);
        assert!(window.try_find("footer-primary").is_none());
        assert!(window.try_find("release-retry").is_some());
        assert!(window.try_find("release-status").is_some());
        assert!(window.try_find("access-requirements").is_some());
        for id in ["ack-parked", "ack-power", "ack-permission"] {
            assert!(window.try_find(id).is_some(), "missing {id}");
        }
        assert_ne!(window.find("release-retry").disabled(), Some(true));
        window.click("welcome-back", cx);
        window.render_frame(cx);
        assert!(window.try_find("welcome-action").is_some());
    })
    .unwrap();
}

#[gpui_kit::test]
fn navigation_stays_inside_the_window(cx: &mut TestAppContext) {
    for (width, height) in [(680., 540.), (900., 620.), (1040., 760.)] {
        let (window, view) = open_sized(cx, width, height);
        cx.update_window(window.into(), |_, window, cx| {
            window.render_frame(cx);
            let action = window.find("welcome-action").bounds();
            assert!(action.bottom() < px(height) && action.right() < px(width));
            window.click("welcome-action", cx);
        }).unwrap();
        for step in Step::ALL {
            view.update(cx, |app, cx| {
                app.controller.step = step;
                cx.notify();
            });
            cx.update_window(window.into(), |_, window, cx| {
                window.render_frame(cx);
                for id in ["footer-primary", "footer-cancel", "about-button"] {
                    let bounds = window.find(id).bounds();
                    assert!(bounds.size.width > px(0.) && bounds.size.height > px(0.));
                    assert!(bounds.left() >= px(0.) && bounds.right() <= px(width)
                        && bounds.top() >= px(0.) && bounds.bottom() <= px(height),
                        "{step:?} {id} outside {width} x {height}: {bounds:?}");
                }
            }).unwrap();
        }
    }
}

#[gpui_kit::test]
fn readiness_fits_compact_window_and_requires_verification(cx: &mut TestAppContext) {
    let (window, view) = open_sized(cx, 680., 540.);
    view.update(cx, |app, cx| {
        app.controller.release.status = ReleaseStatus::Verified;
        cx.notify();
    });
    cx.update_window(window.into(), |_, window, cx| {
        window.render_frame(cx);
        window.click("welcome-action", cx);
        window.render_frame(cx);
        let primary = window.find("footer-primary");
        let top = primary.bounds().top();
        assert_eq!(primary.disabled(), Some(true));
        assert!(window.try_find("access-help").is_none());
        for id in ["ack-parked", "ack-power", "ack-permission"] {
            assert!(window.find(id).bounds().bottom() < top, "{id} below the fold");
        }
        assert!(window.try_find("package-details").is_none());
        window.render_frame(cx);
        assert_eq!(window.find("footer-primary").disabled(), Some(true));
    }).unwrap();
}

#[gpui_kit::test]
fn missing_stock_digest_allows_discovery_without_package_panel(cx: &mut TestAppContext) {
    let (window, view) = open_app(cx);
    view.update(cx, |app, cx| {
        app.controller.release.status = ReleaseStatus::Failed;
        app.controller.release.error = Some(WorkerError::new(
            "release_stock_digest_unconfigured", "Missing digest", RetryClass::Permanent,
        ));
        cx.notify();
    });
    cx.update_window(window.into(), |_, window, cx| {
        window.render_frame(cx);
        window.click("welcome-action", cx);
        window.render_frame(cx);
        assert!(window.try_find("release-retry").is_none());
        assert!(window.try_find("package-details").is_none());
        for id in ["ack-parked", "ack-power", "ack-permission"] {
            window.click(id, cx);
            window.render_frame(cx);
        }
        assert_ne!(window.find("footer-primary").disabled(), Some(true));
        window.click("footer-primary", cx);
        window.render_frame(cx);
        assert!(window.try_find("browse-services").is_some());
    }).unwrap();
}

#[gpui_kit::test]
fn prepare_copy_headings_and_access_dialog_are_accessible(cx: &mut TestAppContext) {
    let (window, view) = open_app(cx);
    cx.update_window(window.into(), |_, window, cx| {
        start_wizard(window, cx);
        let heading = window.find("step-heading");
        assert_eq!(heading.role(), Some(Role::Heading));
        assert_eq!(heading.label(), Some("Prepare your NAC"));
        assert_eq!(heading.focused(), Some(true));
        assert!(window.try_find("release-status").is_some());
        assert!(window.try_find("access-requirements").is_some());

        window.click("prepare-help-toggle", cx);
        window.render_frame(cx);
        assert!(window.find_all_by_role(Role::Heading).iter().any(|heading| {
            heading.label() == Some("What do I need?")
        }));

        window.click("access-requirements", cx);
        window.render_frame(cx);
        assert!(window.find_all_by_role(Role::Heading).iter().any(|heading| {
            heading.label() == Some("Before you connect")
        }));
        assert_eq!(window.find_all_by_role(Role::AlertDialog).len(), 1);
        assert_eq!(window.find("auth-help-close").focused(), Some(true));
        window.press("escape", cx);
        assert_eq!(window.find("step-heading").focused(), Some(true));
    })
    .unwrap();
    view.read_with(cx, |app, _| assert_eq!(app.controller.dialog, None));
}

#[gpui_kit::test]
fn step_changes_move_focus_to_the_new_heading(cx: &mut TestAppContext) {
    let (window, view) = open_app(cx);
    cx.update_window(window.into(), |_, window, cx| start_wizard(window, cx))
        .unwrap();
    view.update(cx, |app, cx| {
        app.controller.step = Step::Find;
        cx.notify();
    });
    cx.update_window(window.into(), |_, window, cx| {
        window.render_frame(cx);
        let heading = window.find("step-heading");
        assert_eq!(heading.label(), Some("Find your NAC"));
        assert_eq!(heading.focused(), Some(true));
    })
    .unwrap();
}

#[gpui_kit::test]
fn confirm_dialog_traps_focus_and_restores_it_on_escape(cx: &mut TestAppContext) {
    let (window, view) = open_app(cx);
    cx.update_window(window.into(), |_, window, cx| start_wizard(window, cx))
        .unwrap();
    view.update(cx, |app, cx| {
        app.controller.step = Step::Review;
        cx.notify();
    });
    cx.update_window(window.into(), |_, window, cx| {
        window.render_frame(cx);
        assert_eq!(window.find("step-heading").focused(), Some(true));
    })
    .unwrap();

    view.update(cx, |app, cx| {
        app.controller.dialog = Some(Dialog::ConfirmInstall);
        cx.notify();
    });
    cx.update_window(window.into(), |_, window, cx| {
        window.render_frame(cx);
        assert_eq!(window.find("confirm-install-cancel").focused(), Some(true));
        window.press("tab", cx);
        assert_eq!(window.find("confirm-install-ok").focused(), Some(true));
        window.press("tab", cx);
        assert_eq!(window.find("confirm-install-cancel").focused(), Some(true));
        window.press("escape", cx);
        assert_eq!(window.find("step-heading").focused(), Some(true));
    })
    .unwrap();
    view.read_with(cx, |app, _| {
        assert_eq!(app.controller.dialog, None);
        assert!(!app.controller.install.active);
    });
}

#[gpui_kit::test]
fn enter_on_the_safe_dialog_button_never_confirms_install(cx: &mut TestAppContext) {
    let (window, view) = open_app(cx);
    cx.update_window(window.into(), |_, window, cx| start_wizard(window, cx))
        .unwrap();
    view.update(cx, |app, cx| {
        app.controller.step = Step::Review;
        app.controller.dialog = Some(Dialog::ConfirmInstall);
        cx.notify();
    });
    cx.update_window(window.into(), |_, window, cx| {
        window.render_frame(cx);
        assert_eq!(window.find("confirm-install-cancel").focused(), Some(true));
        window.press("enter", cx);
    })
    .unwrap();
    view.read_with(cx, |app, _| {
        assert_eq!(app.controller.dialog, None);
        assert!(!app.controller.install.active);
        assert_eq!(app.controller.step, Step::Review);
    });
}

#[gpui_kit::test]
fn candidate_radio_group_uses_arrows_and_one_tab_stop(cx: &mut TestAppContext) {
    let (window, view) = open_app(cx);
    cx.update_window(window.into(), |_, window, cx| start_wizard(window, cx))
        .unwrap();
    view.update(cx, |app, cx| {
        app.controller.step = Step::Find;
        app.controller.find.candidates = vec![
            candidate("192.168.1.42"),
            candidate("192.168.1.43"),
        ];
        app.controller.find.selected = Some(app.controller.find.candidates[0].endpoint.clone());
        cx.notify();
    });
    cx.update_window(window.into(), |_, window, cx| {
        window.render_frame(cx);
        assert_eq!(window.find_all_by_role(Role::RadioButton).len(), 2);
        window.press("tab", cx);
        window.press("tab", cx);
        assert_eq!(window.find(("candidate-row", 0u64)).focused(), Some(true));
        window.press("down", cx);
        assert_eq!(window.find(("candidate-row", 1u64)).focused(), Some(true));
        window.press("tab", cx);
        assert_ne!(window.find(("candidate-row", 0u64)).focused(), Some(true));
        assert_ne!(window.find(("candidate-row", 1u64)).focused(), Some(true));
        window.press("shift-tab", cx);
        assert_eq!(window.find(("candidate-row", 1u64)).focused(), Some(true));
        assert_ne!(window.find(("candidate-row", 0u64)).focused(), Some(true));
    })
    .unwrap();
    view.read_with(cx, |app, _| {
        assert_eq!(
            app.controller.find.selected.as_ref().map(|endpoint| endpoint.host.as_str()),
            Some("192.168.1.43")
        );
    });
}

#[gpui_kit::test]
fn review_placement_radio_group_uses_arrow_keys(cx: &mut TestAppContext) {
    let (window, view) = open_app(cx);
    cx.update_window(window.into(), |_, window, cx| start_wizard(window, cx))
        .unwrap();
    view.update(cx, |app, cx| {
        app.controller.step = Step::Review;
        app.controller.review.tile = TilePlacement::Tab;
        cx.notify();
    });
    cx.update_window(window.into(), |_, window, cx| {
        window.render_frame(cx);
        window.press("tab", cx);
        assert_eq!(window.find("tile-tab").focused(), Some(true));
        window.press("right", cx);
    })
    .unwrap();
    view.read_with(cx, |app, _| {
        assert_eq!(app.controller.review.tile, TilePlacement::Connectivity);
    });
}

#[gpui_kit::test]
fn enter_activates_only_an_enabled_primary(cx: &mut TestAppContext) {
    let (window, view) = open_app(cx);
    cx.update_window(window.into(), |_, window, cx| start_wizard(window, cx))
        .unwrap();
    view.update(cx, |app, cx| {
        app.controller.step = Step::Restart;
        app.controller.restart.status = RestartStatus::AwaitRestart;
        cx.notify();
    });
    cx.update_window(window.into(), |_, window, cx| {
        window.render_frame(cx);
        assert_eq!(window.find("step-heading").focused(), Some(true));
        window.press("enter", cx);
    })
    .unwrap();
    view.read_with(cx, |app, _| {
        assert_eq!(app.controller.restart.status, RestartStatus::AwaitingReconnect);
    });

    view.update(cx, |app, cx| {
        app.controller.restart.status = RestartStatus::Reconnecting;
        cx.notify();
    });
    cx.update_window(window.into(), |_, window, cx| {
        window.render_frame(cx);
        assert_eq!(window.find("footer-primary").disabled(), Some(true));
        window.press("enter", cx);
    })
    .unwrap();
    view.read_with(cx, |app, _| {
        assert_eq!(app.controller.restart.status, RestartStatus::Reconnecting);
    });
}

#[gpui_kit::test]
fn compact_layout_uses_header_and_persistent_target_strip(cx: &mut TestAppContext) {
    for width in [680., 900.] {
        let (window, view) = open_sized(cx, width, 540.);
        cx.update_window(window.into(), |_, window, cx| start_wizard(window, cx))
            .unwrap();
        view.update(cx, |app, cx| {
            app.controller.target = Some(target_strip());
            cx.notify();
        });
        cx.update_window(window.into(), |_, window, cx| {
            window.render_frame(cx);
            assert!(window.try_find("target-strip").is_some());
            if width < 860. {
                assert!(window.try_find("compact-step-header").is_some());
                assert!(window.try_find("step-rail").is_none());
            } else {
                assert!(window.try_find("compact-step-header").is_none());
                assert!(window.try_find("step-rail").is_some());
            }
            for id in ["target-strip", "footer-primary", "footer-cancel", "about-button"] {
                let bounds = window.find(id).bounds();
                assert!(bounds.left() >= px(0.) && bounds.right() <= px(width));
                assert!(bounds.top() >= px(0.) && bounds.bottom() <= px(540.));
            }
        })
        .unwrap();
    }
}

#[gpui_kit::test]
fn restart_troubleshooting_is_ui_local_and_does_not_enter_recovery(cx: &mut TestAppContext) {
    let (window, view) = open_app(cx);
    cx.update_window(window.into(), |_, window, cx| start_wizard(window, cx))
        .unwrap();
    view.update(cx, |app, cx| {
        app.controller.step = Step::Restart;
        app.controller.restart.status = RestartStatus::AwaitingUserCheck;
        cx.notify();
    });
    cx.update_window(window.into(), |_, window, cx| {
        window.render_frame(cx);
        window.click("user-check-not-open", cx);
        window.render_frame(cx);
        assert!(window.try_find("trouble-steps").is_some());
        assert!(window.try_find("trouble-run-diagnostics").is_some());
        assert!(window.try_find("trouble-save-report").is_some());
        assert!(window.try_find("trouble-opened-after-all").is_some());
        assert!(window.try_find("open-recovery").is_none());
        assert_eq!(
            window.find("step-heading").label(),
            Some("Nactopus didn’t open — let’s check a few things")
        );
    })
    .unwrap();
    view.read_with(cx, |app, _| {
        assert_eq!(app.controller.step, Step::Restart);
        assert_eq!(app.controller.restart.status, RestartStatus::AwaitingUserCheck);
        assert_eq!(app.controller.finish.outcome, None);
    });
}

#[gpui_kit::test]
fn finish_troubleshooting_returns_without_changing_the_outcome(cx: &mut TestAppContext) {
    let (window, view) = open_app(cx);
    cx.update_window(window.into(), |_, window, cx| start_wizard(window, cx))
        .unwrap();
    view.update(cx, |app, cx| {
        app.controller.step = Step::Finish;
        app.controller.restart.status = RestartStatus::AwaitingUserCheck;
        app.controller.finish.outcome = Some(FinalOutcome::PendingUserCheck);
        cx.notify();
    });
    cx.update_window(window.into(), |_, window, cx| {
        window.render_frame(cx);
        window.click("finish-not-open", cx);
        window.render_frame(cx);
        assert!(window.try_find("trouble-back").is_some());
        assert!(window.try_find("trouble-opened-after-all").is_none());
        window.click("trouble-back", cx);
        window.render_frame(cx);
        assert!(window.try_find("finish-not-open").is_some());
    })
    .unwrap();
    view.read_with(cx, |app, _| {
        assert_eq!(app.controller.step, Step::Finish);
        assert_eq!(
            app.controller.finish.outcome,
            Some(FinalOutcome::PendingUserCheck)
        );
    });
}

#[gpui_kit::test]
fn enter_inside_a_field_does_not_activate_the_primary(cx: &mut TestAppContext) {
    let (window, view) = open_app(cx);
    cx.update_window(window.into(), |_, window, cx| start_wizard(window, cx))
        .unwrap();
    view.update(cx, |app, cx| {
        app.controller.step = Step::Restart;
        app.controller.restart.status = RestartStatus::AwaitingReconnect;
        app.controller.connect.auth_choice = Some(AuthChoice::Password);
        cx.notify();
    });
    cx.update_window(window.into(), |_, window, cx| {
        window.render_frame(cx);
        window.click("reconnect-password-input", cx);
        window.press("enter", cx);
    })
    .unwrap();
    view.read_with(cx, |app, _| {
        assert_eq!(app.controller.restart.status, RestartStatus::AwaitingReconnect);
        assert_eq!(app.controller.restart.recredential_error, None);
    });
}
