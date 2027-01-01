#!/usr/bin/env python3
"""Static fixture tests for the Windows packaging scripts.

These tests parse nactopus-installer.iss and package_windows.ps1 as text and
validate structure, security posture and cross-file layout consistency. They
run on any host (no Windows, Inno Setup or PowerShell required) and do not
emulate a target OS. Native setup.exe build and install tests require a
Windows runner; see .github/workflows/desktop.yml.
"""

import re
import unittest
from pathlib import Path

WINDOWS_DIR = Path(__file__).resolve().parents[1]
REPO_ROOT = Path(__file__).resolve().parents[4]
ISS_PATH = WINDOWS_DIR / "nactopus-installer.iss"
PS1_PATH = WINDOWS_DIR / "package_windows.ps1"
HELPER_PROCESS_RS = REPO_ROOT / "desktop" / "src" / "helper_process.rs"


def read(path: Path) -> str:
    return path.read_text(encoding="utf-8")


def iss_section(text: str, name: str) -> str:
    """Extract the body of an Inno Setup [Section]."""
    match = re.search(
        rf"^\[{re.escape(name)}\]\s*$(.*?)(?=^\[|\Z)",
        text,
        re.MULTILINE | re.DOTALL,
    )
    return match.group(1) if match else ""


class IssStructureTests(unittest.TestCase):
    """Validate the Inno Setup script structure and security posture."""

    @classmethod
    def setUpClass(cls):
        cls.text = read(ISS_PATH)

    def test_required_sections_present(self):
        for section in ("Setup", "Files", "Icons", "Tasks", "Run", "UninstallDelete"):
            with self.subTest(section=section):
                self.assertIn(f"[{section}]", self.text)

    def test_per_user_install_no_admin_required(self):
        setup = iss_section(self.text, "Setup")
        self.assertIn("PrivilegesRequired=lowest", setup)
        # Admin override must be an explicit user dialog choice, not silent.
        self.assertIn("PrivilegesRequiredOverridesAllowed=dialog", setup)

    def test_x64_architecture_restriction(self):
        setup = iss_section(self.text, "Setup")
        self.assertIn("ArchitecturesAllowed=x64compatible", setup)
        self.assertIn("ArchitecturesInstallIn64BitMode=x64compatible", setup)

    def test_per_user_install_directory(self):
        setup = iss_section(self.text, "Setup")
        self.assertIn("DefaultDirName={localappdata}\\Programs\\Nactopus Installer", setup)

    def test_stable_app_id_for_upgrades(self):
        setup = iss_section(self.text, "Setup")
        self.assertIn("AppId=design.nactopus.NactopusInstaller", setup)

    def test_output_name_includes_version_and_platform(self):
        self.assertIn("Nactopus-Installer-", self.text)
        self.assertIn("Windows-x64-setup", self.text)

    def test_version_info_present(self):
        setup = iss_section(self.text, "Setup")
        self.assertIn("VersionInfoVersion=", setup)
        self.assertIn("VersionInfoProductName=", setup)
        self.assertIn("VersionInfoCompany=", setup)

    def test_no_unsupported_architectures_allowed(self):
        setup = iss_section(self.text, "Setup")
        # Must not silently allow ARM64 native, IA-32 or ARM32 installs.
        self.assertNotIn("ArchitecturesAllowed=arm64", setup)
        self.assertNotIn("ArchitecturesAllowed=x86", setup)
        self.assertNotIn("ArchitecturesAllowed=ia64", setup)

    def test_uninstall_removes_app_directory(self):
        section = iss_section(self.text, "UninstallDelete")
        self.assertIn('Type: filesandordirs; Name: "{app}"', section)

    def test_postinstall_launch_is_optional(self):
        section = iss_section(self.text, "Run")
        self.assertIn("skipifsilent", section)
        self.assertIn("nowait", section)
        self.assertIn("postinstall", section)

    def test_desktop_shortcut_is_opt_in(self):
        section = iss_section(self.text, "Tasks")
        self.assertIn("Flags: unchecked", section)


