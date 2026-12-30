"""Nactopus package SDK (Python 3.10+ standard library only)."""
from .archive import (
    MAX_COMPRESSED_BYTES,
    MAX_ENTRIES,
    MAX_UNCOMPRESSED_BYTES,
    ArchiveEntry,
    VerifiedArchive,
    build_tar_gz,
    compute_payload_sha256_from_bytes_map,
    extract_verified,
    verify_archive_bytes,
    verify_archive_file,
)
from .build import (
    BuildArtifacts,
    CompiledPackage,
    build_package,
    compile_package,
    resolve_package_root,
    validate_package,
)
from .errors import (
    ArchiveError,
    BuildError,
    HookError,
    IsolationUnavailable,
    ManifestError,
    PackageError,
    PackageTestError,
    SdkError,
    YamlError,
)
from .isolation import detect_isolation
from .manifest import (
    CATEGORIES,
    HOOKS,
    compile_yaml_manifest,
    schema_defaults,
    validate_manifest,
    validate_optional_new_fields,
    validate_settings_schema,
    validate_settings_values,
)
from .scaffold import init_package
from .testing import run_package_test
from .versions import (
    MAX_COMPONENT,
    VersionError,
    compare_versions,
    constraint_satisfied,
    format_version,
    parse_constraint,
    parse_version,
    version_compare,
)
from .yaml_parser import load_yaml, parse_yaml

__all__ = [
    "ArchiveEntry", "ArchiveError", "BuildArtifacts", "BuildError", "CATEGORIES",
    "CompiledPackage", "HOOKS", "HookError", "IsolationUnavailable", "MAX_COMPONENT",
    "MAX_COMPRESSED_BYTES", "MAX_ENTRIES", "MAX_UNCOMPRESSED_BYTES", "ManifestError",
    "PackageError", "PackageTestError", "SdkError", "VerifiedArchive", "VersionError",
    "YamlError", "build_package", "build_tar_gz", "compare_versions", "compile_package",
    "compile_yaml_manifest", "compute_payload_sha256_from_bytes_map", "constraint_satisfied",
    "detect_isolation", "extract_verified", "format_version", "init_package", "load_yaml",
    "parse_constraint", "parse_version", "parse_yaml", "resolve_package_root",
    "run_package_test", "schema_defaults", "validate_manifest", "validate_optional_new_fields",
    "validate_package", "validate_settings_schema", "validate_settings_values",
    "verify_archive_bytes", "verify_archive_file", "version_compare",
]
