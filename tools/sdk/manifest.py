"""Manifest compilation, validation and settings schema semantics.

This module is shared by the strict package.yml compiler, the legacy JSON
packager and the archive verifier so that SDK, daemon and QML agree on
control validation and metadata rules.
"""
import re

from .errors import ManifestError
from .versions import VersionError, parse_constraint, parse_version

ID_RE = re.compile(r"^[a-z][a-z0-9_]{0,63}\Z")
SHA256_RE = re.compile(r"^[0-9a-f]{64}\Z")
CATEGORIES = ("app", "interface", "audio", "camera", "utility")
HOOKS = ("install.sh", "enable.sh", "apply.sh", "disable.sh", "uninstall.sh")
REQUIRED_FIELDS = (
    "id", "name", "author", "description", "version",
    "category", "icon", "firmware", "hardware", "conflicts",
    "sha256", "requires_reboot", "settings_schema",
)
OPTIONAL_RICH_FIELDS = ("summary", "changelog", "screenshots", "icon_url")
OPTIONAL_NEW_FIELDS = (
    "entrypoint", "depends", "lockstep", "min_manager",
    "hook_timeout_seconds", "prompts", "resources",
)
CATALOG_ONLY_FIELDS = (
    "payload_sha256", "example", "url",
    "download_bytes", "archive_bytes", "installed_bytes", "file_count",
)
ALLOWED_MANIFEST_FIELDS = set(REQUIRED_FIELDS) | set(OPTIONAL_RICH_FIELDS) | set(OPTIONAL_NEW_FIELDS)
YAML_ROOT_FIELDS = (
    "id", "name", "version", "author", "description", "category",
    "icon", "firmware", "hardware", "conflicts", "requires_reboot",
    "settings", "summary", "changelog", "screenshots", "icon_url",
    "entrypoint", "depends", "lockstep", "min_manager",
    "hook_timeout_seconds", "prompts", "resources",
)
YAML_REQUIRED_FIELDS = (
    "id", "name", "version", "author", "description", "category", "firmware",
)

# Canonical field order for compiled SDK manifests.
COMPILED_FIELD_ORDER = (
    "id", "name", "version", "author", "description", "category", "icon",
    "firmware", "hardware", "conflicts", "requires_reboot", "settings_schema",
    "summary", "changelog", "screenshots", "icon_url",
    "entrypoint", "depends", "lockstep", "min_manager",
    "hook_timeout_seconds", "prompts", "resources", "sha256",
)

PROMPT_TYPES = ("confirm", "select", "firmware_confirmation")
HOOK_TIMEOUT_MIN = 10
HOOK_TIMEOUT_MAX = 300
HOOK_TIMEOUT_DEFAULT = 60
RESOURCE_FIELDS = ("temporary_bytes", "persistent_bytes")
REPO_DEFAULTS_FIELDS = ("author", "firmware", "license", "version", "lockstep")
REPO_INHERITABLE_FIELDS = ("author", "firmware", "version")


def _is_int(value):
    return isinstance(value, int) and not isinstance(value, bool)


def _nonempty_str(value):
    return isinstance(value, str) and value.strip() != ""


def is_valid_id(value):
    return isinstance(value, str) and ID_RE.match(value) is not None


def _valid_https_url(value):
    if not isinstance(value, str):
        return False
    if not value.startswith("https://") or len(value) <= 8:
        return False
    if value[8] in ("/", "?", "#"):
        return False
    if any(ch.isspace() or ord(ch) < 0x20 or ord(ch) == 0x7F for ch in value):
        return False
    return True


def _err(source, field, reason):
    raise ManifestError(reason, file=source, field=field)