class IssFilesLayoutTests(unittest.TestCase):
    """Validate the [Files] layout matches what the Rust app expects."""

    @classmethod
    def setUpClass(cls):
        cls.iss_text = read(ISS_PATH)
        cls.rs_text = read(HELPER_PROCESS_RS)

    def test_installs_main_executable_at_app_root(self):
        files = iss_section(self.iss_text, "Files")
        self.assertIn(
            'Source: "{#SourceDir}\\nactopus-installer.exe"; DestDir: "{app}"',
            files,
        )

    def test_installs_helper_under_resources_helper(self):
        files = iss_section(self.iss_text, "Files")
        self.assertIn(
            'DestDir: "{app}\\Resources\\helper"',
            files,
        )
        self.assertIn("nactopus-helper.exe", files)

    def test_installs_repo_under_nactopus_repo(self):
        files = iss_section(self.iss_text, "Files")
        self.assertIn(
            'DestDir: "{app}\\nactopus-repo"',
            files,
        )
        self.assertIn("recursesubdirs", files)
        self.assertIn("createallsubdirs", files)

    def test_rust_code_searches_nactopus_repo_under_exe_dir(self):
        # helper_process.rs candidate_repo_roots() must include
        # dir.join("nactopus-repo") so {app}/nactopus-repo is found.
        self.assertIn('dir.join("nactopus-repo")', self.rs_text)

    def test_rust_code_searches_resources_helper_under_exe_dir(self):
        # helper_process.rs bundled_candidates must include
        # dir.join("Resources/helper") so {app}/Resources/helper/ is found.
        self.assertIn('dir.join("Resources/helper")', self.rs_text)

    def test_rust_code_validates_repo_root_via_deploy_py(self):
        self.assertIn('root.join("tools/deploy.py").is_file()', self.rs_text)

    def test_rust_code_loads_policy_from_repo_root(self):
        self.assertIn(
            'repo_root.join("desktop/release/release-policy.json")',
            self.rs_text,
        )

    def test_windows_helper_exe_name(self):
        self.assertIn('"nactopus-helper.exe"', self.rs_text)

    def test_layout_match_repo_root(self):
        """The .iss DestDir for resources must match a Rust candidate path."""
        files = iss_section(self.iss_text, "Files")
        # .iss installs resources to {app}\nactopus-repo
        self.assertIn('DestDir: "{app}\\nactopus-repo"', files)
        # Rust looks for {exe_dir}/nactopus-repo where exe_dir = {app}
        self.assertIn('dir.join("nactopus-repo")', self.rs_text)

    def test_layout_match_helper(self):
        """The .iss DestDir for the helper must match a Rust candidate path."""
        files = iss_section(self.iss_text, "Files")
        # .iss installs helper to {app}\Resources\helper\nactopus-helper.exe
        self.assertIn('DestDir: "{app}\\Resources\\helper"', files)
        # Rust looks for {exe_dir}/Resources/helper/nactopus-helper.exe
        self.assertIn('dir.join("Resources/helper")', self.rs_text)
        self.assertIn('"nactopus-helper.exe"', self.rs_text)


class PackageScriptTests(unittest.TestCase):
    """Validate package_windows.ps1 structure and safety checks."""

    @classmethod
    def setUpClass(cls):
        cls.text = read(PS1_PATH)

    def test_mandatory_parameters(self):
        for param in ("$Binary", "$Helper", "$Resources", "$OutDir"):
            with self.subTest(param=param):
                self.assertIn(f"[Parameter(Mandatory=$true)][string]{param}", self.text)

    def test_optional_signing_parameters(self):
        for param in ("$CertificateThumbprint", "$TimestampUrl", "$SignTool", "$Iscc"):
            with self.subTest(param=param):
                self.assertIn(param, self.text)

    def test_error_action_preference_stop(self):
        self.assertIn('$ErrorActionPreference = "Stop"', self.text)

    def test_reads_version_from_version_file(self):
        self.assertIn('Join-Path $repoRoot "VERSION"', self.text)

    def test_stages_binary_as_nactopus_installer_exe(self):
        self.assertIn('Join-Path $stage "nactopus-installer.exe"', self.text)

    def test_stages_helper_under_resources_helper(self):
        self.assertIn(
            'Join-Path $stage "Resources\\helper\\nactopus-helper.exe"',
            self.text,
        )

    def test_stages_resources_under_nactopus_repo(self):
        self.assertIn('Join-Path $stage "nactopus-repo"', self.text)

    def test_private_key_scan_present(self):
        self.assertIn("PRIVATE KEY-----", self.text)
        self.assertIn("-----BEGIN", self.text)

    def test_private_key_scan_skips_deps_bin(self):
        # The regex must match single-backslash Windows paths \deps\bin\
        # In PowerShell single quotes '\\deps\\bin\\' yields the regex
        # \\deps\\bin\\ which matches \deps\bin\ (single backslashes).
        self.assertIn("-notmatch '\\\\deps\\\\bin\\\\'", self.text)

    def test_validates_staged_deploy_py(self):
        # The Rust app checks for tools/deploy.py to validate the repo root.
        # The packaging script must refuse to build without it.
        self.assertIn("tools\\deploy.py", self.text)

    def test_validates_staged_release_policy(self):
        self.assertIn("release-policy.json", self.text)

    def test_validates_staged_version_file(self):
        # VERSION must be staged for the app to report its version.
        self.assertIn('nactopus-repo\\VERSION', self.text)

    def test_python_availability_check(self):
        self.assertIn("Get-Command python", self.text)

    def test_signtool_availability_check_when_thumbprint_provided(self):
        # When a certificate thumbprint is provided, signtool must be available.
        self.assertIn("Get-Command $SignTool", self.text)

    def test_iscc_fallback_to_program_files(self):
        self.assertIn("Inno Setup 6\\ISCC.exe", self.text)

    def test_iscc_receives_iss_file_and_defines(self):
        self.assertIn("& $Iscc $iss @isccArgs", self.text)
        for define in ("AppVersion", "SourceDir", "OutputDir", "OutputBaseFilename", "SetupIconFile"):
            with self.subTest(define=define):
                self.assertIn(f"/D{define}=", self.text)

    def test_signs_inner_executables_before_setup(self):
        # Inner exes must be signed before the setup.exe that bundles them.
        sign_pos = self.text.find("foreach ($exe in $innerExes) { Sign-File $exe }")
        iscc_pos = self.text.find("& $Iscc $iss @isccArgs")
        setup_sign_pos = self.text.find("Sign-File $setup")
        self.assertGreater(sign_pos, 0)
        self.assertGreater(iscc_pos, sign_pos)
        self.assertGreater(setup_sign_pos, iscc_pos)

    def test_validates_authenticode_signature_when_signed(self):
        self.assertIn("Get-AuthenticodeSignature", self.text)

    def test_writes_sha256_sums(self):
        self.assertIn("Get-FileHash -Algorithm SHA256", self.text)
        self.assertIn("SHA256SUMS", self.text)

    def test_unsigned_build_warns_not_distributable(self):
        self.assertIn("not distributable", self.text)

    def test_sha256_and_rfc3161_timestamp_for_signing(self):
        self.assertIn("/fd SHA256", self.text)
        self.assertIn("/tr $TimestampUrl", self.text)
        self.assertIn("/td SHA256", self.text)


