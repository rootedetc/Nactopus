"""Strict, dependency-free YAML subset parser for Nactopus package.yml.

Python 3.10+ standard library only.  Supported syntax:

* Block mappings and block sequences (space indentation only).
* Inline (flow) arrays and maps on a single line, e.g. ``[a, b]`` and
  ``{key: value, ...}``.
* Double-quoted strings (JSON-style escapes) and single-quoted strings
  (``''`` escape).
* Explicit ``true``/``false`` booleans, canonical base-10 integers and
  ``null``.
* Plain string scalars that cannot be mistaken for another YAML scalar
  type.  Unquoted version/number-like values (``1.0.0``, ``44.07.33.32``)
  and YAML 1.1 boolean words (``yes``/``no``/``on``/``off``) are rejected
  and must be quoted.

Unsupported or ambiguous YAML constructs are rejected with a line number:
anchors/aliases, tags, merge keys, directives, document markers, tabs,
duplicate keys, multiline scalars, trailing commas in flow collections and
comments inside quoted strings are handled safely.  Comments beginning
with ``#`` outside quotes are supported.
"""
import re
from pathlib import Path

from .errors import YamlError

__all__ = [
    "YamlError",
    "parse_yaml",
    "load_yaml",
    "parse",
    "load",
    "safe_load",
    "parse_file",
]

_KEY_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_-]*$")
_INT_RE = re.compile(r"^(0|-?[1-9][0-9]*)$")
_NUMERIC_LIKE_RE = re.compile(
    r"^[+-]?(?:(?:[0-9][0-9_]*)(?:\.[0-9_]*)?|\.[0-9][0-9_]*)(?:[eE][+-]?[0-9]+)?$"
)
_DATE_LIKE_RE = re.compile(r"^[0-9]{4}-[0-9]{2}-[0-9]{2}(?:$|[Tt ])")
_AMBIGUOUS_BOOLS = {
    "yes", "Yes", "YES", "no", "No", "NO",
    "on", "On", "ON", "off", "Off", "OFF",
    "y", "Y", "n", "N",
    "True", "TRUE", "False", "FALSE",
    "Null", "NULL", "~",
}
_FLOW_INDICATORS = set("{}[],")
_PLAIN_START_FORBIDDEN = set("{}[]&*!|>%@`\"',#")


class _Line:
    __slots__ = ("indent", "content", "lineno")

    def __init__(self, indent, content, lineno):
        self.indent = indent
        self.content = content
        self.lineno = lineno


def _strip_comment(line):
    out = []
    i = 0
    in_single = False
    in_double = False
    escaped = False

    def quote_allowed():
        # Quotes open a scalar only at a token start (line start, after a
        # mapping colon, sequence dash or flow delimiter), not in the middle
        # of a plain scalar such as "It's fine".
        j = len(out) - 1
        while j >= 0 and out[j] == " ":
            j -= 1
        return j < 0 or out[j] in ":,-[{"

    while i < len(line):
        ch = line[i]
        if in_double:
            out.append(ch)
            if escaped:
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == '"':
                in_double = False
        elif in_single:
            out.append(ch)
            if ch == "'":
                if i + 1 < len(line) and line[i + 1] == "'":
                    out.append("'")
                    i += 1
                else:
                    in_single = False
        else:
            if ch == '"' and quote_allowed():
                in_double = True
                out.append(ch)
            elif ch == "'" and quote_allowed():
                in_single = True
                out.append(ch)
            elif ch == "#" and (i == 0 or line[i - 1] in " \t"):
                break
            else:
                out.append(ch)
        i += 1
    return "".join(out).rstrip()


def _preprocess(text, filename):
    if "\t" in text:
        # Match line number for the failure.
        for lineno, raw in enumerate(text.splitlines(), 1):
            if "\t" in raw:
                raise YamlError(
                    "tab characters are not supported in the strict YAML subset",
                    file=filename, line=lineno,
                )
    if "\x00" in text:
        raise YamlError("NUL bytes are not allowed", file=filename)
    lines = []
    for lineno, raw in enumerate(text.splitlines(), 1):
        if "\r" in raw:
            raise YamlError("bare CR is not allowed", file=filename, line=lineno)
        content_line = _strip_comment(raw)
        if not content_line.strip():
            continue
        leading = content_line[: len(content_line) - len(content_line.lstrip(" "))]
        content = content_line[len(leading):]
        if content.startswith("%"):
            raise YamlError(
                "YAML directives are not supported", file=filename, line=lineno
            )
        if content == "---" or content == "..." or content.startswith("--- ") or content.startswith("... "):
            raise YamlError(
                "document markers are not supported", file=filename, line=lineno
            )
        lines.append(_Line(len(leading), content, lineno))
    if not lines:
        raise YamlError("empty YAML document", file=filename, line=1)
    return lines