def validate_safe_relative_file_path(path, *, prefix, suffix=None):
    """Validate a package-relative regular file path under ``prefix/``."""
    if not isinstance(path, str) or not path:
        return False, "must be a nonempty relative path string"
    if "\r" in path or "\n" in path or "\0" in path:
        return False, "must not contain CR, LF or NUL"
    if "\\" in path:
        return False, "must not contain backslashes"
    if path.startswith("/"):
        return False, "must be relative (no leading slash)"
    if ".." in path:
        return False, "must not contain traversal ('..')"
    if "//" in path:
        return False, "must not contain empty path components"
    parts = path.split("/")
    if len(parts) < 2 or parts[0] != prefix:
        return False, f"must be below {prefix}/"
    for part in parts:
        if part in ("", ".", ".."):
            return False, "must not contain empty, '.' or '..' components"
        if part.startswith("."):
            return False, "must not contain hidden path components"
    if suffix is not None and not parts[-1].endswith(suffix):
        return False, f"must end with {suffix}"
    return True, None


def validate_optional_rich_fields(manifest, *, source="manifest.json"):
    if "summary" in manifest:
        if not _nonempty_str(manifest["summary"]):
            _err(source, "summary", "must be a nonempty string")
    if "changelog" in manifest:
        changelog = manifest["changelog"]
        if isinstance(changelog, str):
            if not _nonempty_str(changelog):
                _err(source, "changelog", "must be a nonempty string")
        elif isinstance(changelog, list):
            if not changelog:
                _err(source, "changelog", "array must not be empty")
            all_strings = all(_nonempty_str(item) for item in changelog)
            all_objects = all(
                isinstance(item, dict)
                and set(item.keys()) == {"version", "notes"}
                and _nonempty_str(item.get("version"))
                and _nonempty_str(item.get("notes"))
                for item in changelog
            )
            if not all_strings and not all_objects:
                _err(
                    source, "changelog",
                    "array must contain nonempty strings or {version, notes} "
                    "objects with only nonempty string fields",
                )
        else:
            _err(source, "changelog", "must be a nonempty string or an array")
    if "screenshots" in manifest:
        shots = manifest["screenshots"]
        if not isinstance(shots, list):
            _err(source, "screenshots", "must be an array")
        if len(shots) > 4:
            _err(source, "screenshots", "must contain at most 4 URLs")
        for index, shot in enumerate(shots):
            if not _valid_https_url(shot):
                _err(
                    source, f"screenshots[{index}]",
                    f"entry {shot!r} must be a valid https:// URL",
                )
    if "icon_url" in manifest:
        if not _valid_https_url(manifest["icon_url"]):
            _err(
                source, "icon_url",
                f"{manifest['icon_url']!r} must be a valid https:// URL",
            )


def _control_error(source, field_prefix, key, reason):
    field = f"{field_prefix}.{key}" if key else field_prefix
    _err(source, field, reason)


