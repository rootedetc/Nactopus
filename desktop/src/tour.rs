//! First-use guidance. The tour is informational only: it performs no package,
//! source, configuration or target changes.

pub const OFFICIAL_FEED_NOTE: &str =
    "Official catalog: https://raw.githubusercontent.com/rootedetc/nactopus-demo-source/main/index.json";

pub struct TourStep {
    pub title: &'static str,
    pub summary: &'static str,
    pub details: &'static [&'static str],
}

pub const TOUR_STEPS: &[TourStep] = &[
    TourStep {
        title: "Open Store and refresh",
        summary: "On the NAC, open Applications and launch Nactopus. Open Store and refresh the catalog to check your sources.",
        details: &[
            "The official catalog address supplied with Nactopus is:",
            OFFICIAL_FEED_NOTE,
            "If the catalog cannot be reached, installed apps keep working offline. Information from the last successful check is marked as out of date.",
            "This tour makes no package, source or configuration changes.",
        ],
    },
    TourStep {
        title: "Check a source before you trust it",
        summary: "Before adding a source, check its web address, publisher, package count, key fingerprint and signature status.",
        details: &[
            "Use only sources whose signature verifies and whose key fingerprint you confirmed independently with the publisher.",
            "A test catalog, a verified label or the word official is not proof of a signature.",
            "Unsigned sources, or sources with no pinned key, stay clearly marked as browse-only.",
            "Nactopus saves a key only after your approval. If the key changes, it stops and asks you to check the new fingerprint.",
        ],
    },
    TourStep {
        title: "Review what will be installed",
        summary: "Choose an app and review the other apps it needs, their versions and why each one will change.",
        details: &[
            "Nactopus plans required apps together. It will not silently downgrade an app or leave a required app out.",
            "The plan names prerequisites, apps that depend on them and any restart needed.",
            "Review and approve the plan before anything changes. Approval expires after five minutes; if the plan changes, review it again.",
            "This tour does not open or approve a real plan.",
        ],
    },
    TourStep {
        title: "Set up and open apps",
        summary: "After a verified install, set up the app in My Apps. Then open it from My Apps or the tile you chose.",
        details: &[
            "Use Back inside an app to return to the car’s normal screen without restarting it.",
            "My Apps shows only enabled apps that match this NAC and pass local checks.",
            "Apps contain code that runs on your NAC. Install only apps from publishers you trust.",
            "Settings are shown as a read-only copy. Nactopus asks before resetting settings that were removed or no longer match.",
        ],
    },
    TourStep {
        title: "Offline use, updates and restarts",
        summary: "Nactopus keeps working offline from its verified cache and tells you about updates when it starts.",
        details: &[
            "You choose whether to install updates. Skip for Now closes the prompt without installing.",
            "Update All uses one approved plan and leaves out manager releases that require a full reinstall.",
            "An app that needs a restart shows a persistent notice until the NAC restarts.",
            "Manager releases that change pages, keys or system files require a full reinstall, not an in-place update.",
        ],
    },
    TourStep {
        title: "Remove Nactopus or recover",
        summary: "Keep rescue independent and back up anything you need before removing Nactopus.",
        details: &[
            "Uninstall removes the entire Nactopus folder and its temporary and running state: /opt/nactopus, /tmp/nactopus and /run/nactopus. This includes apps, sources, settings and data.",
            "Rescue turns off custom pages after two failed starts and app activation after three. Confirm a healthy start only after checking the NAC.",
            "The desktop installer’s encrypted backup covers Nactopus data. Restoring it requires a compatible reviewed procedure and your explicit selection.",
            "No logs, backups or sign-in details are uploaded automatically.",
        ],
    },
];

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tour_covers_required_guidance_without_changing_packages() {
        assert_eq!(TOUR_STEPS.len(), 6);
        let text: String = TOUR_STEPS
            .iter()
            .flat_map(|step| {
                std::iter::once(step.summary).chain(step.details.iter().copied())
            })
            .collect::<Vec<_>>()
            .join("\n");
        assert!(text.contains("raw.githubusercontent.com/rootedetc/nactopus-demo-source"));
        assert!(text.contains("key fingerprint you confirmed independently"));
        assert!(text.contains("entire Nactopus folder"));
        assert!(text.contains("makes no package") || text.contains("does not"));
        assert!(text.contains("My Apps"));
        assert!(text.contains("offline"));
        for jargon in ["lockstep", "stale_plan", "QML", "canonical URL", "entrypoints", "daemon"] {
            assert!(!text.contains(jargon), "tour still contains jargon: {jargon}");
        }
    }
}