def _read_quoted(text, pos, line, filename):
    quote = text[pos]
    start_line = line.lineno
    if quote == "'":
        pos += 1
        chars = []
        while pos < len(text):
            ch = text[pos]
            if ch == "'":
                if pos + 1 < len(text) and text[pos + 1] == "'":
                    chars.append("'")
                    pos += 2
                    continue
                return "".join(chars), pos + 1
            if ord(ch) < 0x20 or ord(ch) == 0x7F:
                raise YamlError(
                    "control character in single-quoted string",
                    file=filename, line=start_line,
                )
            chars.append(ch)
            pos += 1
        raise YamlError(
            "unterminated single-quoted string",
            file=filename, line=start_line,
        )

    # Double-quoted string with JSON-style escapes.
    pos += 1
    chars = []
    escapes = {
        '"': '"', "\\": "\\", "/": "/", "b": "\b",
        "f": "\f", "n": "\n", "r": "\r", "t": "\t",
    }
    while pos < len(text):
        ch = text[pos]
        if ch == '"':
            return "".join(chars), pos + 1
        if ch == "\\":
            pos += 1
            if pos >= len(text):
                raise YamlError(
                    "unterminated escape sequence",
                    file=filename, line=start_line,
                )
            esc = text[pos]
            if esc in escapes:
                chars.append(escapes[esc])
                pos += 1
                continue
            if esc == "u":
                hex_digits = text[pos + 1: pos + 5]
                if len(hex_digits) != 4 or not re.match(r"^[0-9a-fA-F]{4}$", hex_digits):
                    raise YamlError(
                        "invalid \\u escape in double-quoted string",
                        file=filename, line=start_line,
                    )
                code = int(hex_digits, 16)
                pos += 5
                if 0xD800 <= code <= 0xDBFF:
                    # Try to combine a UTF-16 surrogate pair.
                    if text[pos:pos + 2] == "\\u":
                        low_hex = text[pos + 2: pos + 6]
                        if re.match(r"^[0-9a-fA-F]{4}$", low_hex or ""):
                            low = int(low_hex, 16)
                            if 0xDC00 <= low <= 0xDFFF:
                                code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                                pos += 6
                if 0xD800 <= code <= 0xDFFF:
                    raise YamlError(
                        "unpaired UTF-16 surrogate in double-quoted string",
                        file=filename, line=start_line,
                    )
                chars.append(chr(code))
                continue
            raise YamlError(
                f"unsupported escape sequence \\{esc}",
                file=filename, line=start_line,
            )
        if ord(ch) < 0x20 or ord(ch) == 0x7F:
            raise YamlError(
                "raw control character in double-quoted string",
                file=filename, line=start_line,
            )
        chars.append(ch)
        pos += 1
    raise YamlError(
        "unterminated double-quoted string",
        file=filename, line=start_line,
    )