def validate_settings_schema(schema, *, source="manifest.json", field="settings_schema"):
    if not isinstance(schema, list):
        _err(source, field, "must be an array")
    seen_keys = set()
    for index, control in enumerate(schema):
        prefix = f"{field}[{index}]"
        if not isinstance(control, dict):
            _err(source, prefix, "each control must be an object")
        for required in ("key", "label", "type", "default"):
            if required not in control:
                _err(source, f"{prefix}.{required}", f"control is missing {required!r}")
        key = control["key"]
        if not isinstance(key, str) or not ID_RE.match(key):
            _err(source, f"{prefix}.key", f"key {key!r} must match ^[a-z][a-z0-9_]{{0,63}}$")
        if key in seen_keys:
            _err(source, f"{prefix}.key", f"duplicate control key {key!r}; keys must be unique")
        seen_keys.add(key)
        if not _nonempty_str(control["label"]):
            _err(source, f"{prefix}.label", "label must be a nonempty string")
        ctype = control["type"]
        default = control["default"]
        allowed = {"key", "label", "type", "default"}
        if ctype == "toggle":
            if not isinstance(default, bool):
                _err(source, f"{prefix}.default", "toggle default must be a boolean")
        elif ctype == "slider":
            allowed |= {"min", "max", "step"}
            for name in ("min", "max", "step"):
                if name not in control:
                    _err(source, f"{prefix}.{name}", f"slider is missing {name!r}")
                if not _is_int(control[name]):
                    _err(source, f"{prefix}.{name}", f"slider {name} must be an integer")
            low, high, step = control["min"], control["max"], control["step"]
            if step <= 0:
                _err(source, f"{prefix}.step", "slider step must be positive")
            if low > high:
                _err(source, f"{prefix}.min", "slider min must not exceed max")
            if not _is_int(default):
                _err(source, f"{prefix}.default", "slider default must be an integer")
            if not (low <= default <= high):
                _err(source, f"{prefix}.default", "slider default outside min/max")
            if (default - low) % step != 0:
                _err(
                    source, f"{prefix}.default",
                    f"slider default {default} is not aligned to step {step} from min {low}",
                )
        elif ctype == "select":
            allowed |= {"options"}
            if "options" not in control:
                _err(source, f"{prefix}.options", "select is missing 'options'")
            options = control["options"]
            if not isinstance(options, list) or not options:
                _err(source, f"{prefix}.options", "select options must be a nonempty array")
            for option in options:
                if not _nonempty_str(option):
                    _err(source, f"{prefix}.options", "select options must be nonempty strings")
            if len(set(options)) != len(options):
                _err(source, f"{prefix}.options", "select options must be unique")
            if not isinstance(default, str) or default not in options:
                _err(source, f"{prefix}.default", "select default must be one of its options")
        else:
            _err(
                source, f"{prefix}.type",
                f"unknown type {ctype!r} (toggle, slider and select are supported)",
            )
        extra = sorted(set(control.keys()) - allowed)
        if extra:
            _err(source, f"{prefix}.{extra[0]}", "unknown field on settings control")
    return schema


def validate_setting_value(control, value):
    """Return True if a submitted value matches one settings control."""
    ctype = control.get("type")
    if ctype == "toggle":
        return isinstance(value, bool)
    if ctype == "slider":
        return (
            _is_int(value)
            and _is_int(control.get("min"))
            and _is_int(control.get("max"))
            and _is_int(control.get("step"))
            and control["step"] > 0
            and control["min"] <= control["max"]
            and control["min"] <= value <= control["max"]
            and (value - control["min"]) % control["step"] == 0
        )
    if ctype == "select":
        options = control.get("options")
        return (
            isinstance(options, list)
            and isinstance(value, str)
            and value in options
        )
    return False


def schema_defaults(manifest, *, source="manifest.json"):
    schema = manifest.get("settings_schema")
    validate_settings_schema(schema, source=source)
    return {control["key"]: control["default"] for control in schema}


def validate_settings_values(
    manifest, updates, *, base=None, migrate=False, source="<settings>"
):
    """Validate settings updates against manifest.settings_schema.

    Mirrors the daemon's validate_and_merge_config jq filter: unknown keys
    and invalid values are rejected unless migrate=True, in which case they
    are ignored.  Returns the merged settings object.
    """
    schema = manifest.get("settings_schema")
    validate_settings_schema(schema, source=source, field="settings_schema")
    if not isinstance(updates, dict):
        _err(source, "settings", "settings update must be a JSON object")
    controls = {control["key"]: control for control in schema}
    merged = dict(base or {})
    for key, value in updates.items():
        if not isinstance(key, str):
            _err(source, "settings", "setting keys must be strings")
        control = controls.get(key)
        if control is None:
            if migrate:
                continue
            _err(source, f"settings.{key}", f"unknown setting key {key!r}")
        if not validate_setting_value(control, value):
            if migrate:
                continue
            _err(source, f"settings.{key}", f"invalid value for setting {key!r}")
        merged[key] = value
    return merged


def validate_hook_timeout_seconds(value, *, source="manifest.json"):
    if not _is_int(value):
        _err(source, "hook_timeout_seconds", "must be an integer between 10 and 300")
    if not (HOOK_TIMEOUT_MIN <= value <= HOOK_TIMEOUT_MAX):
        _err(
            source, "hook_timeout_seconds",
            f"must be between {HOOK_TIMEOUT_MIN} and {HOOK_TIMEOUT_MAX}",
        )
    return value


