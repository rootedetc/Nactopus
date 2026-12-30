"""Canonical package version and dependency constraint handling.

Contract (FIRST_RELEASE.md):

* Versions are three unsigned decimal components, each 0..2147483647,
  compared numerically.  Inputs must be canonical decimals (no leading
  zeros), so emitted wire values are already canonical.
* Constraints are comma-separated AND terms.  Every term is exactly one of
  ``=``, ``>``, ``>=``, ``<``, ``<=`` followed by a full canonical version.
  Whitespace, wildcards, suffixes, duplicate terms and ranges with no
  solution are rejected.
"""
import re

MAX_COMPONENT = 2147483647
_VERSION_RE = re.compile(r"^(0|[1-9][0-9]{0,9})\.(0|[1-9][0-9]{0,9})\.(0|[1-9][0-9]{0,9})\Z")
_TERM_RE = re.compile(r"^(<=|>=|=|<|>)(.+)\Z")


class VersionError(ValueError):
    """Invalid version or constraint syntax/semantics."""


def parse_version(value):
    """Return ``(major, minor, patch)`` for a canonical version string."""
    if not isinstance(value, str):
        raise VersionError(
            f"version must be a string, got {type(value).__name__}"
        )
    match = _VERSION_RE.match(value)
    if not match:
        if re.fullmatch(r"\d+\.\d+\.\d+", value):
            raise VersionError(
                f"version {value!r} must use canonical decimal components "
                "(no leading zeros)"
            )
        raise VersionError(
            f"version {value!r} must be three unsigned decimal components X.Y.Z"
        )
    parts = tuple(int(part) for part in match.groups())
    if any(part > MAX_COMPONENT for part in parts):
        raise VersionError(
            f"version {value!r} components must be 0..{MAX_COMPONENT}"
        )
    return parts


def format_version(version):
    """Format a validated tuple (or string) as canonical ``X.Y.Z``."""
    if isinstance(version, str):
        parts = parse_version(version)
    else:
        try:
            parts = tuple(version)
        except TypeError as exc:
            raise VersionError(f"invalid version value {version!r}") from exc
        if len(parts) != 3 or not all(
            isinstance(p, int) and not isinstance(p, bool)
            and 0 <= p <= MAX_COMPONENT for p in parts
        ):
            raise VersionError(
                f"version components must be three integers in 0..{MAX_COMPONENT}"
            )
    return f"{parts[0]}.{parts[1]}.{parts[2]}"


def compare_versions(left, right):
    """Compare two versions numerically; return -1, 0 or 1."""
    a_parts = parse_version(left) if isinstance(left, str) else parse_version(format_version(left))
    b_parts = parse_version(right) if isinstance(right, str) else parse_version(format_version(right))
    if a_parts < b_parts:
        return -1
    if a_parts > b_parts:
        return 1
    return 0


def version_compare(left, right):
    """Alias for compare_versions for callers that prefer verb-first naming."""
    return compare_versions(left, right)


def _successor(version):
    x, y, z = version
    if z < MAX_COMPONENT:
        return (x, y, z + 1)
    if y < MAX_COMPONENT:
        return (x, y + 1, 0)
    if x < MAX_COMPONENT:
        return (x + 1, 0, 0)
    return None


def _predecessor(version):
    x, y, z = version
    if z > 0:
        return (x, y, z - 1)
    if y > 0:
        return (x, y - 1, MAX_COMPONENT)
    if x > 0:
        return (x - 1, MAX_COMPONENT, MAX_COMPONENT)
    return None


def parse_constraint(text):
    """Validate a constraint string and return a tuple of ``(op, version)``.

    The returned versions are canonical tuples.  Raises VersionError for
    malformed, duplicate or unsatisfiable constraints.
    """
    if not isinstance(text, str):
        raise VersionError(
            f"constraint must be a string, got {type(text).__name__}"
        )
    if text == "":
        raise VersionError("constraint must not be empty")
    if any(ch.isspace() for ch in text):
        raise VersionError("constraint must not contain whitespace")
    terms = []
    seen = set()
    for raw_term in text.split(","):
        if raw_term == "":
            raise VersionError("constraint has an empty term")
        match = _TERM_RE.match(raw_term)
        if not match:
            raise VersionError(
                f"invalid constraint term {raw_term!r}: expected one of "
                "=, >, >=, <, <= followed by a full version"
            )
        op, raw_version = match.groups()
        # Reject wildcards/suffixes/partial versions explicitly for a clear reason.
        if any(ch in raw_version for ch in "*xX"):
            raise VersionError(f"wildcards are not allowed in constraint term {raw_term!r}")
        try:
            version = parse_version(raw_version)
        except VersionError as exc:
            raise VersionError(
                f"invalid constraint term {raw_term!r}: {exc}"
            ) from exc
        key = (op, version)
        if key in seen:
            raise VersionError(f"duplicate constraint term {raw_term!r}")
        seen.add(key)
        terms.append((op, version))
    if not terms:
        raise VersionError("constraint must contain at least one term")
    if not _has_solution(terms):
        raise VersionError(f"constraint {text!r} has no solution")
    return tuple(terms)


def _has_solution(terms):
    equalities = {version for op, version in terms if op == "="}
    if len(equalities) > 1:
        return False
    if equalities:
        candidate = next(iter(equalities))
        return all(_term_true(term, candidate) for term in terms)

    candidate = (0, 0, 0)
    for op, version in terms:
        if op == ">=":
            if candidate < version:
                candidate = version
        elif op == ">":
            if candidate <= version:
                nxt = _successor(version)
                if nxt is None:
                    return False
                candidate = nxt
    if candidate is None:
        return False
    if any(part > MAX_COMPONENT for part in candidate):
        return False
    return all(_term_true(term, candidate) for term in terms)


def _term_true(term, version):
    op, bound = term
    if op == "=":
        return version == bound
    if op == ">":
        return version > bound
    if op == ">=":
        return version >= bound
    if op == "<":
        return version < bound
    if op == "<=":
        return version <= bound
    return False


def constraint_satisfied(version, constraint):
    """Return True when ``version`` satisfies a constraint string/terms."""
    if isinstance(version, str):
        parsed = parse_version(version)
    else:
        parsed = parse_version(format_version(version))
    if isinstance(constraint, str):
        terms = parse_constraint(constraint)
    else:
        terms = tuple(constraint)
    return all(_term_true(term, parsed) for term in terms)