def _parse_plain_scalar(raw, line, filename, *, flow=False):
    if raw != raw.strip(" "):
        raise YamlError(
            "plain scalar has leading or trailing whitespace",
            file=filename, line=line.lineno,
        )
    if raw == "":
        raise YamlError("empty scalar", file=filename, line=line.lineno)
    if any(ord(ch) < 0x20 or ord(ch) == 0x7F for ch in raw):
        raise YamlError(
            "control character in plain scalar", file=filename, line=line.lineno
        )

    if raw == "true":
        return True
    if raw == "false":
        return False
    if raw == "null":
        return None
    if raw in _AMBIGUOUS_BOOLS:
        raise YamlError(
            f"ambiguous scalar {raw!r}: quote strings explicitly and use true/false/null",
            file=filename, line=line.lineno,
        )
    if _INT_RE.match(raw):
        if len(raw) > 20:
            raise YamlError(
                f"integer {raw!r} is too large for the strict YAML subset",
                file=filename, line=line.lineno,
            )
        return int(raw)
    if (
        _NUMERIC_LIKE_RE.match(raw)
        or _DATE_LIKE_RE.match(raw)
        or re.match(r"^[0-9]+(?:\.[0-9]+){1,}$", raw)
        or re.match(
            r"^[+-]?(?:0[xX][0-9a-fA-F_]+|0[oO][0-7_]+|0[bB][01_]+|"
            r"\.(?:inf|Inf|INF|nan|NaN|NAN))$",
            raw,
        )
    ):
        raise YamlError(
            f"ambiguous unquoted scalar {raw!r}: quote it as a string",
            file=filename, line=line.lineno,
        )

    if raw[0] in _PLAIN_START_FORBIDDEN:
        raise YamlError(
            f"unsupported plain scalar starting with {raw[0]!r}: quote it",
            file=filename, line=line.lineno,
        )
    if raw.startswith("- ") or raw.startswith("? ") or raw.startswith(": "):
        raise YamlError(
            "ambiguous plain scalar indicator; quote the value",
            file=filename, line=line.lineno,
        )
    if raw.startswith("<<") and raw.strip() == "<<":
        raise YamlError(
            "merge keys are not supported", file=filename, line=line.lineno
        )
    if " #" in raw:
        raise YamlError(
            "comment indicator inside plain scalar; quote the value",
            file=filename, line=line.lineno,
        )
    if ": " in raw or raw.endswith(":"):
        raise YamlError(
            "colon in plain scalar is ambiguous; quote the value",
            file=filename, line=line.lineno,
        )
    if flow and any(ch in _FLOW_INDICATORS for ch in raw):
        raise YamlError(
            "flow indicator inside plain scalar; quote the value",
            file=filename, line=line.lineno,
        )
    return raw


class _FlowParser:
    def __init__(self, text, line, filename):
        self.text = text
        self.pos = 0
        self.line = line
        self.filename = filename

    def error(self, reason):
        raise YamlError(
            reason, file=self.filename, line=self.line.lineno,
            column=self.pos + 1,
        )

    def skip_spaces(self):
        while self.pos < len(self.text) and self.text[self.pos] == " ":
            self.pos += 1

    def parse(self):
        value = self.parse_value()
        self.skip_spaces()
        if self.pos != len(self.text):
            self.error(
                f"unexpected trailing content in inline value: {self.text[self.pos:]!r}"
            )
        return value

    def parse_value(self):
        self.skip_spaces()
        if self.pos >= len(self.text):
            self.error("expected a value")
        ch = self.text[self.pos]
        if ch == "[":
            return self.parse_list()
        if ch == "{":
            return self.parse_map()
        if ch in "\"'":
            value, end = _read_quoted(self.text, self.pos, self.line, self.filename)
            self.pos = end
            return value
        if ch in "&*!|>%@`":
            self.error(f"unsupported YAML indicator {ch!r}")
        return self.parse_plain()

    def parse_plain(self):
        start = self.pos
        while self.pos < len(self.text) and self.text[self.pos] not in ",]}":
            ch = self.text[self.pos]
            if ch in "[{":
                self.error(f"unquoted flow indicator {ch!r} inside plain scalar")
            self.pos += 1
        token = self.text[start:self.pos].strip(" ")
        if token == "":
            self.error("empty inline value")
        return _parse_plain_scalar(token, self.line, self.filename, flow=True)

    def parse_list(self):
        self.pos += 1
        self.skip_spaces()
        items = []
        if self.pos < len(self.text) and self.text[self.pos] == "]":
            self.pos += 1
            return items
        while True:
            items.append(self.parse_value())
            self.skip_spaces()
            if self.pos >= len(self.text):
                self.error("unterminated inline array")
            ch = self.text[self.pos]
            if ch == ",":
                self.pos += 1
                self.skip_spaces()
                if self.pos < len(self.text) and self.text[self.pos] == "]":
                    self.error("trailing comma in inline array is not supported")
                continue
            if ch == "]":
                self.pos += 1
                return items
            self.error("expected ',' or ']' in inline array")

    def parse_map(self):
        self.pos += 1
        self.skip_spaces()
        mapping = {}
        if self.pos < len(self.text) and self.text[self.pos] == "}":
            self.pos += 1
            return mapping
        while True:
            self.skip_spaces()
            if self.pos >= len(self.text):
                self.error("unterminated inline map")
            if self.text[self.pos] in "\"'":
                key, end = _read_quoted(self.text, self.pos, self.line, self.filename)
                self.pos = end
            else:
                start = self.pos
                while self.pos < len(self.text) and self.text[self.pos] not in ":,}]":
                    self.pos += 1
                key = self.text[start:self.pos].strip(" ")
                if not key or not _KEY_RE.match(key):
                    self.error(f"invalid inline map key {key!r}")
            if not isinstance(key, str):
                self.error("inline map keys must be strings")
            self.skip_spaces()
            if self.pos >= len(self.text) or self.text[self.pos] != ":":
                self.error("expected ':' after inline map key")
            self.pos += 1
            self.skip_spaces()
            if self.pos >= len(self.text) or self.text[self.pos] in ",}":
                self.error(f"missing value for inline map key {key!r}")
            value = self.parse_value()
            if key in mapping:
                self.error(f"duplicate key {key!r} in inline map")
            mapping[key] = value
            self.skip_spaces()
            if self.pos >= len(self.text):
                self.error("unterminated inline map")
            ch = self.text[self.pos]
            if ch == ",":
                self.pos += 1
                self.skip_spaces()
                if self.pos < len(self.text) and self.text[self.pos] == "}":
                    self.error("trailing comma in inline map is not supported")
                continue
            if ch == "}":
                self.pos += 1
                return mapping
            self.error("expected ',' or '}' in inline map")