def _validate_prompt_when(value, *, source, field):
    if isinstance(value, str):
        if not value.strip():
            _err(source, field, "when condition string must be nonempty")
        return value
    if isinstance(value, dict):
        if not value:
            _err(source, field, "when condition mapping must not be empty")
        for key, cond in value.items():
            if not _nonempty_str(key):
                _err(source, field, "when condition keys must be nonempty strings")
            if isinstance(cond, (bool, str)):
                if isinstance(cond, str) and not cond.strip():
                    _err(source, f"{field}.{key}", "must be a nonempty string")
            elif _is_int(cond):
                pass
            elif isinstance(cond, list) and cond and all(_nonempty_str(x) for x in cond):
                pass
            else:
                _err(
                    source, f"{field}.{key}",
                    "must be a boolean, integer, nonempty string, or nonempty list of strings",
                )
        return value
    _err(source, field, "when must be a nonempty string or mapping")


def validate_prompts(prompts, *, source="manifest.json"):
    if not isinstance(prompts, list):
        _err(source, "prompts", "must be an array of prompt objects")
    seen_ids = set()
    for index, prompt in enumerate(prompts):
        prefix = f"prompts[{index}]"
        if not isinstance(prompt, dict):
            _err(source, prefix, "each prompt must be an object")
        for required in ("id", "type", "label"):
            if required not in prompt:
                _err(source, f"{prefix}.{required}", f"prompt is missing {required!r}")
        pid = prompt["id"]
        if not is_valid_id(pid):
            _err(source, f"{prefix}.id", f"id {pid!r} must match ^[a-z][a-z0-9_]{{0,63}}$")
        if pid in seen_ids:
            _err(source, f"{prefix}.id", f"duplicate prompt id {pid!r}")
        seen_ids.add(pid)
        ptype = prompt["type"]
        if ptype not in PROMPT_TYPES:
            _err(
                source, f"{prefix}.type",
                f"unknown prompt type {ptype!r} (confirm, select and firmware_confirmation are supported)",
            )
        if not _nonempty_str(prompt["label"]):
            _err(source, f"{prefix}.label", "label must be a nonempty string")
        allowed = {"id", "type", "label", "description", "required", "default", "persist", "when"}
        if ptype == "select":
            allowed.add("options")
            if "options" not in prompt:
                _err(source, f"{prefix}.options", "select prompt is missing 'options'")
            options = prompt["options"]
            if not isinstance(options, list) or not options:
                _err(source, f"{prefix}.options", "select options must be a nonempty array")
            for opt in options:
                if not _nonempty_str(opt):
                    _err(source, f"{prefix}.options", "select options must be nonempty strings")
            if len(set(options)) != len(options):
                _err(source, f"{prefix}.options", "select options must be unique")
        elif "options" in prompt:
            _err(source, f"{prefix}.options", f"options is only allowed for select prompts, not {ptype!r}")
        if "description" in prompt and not _nonempty_str(prompt["description"]):
            _err(source, f"{prefix}.description", "description must be a nonempty string")
        for bfield in ("required", "persist"):
            if bfield in prompt and not isinstance(prompt[bfield], bool):
                _err(source, f"{prefix}.{bfield}", f"{bfield} must be a boolean")
        if "default" in prompt:
            default = prompt["default"]
            if ptype == "select":
                if not isinstance(default, str) or default not in prompt["options"]:
                    _err(source, f"{prefix}.default", "select prompt default must be one of its options")
            else:
                if not isinstance(default, bool):
                    _err(source, f"{prefix}.default", f"{ptype} prompt default must be a boolean")
        if "when" in prompt:
            _validate_prompt_when(prompt["when"], source=source, field=f"{prefix}.when")
        extra = sorted(set(prompt.keys()) - allowed)
        if extra:
            _err(source, f"{prefix}.{extra[0]}", "unknown field on prompt")
    return prompts


