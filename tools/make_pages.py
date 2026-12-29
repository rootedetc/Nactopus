"""make_pages.py STOCK-FOLDER OUT-FOLDER [TILE]  - makes the changed Applications page out of the NAC's own file.
   make_pages.py inspect STOCK-FOLDER           - checks stock MD5 and tests connectivity/vehicle/tab placements.

  INTERNET_0006SkinLogic.qml   Applications page: one more tile or tab, "Nactopus", and the Loader its app is shown in.
                               TILE says where: connectivity = last tile of Connectivity,
                               vehicle = last tile of Vehicle Apps,
                               tab = dedicated "Nactopus" tab in a UiKit TabView (default).

Only lines are added, nothing of Peugeot's is changed or removed. Any other stock file than the one of firmware 44.07.33.32 is
refused (checksum). The project itself holds no Peugeot file: the page is made on the PC from the file of the same NAC.
OUT-FOLDER also gets pages.txt, one line per page, for the overlay script:
"<md5 stock> <md5 changed> <place> <name> <program> <unit>".
"""
import difflib
import hashlib
import re
import sys
from pathlib import Path

VALID_TILES = ('connectivity', 'vehicle', 'tab')
_TAB_HINT_RE = re.compile(r'\b(TabView|Tab|tabs|TabBar|tabBar|selectActiveTab|onTabStateChanged)\b')


def add(text, anchor, new, after=True):
    if text.count(anchor) != 1:
        raise SystemExit(f'anchor not found exactly once, nothing written: {anchor.strip()[:60]!r}')
    return text.replace(anchor, anchor + new if after else new + anchor)


LAST_TILE = {
    'vehicle': '''                                    onClicked: {
                                        InternetApi.requestVehicleScreen(InternetApiTypes.PanelLaunch_EcoCoaching)
                                    }
                                }
''',
    'connectivity': '''                                    onClicked: InternetApi.requestBaiduScreen()
                                }
''',
}

LOADER_ANCHOR = '''    }

    onTabStateChanged: helper.selectActiveTab()'''

LOADER_SNIPPET = '''
        // NACTOPUS 2 of 2: own app, loaded on tap, unloaded on close, asleep while another screen is shown
        Loader {
            id: nactopusLoader
            anchors.fill: parent
            active: false
            source: "file:///opt/nactopus/ui/NactopusApp.qml"
            onStatusChanged: if (status === Loader.Error) {
                active = false
                var note = new XMLHttpRequest(); note.open("PUT", "file:///tmp/nactopus/broken"); note.send("NactopusApp.qml")
            }
        }
        Connections {
            target: nactopusLoader.item
            ignoreUnknownSignals: true
            onCloseRequested: nactopusLoader.active = false
        }
        // NACTOPUS 2b: fault-isolated background update prompt notifier
        Loader {
            id: nactopusPromptLoader
            anchors.fill: parent
            asynchronous: true
            active: !nactopusLoader.active
            source: "file:///opt/nactopus/ui/UpdateNotifier.qml"
            onStatusChanged: if (status === Loader.Error) {
                active = false
            }
        }
        Connections {
            target: nactopusPromptLoader.item
            ignoreUnknownSignals: true
            onOpenStoreRequested: nactopusLoader.active = true
        }
        Connections {
            target: screenManager
            ignoreUnknownSignals: true
            onSgnShowing: {
                if (nactopusLoader.item) nactopusLoader.item.shown = true
                if (nactopusPromptLoader.item) nactopusPromptLoader.item.shown = true
            }
            onSgnHiding: {
                if (nactopusLoader.item) nactopusLoader.item.shown = false
                if (nactopusPromptLoader.item) nactopusPromptLoader.item.shown = false
            }
        }
'''