def _find_mapping_colon(text):
    """Return index of the mapping colon in a block entry, or None."""
    if not text:
        return None
    if text[0] in "\"'":
        try:
            _, end = _read_quoted(text, 0, _Line(0, "", 0), "<yaml>")
        except YamlError:
            return None
        pos = end
        while pos < len(text) and text[pos] == " ":
            pos += 1
        if pos < len(text) and text[pos] == ":":
            if pos + 1 == len(text) or text[pos + 1] == " ":
                return pos
        return None
    if text[0] in "{[":
        return None
    colon = text.find(":")
    if colon <= 0:
        return None
    key = text[:colon]
    if not _KEY_RE.match(key):
        return None
    if colon + 1 < len(text) and text[colon + 1] != " ":
        return None
    return colon


def _split_mapping_entry(text, line, filename):
    colon = _find_mapping_colon(text)
    if colon is None:
        raise YamlError(
            "expected a 'key: value' mapping entry",
            file=filename, line=line.lineno,
        )
    raw_key = text[:colon]
    if raw_key.startswith(("\"", "'")):
        key, end = _read_quoted(text, 0, line, filename)
        if text[end:colon].strip(" ") != "":
            raise YamlError("invalid quoted key", file=filename, line=line.lineno)
        if not isinstance(key, str):
            raise YamlError("mapping keys must be strings", file=filename, line=line.lineno)
    else:
        key = raw_key
        if not _KEY_RE.match(key):
            raise YamlError(
                f"invalid mapping key {key!r}", file=filename, line=line.lineno
            )
    value_text = text[colon + 1:]
    if value_text.startswith(" "):
        value_text = value_text.lstrip(" ")
    elif value_text:
        raise YamlError(
            "expected a space after ':'", file=filename, line=line.lineno
        )
    return key, value_text


def _is_sequence_item(content):
    return content == "-" or content.startswith("- ")