def validate_resources(resources, *, source="manifest.json"):
    if not isinstance(resources, dict):
        _err(source, "resources", "must be an object")
    extra = sorted(set(resources.keys()) - set(RESOURCE_FIELDS))
    if extra:
        _err(source, f"resources.{extra[0]}", "unknown field on resources")
    for field in RESOURCE_FIELDS:
        if field in resources:
            val = resources[field]
            if not _is_int(val) or val < 0:
                _err(source, f"resources.{field}", f"{field} must be a non-negative integer")
    return resources


def validate_repo_defaults(data, *, source="repo.yml"):
    """Validate optional repo.yml shared defaults."""
    if not isinstance(data, dict):
        _err(source, "repo", "repo.yml root must be a mapping")
    extra = sorted(set(data.keys()) - set(REPO_DEFAULTS_FIELDS))
    if extra:
        _err(source, extra[0], "unknown field in repo.yml")
    if "author" in data and not _nonempty_str(data["author"]):
        _err(source, "author", "must be a nonempty string")
    if "license" in data and not _nonempty_str(data["license"]):
        _err(source, "license", "must be a nonempty string")
    if "version" in data:
        try:
            parse_version(data["version"])
        except VersionError as exc:
            _err(source, "version", str(exc))
    if "firmware" in data:
        fw = data["firmware"]
        if not isinstance(fw, list) or not fw:
            _err(source, "firmware", "must be a nonempty array of firmware strings")
        for index, item in enumerate(fw):
            if not _nonempty_str(item):
                _err(source, f"firmware[{index}]", "firmware entries must be nonempty strings")
    if "lockstep" in data and not isinstance(data["lockstep"], bool):
        _err(source, "lockstep", "must be a boolean")
    return data


def apply_repo_defaults(yaml_data, repo_defaults):
    """Return a copy of yaml_data with missing inheritable defaults filled in."""
    if not repo_defaults or not isinstance(yaml_data, dict):
        return yaml_data
    merged = dict(yaml_data)
    for field in REPO_INHERITABLE_FIELDS:
        if field not in merged and field in repo_defaults:
            val = repo_defaults[field]
            merged[field] = list(val) if isinstance(val, list) else val
    return merged