def _scan_qml_tokens(text):
    """Yield (kind, value, start, end) skipping whitespace, // and /* */ comments, and string literals."""
    i, n = 0, len(text)
    while i < n:
        c = text[i]
        if c in ' \t\r\n':
            i += 1
            continue
        if c == '/' and i + 1 < n and text[i + 1] == '/':
            j = text.find('\n', i + 2)
            i = n if j == -1 else j + 1
            continue
        if c == '/' and i + 1 < n and text[i + 1] == '*':
            j = text.find('*/', i + 2)
            i = n if j == -1 else j + 2
            continue
        if c in ('"', "'"):
            quote = c
            i += 1
            while i < n:
                if text[i] == '\\':
                    i += 2
                    continue
                if text[i] == quote:
                    i += 1
                    break
                i += 1
            continue
        if c.isalpha() or c == '_':
            j = i + 1
            while j < n and (text[j].isalnum() or text[j] == '_'):
                j += 1
            yield ('ident', text[i:j], i, j)
            i = j
            continue
        yield ('punct', c, i, i + 1)
        i += 1


def find_tabview_tabs_close(text):
    """Locate the closing ']' of `tabs: [ ... ]` inside a `TabView { ... }` containing at least one `Tab {`.

    Returns (close_index, item_indent, needs_comma) or None if not found.
    """
    tokens = list(_scan_qml_tokens(text))
    total = len(tokens)
    idx = 0
    while idx < total:
        kind, val, _, _ = tokens[idx]
        if kind == 'ident' and val == 'TabView' and idx + 1 < total and tokens[idx + 1][1] == '{':
            # Scan inside this TabView { ... }
            brace_depth = 1
            j = idx + 2
            while j < total and brace_depth > 0:
                tk_kind, tk_val, _, _ = tokens[j]
                if tk_val == '{':
                    brace_depth += 1
                elif tk_val == '}':
                    brace_depth -= 1
                elif (brace_depth == 1 and tk_kind == 'ident' and tk_val == 'tabs'
                      and j + 2 < total and tokens[j + 1][1] == ':' and tokens[j + 2][1] == '['):
                    bdepth = 1
                    k = j + 3
                    has_tab = False
                    last_tab_pos = None
                    while k < total and bdepth > 0:
                        k_kind, k_val, k_start, _ = tokens[k]
                        if k_val == '[':
                            bdepth += 1
                        elif k_val == ']':
                            bdepth -= 1
                            if bdepth == 0:
                                break
                        elif (bdepth == 1 and k_kind == 'ident' and k_val == 'Tab'
                              and k + 1 < total and tokens[k + 1][1] == '{'):
                            has_tab = True
                            last_tab_pos = k_start
                        k += 1
                    if bdepth == 0 and has_tab:
                        close_idx = tokens[k][2]
                        prev_val = tokens[k - 1][1] if k > j + 3 else ''
                        needs_comma = prev_val != ','
                        # Detect indentation from the last Tab { line (fallback: close line + 4 spaces)
                        ref_pos = last_tab_pos if last_tab_pos is not None else close_idx
                        line_start = text.rfind('\n', 0, ref_pos) + 1
                        indent_match = re.match(r'[ \t]*', text[line_start:ref_pos])
                        item_indent = indent_match.group(0) if indent_match else '    '
                        if last_tab_pos is None:
                            item_indent += '    '
                        return close_idx, item_indent, needs_comma
                    j = k
                j += 1
            idx = j
            continue
        idx += 1
    return None