class _Parser:
    def __init__(self, lines, filename):
        self.lines = lines
        self.filename = filename
        self.i = 0

    def error(self, reason, line=None, column=None):
        if line is None:
            line = self.lines[min(self.i, len(self.lines) - 1)]
        raise YamlError(
            reason, file=self.filename, line=line.lineno, column=column
        )

    def parse(self):
        if self.lines[0].indent != 0:
            self.error("document must start at column 1", self.lines[0])
        result = self.parse_node(0)
        if self.i < len(self.lines):
            self.error(
                "unexpected indentation or trailing content",
                self.lines[self.i],
            )
        return result

    def _ensure_no_deeper(self, indent, line):
        if self.i < len(self.lines) and self.lines[self.i].indent > indent:
            self.error(
                "unexpected indentation after scalar value",
                self.lines[self.i],
            )

    def parse_node(self, indent):
        if self.i >= len(self.lines):
            self.error("expected a block node")
        line = self.lines[self.i]
        if line.indent != indent:
            self.error("inconsistent indentation", line)
        if _is_sequence_item(line.content):
            return self.parse_sequence(indent)
        if _find_mapping_colon(line.content) is not None:
            return self.parse_mapping(indent)
        self.i += 1
        value = self.parse_inline(line.content, line)
        self._ensure_no_deeper(indent, line)
        return value

    def parse_inline(self, text, line):
        if text.startswith(("[", "{")):
            return _FlowParser(text, line, self.filename).parse()
        if text.startswith(("\"", "'")):
            value, end = _read_quoted(text, 0, line, self.filename)
            if text[end:].strip(" ") != "":
                raise YamlError(
                    "unexpected content after quoted scalar",
                    file=self.filename, line=line.lineno,
                )
            return value
        return _parse_plain_scalar(text, line, self.filename)

    def parse_sequence(self, indent):
        items = []
        while (
            self.i < len(self.lines)
            and self.lines[self.i].indent == indent
            and _is_sequence_item(self.lines[self.i].content)
        ):
            line = self.lines[self.i]
            raw = line.content[1:]
            if raw == "":
                self.i += 1
                if self.i < len(self.lines) and self.lines[self.i].indent > indent:
                    items.append(self.parse_node(self.lines[self.i].indent))
                else:
                    self.error("empty sequence item is not supported", line)
                continue
            if not raw.startswith(" "):
                self.error("expected a space after '-'", line)
            spaces = len(raw) - len(raw.lstrip(" "))
            rest = raw.lstrip(" ")
            if rest == "":
                self.i += 1
                if self.i < len(self.lines) and self.lines[self.i].indent > indent:
                    items.append(self.parse_node(self.lines[self.i].indent))
                else:
                    self.error("empty sequence item is not supported", line)
                continue
            item_indent = indent + 1 + spaces
            if _find_mapping_colon(rest) is not None:
                self.i += 1
                items.append(
                    self.parse_mapping(
                        item_indent,
                        first=(rest, line),
                        parent_indent=indent,
                    )
                )
            else:
                self.i += 1
                items.append(self.parse_inline(rest, line))
                self._ensure_no_deeper(indent, line)
        if self.i < len(self.lines) and self.lines[self.i].indent > indent:
            self.error("unexpected indentation", self.lines[self.i])
        return items

    def parse_mapping(self, indent, first=None, parent_indent=None):
        mapping = {}
        first_entry = first
        while True:
            if first_entry is not None:
                content, line = first_entry
                first_entry = None
            else:
                if self.i >= len(self.lines):
                    break
                line = self.lines[self.i]
                if line.indent != indent:
                    break
                if _is_sequence_item(line.content):
                    self.error("unexpected sequence item in mapping", line)
                if _find_mapping_colon(line.content) is None:
                    self.error(
                        "expected a 'key: value' mapping entry", line
                    )
                self.i += 1
                content = line.content
            key, value_text = _split_mapping_entry(content, line, self.filename)
            if key in mapping:
                raise YamlError(
                    f"duplicate key {key!r}",
                    file=self.filename, line=line.lineno,
                )
            if value_text == "":
                if self.i < len(self.lines) and self.lines[self.i].indent > indent:
                    value = self.parse_node(self.lines[self.i].indent)
                else:
                    raise YamlError(
                        f"empty value for key {key!r}",
                        file=self.filename, line=line.lineno,
                    )
            else:
                value = self.parse_inline(value_text, line)
                if self.i < len(self.lines) and self.lines[self.i].indent > indent:
                    self.error(
                        "unexpected indentation after scalar value",
                        self.lines[self.i],
                    )
            mapping[key] = value
        if self.i < len(self.lines) and parent_indent is None:
            # parse_mapping at ordinary indent should leave dedented lines
            # to its caller; anything deeper is an error.
            if self.lines[self.i].indent > indent:
                self.error("unexpected indentation", self.lines[self.i])
        elif self.i < len(self.lines) and parent_indent is not None:
            if self.lines[self.i].indent > parent_indent and self.lines[self.i].indent != indent:
                self.error("unexpected indentation", self.lines[self.i])
        return mapping


def parse_yaml(text, filename="<string>"):
    """Parse strict YAML text into Python dict/list/scalar values."""
    if not isinstance(text, str):
        raise TypeError("parse_yaml expects a str")
    lines = _preprocess(text, filename)
    return _Parser(lines, filename).parse()


def load_yaml(path):
    """Read and parse a UTF-8 strict YAML file."""
    p = Path(path)
    try:
        text = p.read_text(encoding="utf-8")
    except OSError as exc:
        raise YamlError(
            f"cannot read file: {exc.strerror or exc}", file=str(p)
        ) from exc
    except UnicodeDecodeError as exc:
        raise YamlError(
            f"file is not valid UTF-8: {exc}", file=str(p)
        ) from exc
    if text.startswith("\ufeff"):
        raise YamlError("UTF-8 BOM is not supported", file=str(p), line=1)
    return parse_yaml(text, filename=str(p))


# Familiar aliases for callers/tests.
parse = parse_yaml
load = load_yaml
safe_load = parse_yaml
parse_file = load_yaml