def validate_optional_new_fields(
    manifest,
    *,
    source="manifest.json",
    pkg_dir=None,
    files=None,
    require_sdk_app_entrypoint=False,
):
    pkg_id = manifest.get("id")
    version = manifest.get("version")
    category = manifest.get("category")

    if "entrypoint" in manifest:
        if category != "app":
            _err(source, "entrypoint", "entrypoint is only allowed for apps")
        entry = manifest["entrypoint"]
        ok, reason = validate_safe_relative_file_path(
            entry, prefix="payload", suffix=".qml"
        )
        if not ok:
            _err(source, "entrypoint", reason)
        if len(entry) > 255 or not re.match(
            r"^payload/(?:[A-Za-z0-9._+-]+/)*[A-Za-z0-9._+-]+\.qml\Z", entry
        ):
            _err(
                source, "entrypoint",
                "must be a regular .qml path below payload/ using safe path characters",
            )
        if files is not None:
            if entry not in files:
                _err(source, "entrypoint", f"file {entry!r} is missing")
        elif pkg_dir is not None:
            base = pkg_dir
            candidate = base.joinpath(*entry.split("/"))
            try:
                info = candidate.lstat()
            except OSError:
                _err(source, "entrypoint", f"file {entry!r} is missing")
            import stat as _stat
            if _stat.S_ISLNK(info.st_mode) or not _stat.S_ISREG(info.st_mode):
                _err(source, "entrypoint", f"{entry!r} must be a regular .qml file below payload/")
    elif require_sdk_app_entrypoint and category == "app":
        _err(source, "entrypoint", "required for new SDK apps")

    if "depends" in manifest:
        depends = manifest["depends"]
        if not isinstance(depends, list):
            _err(source, "depends", "must be an array of {id, version} objects")
        seen_ids = set()
        for index, dep in enumerate(depends):
            prefix = f"depends[{index}]"
            if not isinstance(dep, dict):
                _err(source, prefix, "dependency must be an object with id and version")
            missing = [k for k in ("id", "version") if k not in dep]
            if missing:
                _err(source, f"{prefix}.{missing[0]}", f"dependency is missing {missing[0]!r}")
            extra = sorted(set(dep.keys()) - {"id", "version"})
            if extra:
                _err(source, f"{prefix}.{extra[0]}", "unknown field on dependency")
            dep_id = dep["id"]
            if not is_valid_id(dep_id):
                _err(source, f"{prefix}.id", f"invalid package id {dep_id!r}")
            if dep_id == pkg_id:
                _err(source, f"{prefix}.id", "dependency must not reference the package itself")
            if dep_id in seen_ids:
                _err(source, f"{prefix}.id", f"duplicate dependency id {dep_id!r}")
            seen_ids.add(dep_id)
            try:
                parse_constraint(dep["version"])
            except VersionError as exc:
                _err(source, f"{prefix}.version", str(exc))

    dependency_ids = set()
    if "depends" in manifest and isinstance(manifest["depends"], list):
        dependency_ids = {
            dep.get("id") for dep in manifest["depends"]
            if isinstance(dep, dict) and isinstance(dep.get("id"), str)
        }

    if "lockstep" in manifest:
        lockstep = manifest["lockstep"]
        if not isinstance(lockstep, list):
            _err(source, "lockstep", "must be an array of dependency IDs")
        seen = set()
        for index, dep_id in enumerate(lockstep):
            prefix = f"lockstep[{index}]"
            if not is_valid_id(dep_id):
                _err(source, prefix, f"invalid package id {dep_id!r}")
            if dep_id == pkg_id:
                _err(source, prefix, "lockstep must not reference the package itself")
            if dep_id in seen:
                _err(source, prefix, f"duplicate lockstep id {dep_id!r}")
            seen.add(dep_id)
            if dep_id not in dependency_ids:
                _err(
                    source, prefix,
                    f"lockstep id {dep_id!r} must be a direct dependency in depends",
                )

    if "min_manager" in manifest:
        try:
            parse_version(manifest["min_manager"])
        except VersionError as exc:
            _err(source, "min_manager", str(exc))

    if "hook_timeout_seconds" in manifest:
        validate_hook_timeout_seconds(manifest["hook_timeout_seconds"], source=source)

    if "prompts" in manifest:
        validate_prompts(manifest["prompts"], source=source)

    if "resources" in manifest:
        validate_resources(manifest["resources"], source=source)
    return manifest