def _add_tab_entry(text):
    found = find_tabview_tabs_close(text)
    if found is None:
        raise SystemExit(
            'tile=tab requires a UiKit TabView { tabs: [ Tab { ... } ] } structure in '
            'INTERNET_0006SkinLogic.qml, which was not found; nothing written. '
            'Run `python3 tools/make_pages.py inspect <stock-folder>` to inspect the stock '
            'file, or use `--tile connectivity` / `--tile vehicle`.'
        )
    close_idx, indent, needs_comma = found
    line_start = text.rfind('\n', 0, close_idx) + 1
    comma_prefix = ', ' if needs_comma else ''
    inner = indent + '    '
    inner2 = inner + '    '
    inner3 = inner2 + '    '
    snippet = (
        f'{indent}// NACTOPUS 1 of 2: own tab (directly embedded)\n'
        f'{indent}{comma_prefix}Tab {{\n'
        f'{inner}name: "Nactopus"\n'
        f'{inner}showTabButton: true\n'
        f'{inner}unloadContentWhenHidden: true\n'
        f'{inner}asynchronousLoading: false\n'
        f'{inner}enableTransitions: false\n'
        f'{inner}contentComponent: Item {{\n'
        f'{inner2}Loader {{\n'
        f'{inner3}id: nactopusTabLoader\n'
        f'{inner3}anchors.fill: parent\n'
        f'{inner3}source: "file:///opt/nactopus/ui/NactopusApp.qml"\n'
        f'{inner3}onLoaded: if (item) item.embedded = true\n'
        f'{inner3}onStatusChanged: if (status === Loader.Error) {{\n'
        f'{inner3}    active = false\n'
        f'{inner3}    var note = new XMLHttpRequest()\n'
        f'{inner3}    note.open("PUT", "file:///tmp/nactopus/broken")\n'
        f'{inner3}    note.send("NactopusApp.qml")\n'
        f'{inner3}}}\n'
        f'{inner2}}}\n'
        f'{inner2}Connections {{\n'
        f'{inner3}target: screenManager\n'
        f'{inner3}ignoreUnknownSignals: true\n'
        f'{inner3}onSgnShowing: if (nactopusTabLoader.item) nactopusTabLoader.item.shown = true\n'
        f'{inner3}onSgnHiding: if (nactopusTabLoader.item) nactopusTabLoader.item.shown = false\n'
        f'{inner2}}}\n'
        f'{inner}}}\n'
        f'{indent}}}\n'
    )
    return text[:line_start] + snippet + text[line_start:]


def applications(text, tile):
    if tile == 'tab':
        text = _add_tab_entry(text)
    elif tile in LAST_TILE:
        text = add(text, LAST_TILE[tile], '''
                                // NACTOPUS 1 of 2: own tile
                                TwoToneButton {
                                    directSource: "file:///opt/nactopus/ui/icons/nactopus"
                                    text: "Nactopus"
                                    onClicked: nactopusLoader.active = true
                                }
''')
    else:
        raise SystemExit(f'tile={tile}: it can be connectivity, vehicle, or tab, nothing written')
    return add(text, LOADER_ANCHOR, LOADER_SNIPPET, after=False)


PAGES = (
    (
        '0a06510926c00a3d4c36e57f58a03e47',
        'Conn/Internet/qml/InternetHMILib/INTERNET_0006SkinLogic.qml',
        applications,
        'InternetApplication',
        'ovip-sys-conn-internet-app',
    ),
)


def inspect_stock(text):
    """Inspect a stock Applications QML page for connectivity, vehicle, and tab compatibility."""
    placements = {}
    for tile in VALID_TILES:
        try:
            new = applications(text, tile)
            diff = [
                x for x in difflib.unified_diff(text.splitlines(), new.splitlines(), lineterm='', n=0)
                if x[:3] not in ('+++', '---')
            ]
            added = sum(x[0] == '+' for x in diff)
            removed = sum(x[0] == '-' for x in diff)
            if removed:
                placements[tile] = {
                    'ok': False,
                    'added': added,
                    'removed': removed,
                    'error': f'{removed} lines would be removed',
                }
            else:
                placements[tile] = {'ok': True, 'added': added, 'removed': 0, 'error': None}
        except SystemExit as exc:
            placements[tile] = {'ok': False, 'added': 0, 'removed': 0, 'error': str(exc)}

    tab_lines = []
    for lineno, line in enumerate(text.splitlines(), 1):
        if _TAB_HINT_RE.search(line):
            tab_lines.append((lineno, line))

    return {
        'placements': placements,
        'tab_lines': tab_lines,
        'has_tabview': find_tabview_tabs_close(text) is not None,
    }


