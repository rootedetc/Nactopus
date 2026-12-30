"""Shared error types for the Nactopus package SDK.

Every user-facing error carries the file, field (when applicable) and a
human-readable reason so CLI failures are actionable::

    hello/package.yml: field 'entrypoint': must be a regular .qml file below payload/
"""


class SdkError(Exception):
    """Base class for SDK errors with structured location information."""

    def __init__(self, reason, *, file=None, field=None, line=None, column=None):
        self.reason = str(reason)
        self.file = str(file) if file is not None else None
        self.field = field
        self.line = line
        self.column = column
        super().__init__(self.format())

    def format(self):
        parts = []
        if self.file:
            parts.append(self.file)
        if self.line is not None:
            location = f"line {self.line}"
            if self.column is not None:
                location += f", column {self.column}"
            parts.append(location)
        if self.field:
            parts.append(f"field '{self.field}'")
        prefix = ": ".join(parts)
        return f"{prefix}: {self.reason}" if prefix else self.reason


class YamlError(SdkError):
    """Strict YAML subset parse error."""


class ManifestError(SdkError):
    """Manifest or package metadata validation error."""


class ArchiveError(SdkError):
    """Package archive verification error."""


class BuildError(SdkError):
    """Package build error."""


class IsolationUnavailable(SdkError):
    """The host has no working sandbox for isolated package tests."""


class HookError(SdkError):
    """A lifecycle hook failed or timed out inside the isolated test root."""


class PackageTestError(SdkError):
    """A package lifecycle test failed."""


class PackageError(SdkError):
    """Legacy tools/pack_pkg.py compatible error type."""