def validate_manifest(
    manifest,
    *,
    source="manifest.json",
    pkg_dir=None,
    files=None,
    require_sdk_app_entrypoint=False,
):
    if not isinstance(manifest, dict):
        _err(source, "manifest", "manifest must be a JSON/YAML object")
    for field in CATALOG_ONLY_FIELDS:
        if field in manifest:
            _err(source, field, f"manifest must not contain catalog-only field {field!r}")
    for field in manifest:
        if field not in ALLOWED_MANIFEST_FIELDS:
            _err(source, field, "unknown field")
    for field in REQUIRED_FIELDS:
        if field not in manifest:
            _err(source, field, "required field is missing")

    pkg_id = manifest["id"]
    if not is_valid_id(pkg_id):
        _err(source, "id", f"{pkg_id!r} must match ^[a-z][a-z0-9_]{{0,63}}$")
    for field in ("name", "author", "description"):
        if not _nonempty_str(manifest[field]):
            _err(source, field, "must be a nonempty string")
    try:
        parse_version(manifest["version"])
    except VersionError as exc:
        _err(source, "version", str(exc))
    category = manifest["category"]
    if category not in CATEGORIES:
        _err(source, "category", f"{category!r} must be one of " + "|".join(CATEGORIES))

    icon = manifest["icon"]
    ok, reason = validate_safe_relative_file_path(icon, prefix="payload", suffix=".png")
    if not ok:
        _err(source, "icon", reason + " (icon must be a relative PNG path under payload/)")
    if files is not None:
        if icon not in files:
            _err(source, "icon", f"declared icon {icon!r} is missing from archive")
    elif pkg_dir is not None:
        candidate = pkg_dir.joinpath(*icon.split("/"))
        try:
            info = candidate.lstat()
        except OSError:
            _err(source, "icon", f"declared icon {icon!r} is missing")
        import stat as _stat
        if _stat.S_ISLNK(info.st_mode) or not _stat.S_ISREG(info.st_mode):
            _err(source, "icon", f"{icon!r} must be a regular PNG file under payload/")

    firmware = manifest["firmware"]
    if not isinstance(firmware, list) or not firmware:
        _err(source, "firmware", "must be a nonempty array of firmware strings")
    for index, item in enumerate(firmware):
        if not _nonempty_str(item):
            _err(source, f"firmware[{index}]", "firmware entries must be nonempty strings")

    for field in ("hardware", "conflicts"):
        value = manifest[field]
        if not isinstance(value, list):
            _err(source, field, "must be an array")
        for index, item in enumerate(value):
            if not _nonempty_str(item):
                _err(source, f"{field}[{index}]", f"{field} entries must be nonempty strings")
    for index, conflict in enumerate(manifest["conflicts"]):
        if not is_valid_id(conflict):
            _err(source, f"conflicts[{index}]", f"conflict {conflict!r} is not a valid package id")
        if conflict == pkg_id:
            _err(source, "conflicts", "conflicts must not list the package's own id")

    if not isinstance(manifest["requires_reboot"], bool):
        _err(source, "requires_reboot", "must be a boolean")
    sha = manifest["sha256"]
    if not isinstance(sha, str) or not SHA256_RE.match(sha):
        _err(source, "sha256", "must be 64 lowercase hex characters (recomputed when packing)")

    validate_settings_schema(manifest["settings_schema"], source=source)
    validate_optional_rich_fields(manifest, source=source)
    validate_optional_new_fields(
        manifest,
        source=source,
        pkg_dir=pkg_dir,
        files=files,
        require_sdk_app_entrypoint=require_sdk_app_entrypoint,
    )
    return manifest


def compile_yaml_manifest(yaml_data, *, source, pkg_dir=None, files=None, payload_sha256=None):
    """Compile strict package.yml fields into the v1 wire manifest."""
    if not isinstance(yaml_data, dict):
        _err(source, "package", "package.yml root must be a mapping")
    for field in yaml_data:
        if field == "settings_schema":
            _err(source, field, "unknown field in package.yml; use 'settings'")
        if field not in YAML_ROOT_FIELDS:
            _err(source, field, "unknown field")
    for field in YAML_REQUIRED_FIELDS:
        if field not in yaml_data:
            _err(source, field, "required field is missing")

    wire = {}
    wire["id"] = yaml_data["id"]
    wire["name"] = yaml_data["name"]
    wire["version"] = yaml_data["version"]
    wire["author"] = yaml_data["author"]
    wire["description"] = yaml_data["description"]
    wire["category"] = yaml_data["category"]
    wire["icon"] = yaml_data.get("icon", "payload/icon.png")
    wire["firmware"] = yaml_data["firmware"]
    wire["hardware"] = yaml_data.get("hardware", [])
    wire["conflicts"] = yaml_data.get("conflicts", [])
    wire["requires_reboot"] = yaml_data.get("requires_reboot", False)
    wire["settings_schema"] = yaml_data.get("settings", [])
    for field in OPTIONAL_RICH_FIELDS:
        if field in yaml_data:
            wire[field] = yaml_data[field]
    # New optional fields are omitted on the wire when absent. Defaults are
    # applied only after exact catalog comparison by the consumer.
    for field in OPTIONAL_NEW_FIELDS:
        if field in yaml_data:
            wire[field] = yaml_data[field]
    wire["sha256"] = payload_sha256 if payload_sha256 is not None else "0" * 64

    validate_manifest(
        wire,
        source=source,
        pkg_dir=pkg_dir,
        files=files,
        require_sdk_app_entrypoint=True,
    )

    ordered = {}
    for field in COMPILED_FIELD_ORDER:
        if field in wire:
            ordered[field] = wire[field]
    return ordered