def format_inspect_report(name, data, expected_md5):
    digest = hashlib.md5(data).hexdigest()
    md5_ok = digest == expected_md5
    text = data.decode('utf-8', 'replace').replace('\r\n', '\n')
    info = inspect_stock(text)
    lines = [
        f'{name}: MD5 {digest} ({"OK: firmware 44.07.33.32" if md5_ok else f"MISMATCH: expected {expected_md5}"})',
        'Placements:',
    ]
    for tile in VALID_TILES:
        res = info['placements'][tile]
        if res['ok']:
            lines.append(f'  {tile:12s} OK (+{res["added"]} lines, 0 removed)')
        else:
            lines.append(f'  {tile:12s} FAIL ({res["error"]})')
    lines.append('Detected tab / selectActiveTab lines:')
    if info['tab_lines']:
        for lineno, line in info['tab_lines'][:40]:
            lines.append(f'  L{lineno}: {line.rstrip()}')
        if len(info['tab_lines']) > 40:
            lines.append(f'  ... ({len(info["tab_lines"]) - 40} more)')
    else:
        lines.append('  (none)')
    return md5_ok, info, '\n'.join(lines)


def make(old, tile='tab'):
    """old = {file name: bytes of the NAC's own page}. Returns ({file name: bytes}, text of pages.txt, [what was added])."""
    made, lines, said = {}, [], []
    tile = tile or 'tab'
    if tile not in VALID_TILES:
        raise SystemExit(f'tile={tile}: it can be connectivity, vehicle, or tab, nothing written')
    for md5, place, change, program, unit in PAGES:
        name = place.rsplit('/', 1)[1]
        if hashlib.md5(old[name]).hexdigest() != md5:
            raise SystemExit(f'{name}: not the file of firmware 44.07.33.32, nothing written')
        end = '\r\n' if b'\r\n' in old[name] else '\n'
        text = old[name].decode('utf-8').replace('\r\n', '\n')
        new = change(text, tile)
        diff = [x for x in difflib.unified_diff(text.splitlines(), new.splitlines(), lineterm='', n=0) if x[:3] not in ('+++', '---')]
        gone = sum(x[0] == '-' for x in diff)
        if gone:
            raise SystemExit(f'{name}: {gone} lines would be removed, nothing written')
        made[name] = new.replace('\n', end).encode('utf-8')
        lines.append(f'{md5} {hashlib.md5(made[name]).hexdigest()} {place} {name} {program} {unit}\n')
        said.append(f"{name}: {sum(x[0] == '+' for x in diff)} lines added, 0 removed")
    return made, ''.join(lines), said


def _load_stock_bytes(stock_dir, place):
    stock = Path(stock_dir)
    name = place.rsplit('/', 1)[1]
    candidate = stock / name if (stock / name).exists() else stock / place
    return name, candidate.read_bytes()


if __name__ == '__main__':
    if len(sys.argv) >= 3 and sys.argv[1] == 'inspect':
        stock = Path(sys.argv[2])
        all_ok = True
        for md5, place, *_ in PAGES:
            name, data = _load_stock_bytes(stock, place)
            md5_ok, _, report = format_inspect_report(name, data, md5)
            print(report)
            if not md5_ok:
                all_ok = False
        sys.exit(0 if all_ok else 1)
    if len(sys.argv) < 3:
        raise SystemExit(
            'Usage: make_pages.py STOCK-FOLDER OUT-FOLDER [connectivity|vehicle|tab]\n'
            '       make_pages.py inspect STOCK-FOLDER'
        )
    stock, out = Path(sys.argv[1]), Path(sys.argv[2])
    tile = (sys.argv[3:4] or ['tab'])[0]
    old = {}
    for _, place, *_ in PAGES:
        name, data = _load_stock_bytes(stock, place)
        old[name] = data
    made, listing, said = make(old, tile)
    out.mkdir(parents=True, exist_ok=True)
    for name, data in made.items():
        (out / name).write_bytes(data)
    (out / 'pages.txt').write_bytes(listing.encode('ascii'))
    print('\n'.join(said))