class CrossFileConsistencyTests(unittest.TestCase):
    """Validate .iss and .ps1 agree on names, paths and defines."""

    @classmethod
    def setUpClass(cls):
        cls.iss_text = read(ISS_PATH)
        cls.ps1_text = read(PS1_PATH)

    def test_output_base_filename_pattern_matches(self):
        # .ps1 builds: Nactopus-Installer-$version-Windows-x64-setup
        self.assertIn(
            '"Nactopus-Installer-$version-Windows-x64-setup"',
            self.ps1_text,
        )
        # .iss default: Nactopus-Installer-0.1.0-Windows-x64-setup
        self.assertIn("Windows-x64-setup", self.iss_text)

    def test_source_dir_define_passed_to_iscc(self):
        self.assertIn("/DSourceDir=$stage", self.ps1_text)
        self.assertIn("{#SourceDir}", self.iss_text)

    def test_setup_icon_file_define_passed(self):
        self.assertIn("/DSetupIconFile=$icon", self.ps1_text)
        self.assertIn("SetupIconFile={#SetupIconFile}", self.iss_text)

    def test_app_version_define_passed(self):
        self.assertIn("/DAppVersion=$version", self.ps1_text)
        self.assertIn("{#AppVersion}", self.iss_text)

    def test_staging_layout_matches_iss_source_paths(self):
        """Files staged by .ps1 must match Source paths in .iss [Files]."""
        files = iss_section(self.iss_text, "Files")
        # .ps1 stages: $stage/nactopus-installer.exe
        self.assertIn('Join-Path $stage "nactopus-installer.exe"', self.ps1_text)
        # .iss expects: {#SourceDir}\nactopus-installer.exe
        self.assertIn('Source: "{#SourceDir}\\nactopus-installer.exe"', files)

        # .ps1 stages: $stage/Resources/helper/nactopus-helper.exe
        self.assertIn(
            'Join-Path $stage "Resources\\helper\\nactopus-helper.exe"',
            self.ps1_text,
        )
        # .iss expects: {#SourceDir}\Resources\helper\nactopus-helper.exe
        self.assertIn(
            'Source: "{#SourceDir}\\Resources\\helper\\nactopus-helper.exe"',
            files,
        )

        # .ps1 stages: $stage/nactopus-repo/* (from $Resources)
        self.assertIn('Join-Path $stage "nactopus-repo"', self.ps1_text)
        # .iss expects: {#SourceDir}\nactopus-repo\*
        self.assertIn('Source: "{#SourceDir}\\nactopus-repo\\*"', files)

    def test_icon_generated_before_iscc_invocation(self):
        icon_pos = self.ps1_text.find("make_ico.py")
        iscc_pos = self.ps1_text.find("& $Iscc $iss @isccArgs")
        self.assertGreater(icon_pos, 0)
        self.assertGreater(iscc_pos, icon_pos)


if __name__ == "__main__":
    unittest.main()
