# Nactopus transaction resolver (jq >= 1.5).
# Input: one JSON object describing the operation, device, installed manifests
# and the current catalog candidates (optional fields omitted in manifests are
# defaulted here only after callers have verified catalog/manifest parity).
# Output: {ok:true,code:"ok",message:"",data:{steps,requires_reboot,warnings,...}}
# or {ok:false,code,message,data:{blocking_id,required,available,remedy,...}}.

def maxver: 2147483647;
def valid_id:
    type == "string" and test("^[a-z][a-z0-9_]{0,63}\\z");
def is_canon_num:
    type == "string" and test("^(0|[1-9][0-9]*)\\z") and (tonumber <= maxver);
def valid_ver:
    type == "string" and
    test("^(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\z") and
    (split(".") | all(is_canon_num));
def vparts: split(".") | map(tonumber);
def vcmp($a; $b):
    ($a | vparts) as $x | ($b | vparts) as $y |
    if $x[0] < $y[0] then -1 elif $x[0] > $y[0] then 1
    elif $x[1] < $y[1] then -1 elif $x[1] > $y[1] then 1
    elif $x[2] < $y[2] then -1 elif $x[2] > $y[2] then 1
    else 0 end;
def vnext:
    (vparts) as $p |
    if $p[2] < maxver then "\($p[0]).\($p[1]).\($p[2] + 1)"
    elif $p[1] < maxver then "\($p[0]).\($p[1] + 1).0"
    elif $p[0] < maxver then "\($p[0] + 1).0.0"
    else null end;
def vprev:
    (vparts) as $p |
    if $p[2] > 0 then "\($p[0]).\($p[1]).\($p[2] - 1)"
    elif $p[1] > 0 then "\($p[0]).\($p[1] - 1).\(maxver)"
    elif $p[0] > 0 then "\($p[0] - 1).\(maxver).\(maxver)"
    else null end;

def parse_term:
    ([try (capture("^(?<op>>=|<=|=|>|<)(?<ver>[0-9]+\\.[0-9]+\\.[0-9]+)\\z")) catch null] | .[0]) as $m |
    if $m == null then null else {op: $m.op, ver: $m.ver} end;
def term_bounds($t):
    if $t.op == "=" then {lo: $t.ver, hi: $t.ver}
    elif $t.op == ">=" then {lo: $t.ver, hi: null}
    elif $t.op == ">" then ($t.ver | vnext) as $n |
        if $n == null then null else {lo: $n, hi: null} end
    elif $t.op == "<=" then {lo: null, hi: $t.ver}
    elif $t.op == "<" then ($t.ver | vprev) as $p |
        if $p == null then null else {lo: null, hi: $p} end
    else null end;
def valid_constraint:
    if (type == "string" and length > 0 and test("^[0-9.,<>=]+\\z")) then
        (split(",")) as $raw |
        [$raw[] | parse_term] as $terms |
        if ($raw | length) == 0 then false
        elif ([$terms[] | select(. == null)] | length) > 0 then false
        elif ((all($terms[]; .ver | valid_ver)) | not) then false
        elif ($raw | unique | length) != ($raw | length) then false
        else
            [$terms[] | term_bounds(.)] as $bs |
            if ([$bs[] | select(. == null)] | length) > 0 then false
            else
                (reduce $bs[] as $b (
                    {lo: "0.0.0", hi: "2147483647.2147483647.2147483647"};
                    .lo = (if $b.lo != null and vcmp($b.lo; .lo) > 0 then $b.lo else .lo end) |
                    .hi = (if $b.hi != null and vcmp($b.hi; .hi) < 0 then $b.hi else .hi end)
                ) | vcmp(.lo; .hi) <= 0)
            end
        end
    else false end;
def satisfies($c; $v):
    if (($v | valid_ver) and ($c | valid_constraint)) then
        (($c | split(",")) | map(
            parse_term as $t |
            if $t.op == "=" then vcmp($v; $t.ver) == 0
            elif $t.op == ">" then vcmp($v; $t.ver) > 0
            elif $t.op == ">=" then vcmp($v; $t.ver) >= 0
            elif $t.op == "<" then vcmp($v; $t.ver) < 0
            elif $t.op == "<=" then vcmp($v; $t.ver) <= 0
            else false end
        ) | all) 
    else false end;

def valid_entrypoint:
    type == "string" and length > 0 and length <= 255 and
    test("^payload/([A-Za-z0-9._+-]+/)*[A-Za-z0-9._+-]+\\.qml\\z") and
    (test("[[:cntrl:]]") | not) and
    (split("/") | all(.[]; length > 0 and . != "." and . != ".."));
def valid_depends($self):
    type == "array" and
    all(.[];
        type == "object" and
        ((keys | sort) == ["id", "version"]) and
        (.id | valid_id) and
        (.id != $self) and
        (.version | valid_constraint)) and
    ((map(.id)) as $ids | ($ids | length) == ($ids | unique | length));
def valid_lockstep($self; $dep_ids):
    type == "array" and
    all(.[]; (type == "string") and valid_id and . != $self) and
    ((length) == (unique | length)) and
    all(.[]; . as $l | ($dep_ids | index($l)) != null);
def pkg_optional_errors($p):
    ($p.id // null) as $id |
    ($p.depends // []) as $deps |
    [
        (if (($p | has("id")) and (($p.id | valid_id) | not)) then {field: "id", reason: "invalid package id"} else empty end),
        (if (($p | has("version")) and (($p.version | valid_ver) | not)) then {field: "version", reason: "invalid version"} else empty end),
        (if (($p | has("category")) and (($p.category | type) != "string")) then {field: "category", reason: "invalid category"} else empty end),
        (if (($p | has("entrypoint")) and ($p.entrypoint != null)) then
            (if (($p.entrypoint | valid_entrypoint) | not) then {field: "entrypoint", reason: "must be a regular .qml path below payload/"}
             elif (($p | has("category")) and $p.category != "app") then {field: "entrypoint", reason: "entrypoint is only allowed for apps"}
             else empty end)
         else empty end),
        (if ($p | has("depends")) then
            (if (($p.depends | valid_depends($id)) | not) then {field: "depends", reason: "invalid dependency array or constraints"} else empty end)
         else empty end),
        (if ($p | has("lockstep")) then
            (if (($p.lockstep | valid_lockstep($id; ($deps | if type == "array" then map(.id // empty) else [] end))) | not)
             then {field: "lockstep", reason: "lockstep must list unique direct dependency ids"} else empty end)
         else empty end),
        (if ($p | has("min_manager") and (($p.min_manager | valid_ver) | not)) then {field: "min_manager", reason: "invalid manager version floor"} else empty end)
    ];
def optional_ok($p): (pkg_optional_errors($p) | length) == 0;

def pkg_err($code; $message; $data):
    {ok: false, code: $code, message: $message,
     data: ($data +
        {blocking_id: ($data.blocking_id // null),
         required: ($data.required // null),
         available: ($data.available // []),
         remedy: ($data.remedy // "")})};

def valid_setting_value($c; $v):
    if ($c | type) != "object" then false
    elif $c.type == "toggle" then ($v | type) == "boolean"
    elif $c.type == "slider" then
        ($c.min | type) == "number" and ($c.min | floor) == $c.min and
        ($c.max | type) == "number" and ($c.max | floor) == $c.max and
        ($c.step | type) == "number" and ($c.step | floor) == $c.step and
        $c.step > 0 and $c.min <= $c.max and
        ($v | type) == "number" and ($v | floor) == $v and
        $v >= $c.min and $v <= $c.max and
        ((($v - $c.min) % $c.step) == 0)
    elif $c.type == "select" then
        ($c.options | type) == "array" and ($c.options | length) > 0 and
        ($c.options | all(type == "string" and length > 0)) and
        ($c.options | unique | length) == ($c.options | length) and
        ($v | type) == "string" and (($c.options | index($v)) != null)
    else false end;
def setting_reset_keys($oldcfg; $schema):
    ($schema | if type == "array" then map(select(type == "object" and (.key | type) == "string")) | map({(.key): .}) | add // {} else {} end) as $s |
    ($oldcfg | if type == "object" then . else {} end) as $cfg |
    [$cfg | keys[] as $k |
        select(($s | has($k)) | not or (valid_setting_value($s[$k]; $cfg[$k]) | not)) | $k] | sort;

def normalize_pkg($p; $src):
    $p + {
        source_id: ($p.source_id // $src),
        depends: ($p.depends // []),
        lockstep: ($p.lockstep // []),
        min_manager: ($p.min_manager // "0.0.0"),
        conflicts: ($p.conflicts // []),
        firmware: ($p.firmware // []),
        hardware: ($p.hardware // []),
        requires_reboot: ($p.requires_reboot == true),
        category: ($p.category // "utility"),
        settings_schema: ($p.settings_schema // []),
        settings_values: ($p.settings_values // {}),
        entrypoint: ($p.entrypoint // null)
    };

# Validate mode shared with the package engine (no id/version required).
def validate_mode($p):
    if (pkg_optional_errors($p) | length) == 0 then
        {ok: true, code: "ok", message: "",
         data: {package: {entrypoint: ($p.entrypoint // null),
                          depends: ($p.depends // []),
                          lockstep: ($p.lockstep // []),
                          min_manager: ($p.min_manager // "0.0.0")}}}
    else
        (pkg_optional_errors($p)[0]) as $e |
        pkg_err("invalid_manifest"; "Invalid manifest field \($e.field): \($e.reason)";
                {blocking_id: ($p.id // null), required: null, available: [],
                 remedy: "Fix manifest field \($e.field) and rebuild the package.", field: $e.field})
    end;

# ---------------------------------------------------------------------------
# Solver state helpers
# ---------------------------------------------------------------------------

def constraint_text($cs):
    ($cs | map(.constraint) | unique | join(","));

def cflag($c; $k; $default):
    if ($c | has($k)) then $c[$k] else $default end;
def selectable_candidate($c):
    ($c.example != true) and
    ((cflag($c; "source_enabled"; true)) == true) and
    ((cflag($c; "source_stale"; false)) != true) and
    ((cflag($c; "source_key_changed"; false)) != true) and
    ((cflag($c; "source_install_allowed"; false)) == true);

def candidate_unavailable_reason($c):
    if $c.example == true then "example package is display-only"
    elif (cflag($c; "source_enabled"; true)) != true then "source is disabled"
    elif (cflag($c; "source_stale"; false)) == true then "source cache is stale"
    elif (cflag($c; "source_key_changed"; false)) == true then "source publisher key changed; re-enrollment is required"
    elif (cflag($c; "source_install_allowed"; false)) != true then "source is unapproved/unsigned or unpinned (browse-only)"
    else "candidate unavailable" end;

def source_choice_error($id; $constraints; $cand; $inst):
    if $cand != null and (selectable_candidate($cand) | not) then
        pkg_err("source_unverified"; "Candidate for \($id) is not installable: \(candidate_unavailable_reason($cand))";
            {blocking_id: $id, required: constraint_text($constraints),
             available: ($cand.version | if . == null then [] else [.] end),
             remedy: "Use a verified signed source for \($id), add its pinned publisher key, or explicitly approve the unsigned source."})
    elif $inst != null and $inst.source_id != ($constraints[0].source_id // $inst.source_id) then
        pkg_err("source_conflict"; "Package \($id) is installed from source \($inst.source_id), but this operation requires source \($constraints[0].source_id)";
            {blocking_id: $id, required: $constraints[0].source_id,
             available: [$inst.source_id], remedy: "Keep dependencies within one source or reinstall \($id) from the required source."})
    else
        pkg_err("missing_version"; "No version of \($id) satisfies \(constraint_text($constraints) // "the required constraint")";
            {blocking_id: $id, required: constraint_text($constraints),
             available: ([] + (if $inst != null then [$inst.version] else [] end) + (if $cand != null then [$cand.version] else [] end)) | unique,
             remedy: "Publish or enable a source with a compatible version of \($id)."})
    end;

def choices_for($st; $id):
    ([ $st.constraints[] | select(.id == $id) ]) as $cs |
    ($st.installed[$id]) as $inst |
    ($st.by_source_id[$id] // {}) as $cands |
    (if ($cs | length) > 0 then [ $cs[].source_id ] | unique else [] end) as $csrc |
    (if ($csrc | length) > 1 then
        {ok: false, error: pkg_err("cross_source_collision"; "Package \($id) is required from multiple sources: \($csrc | join(", "))";
            {blocking_id: $id, required: ($cs | map(.constraint) | unique | join(",")),
             available: ($csrc + ($inst | if . != null then [.source_id] else [] end)),
             remedy: "Disable or remove the competing source so \($id) resolves from one source."})}
     elif ($inst != null and ($csrc | length) == 1 and $csrc[0] != $inst.source_id) then
        {ok: false, error: pkg_err("source_conflict"; "Package \($id) is installed from source \($inst.source_id), but this operation requires source \($csrc[0])";
            {blocking_id: $id, required: $csrc[0], available: [$inst.source_id],
             remedy: "Keep dependencies within one source or reinstall \($id) from the required source."})}
     else
        ($st.forced[$id]) as $forced |
        (if $forced != null then
            ($forced.source_id) as $want |
            ($cands[$want]) as $cand |
            (if $forced.mode == "installed" then
                if $inst != null and $inst.source_id == $want then
                    {ok: true, choices: [{id: $id, version: $inst.version, source_id: $want,
                        origin: "installed", changed: false, manifest: $inst, raw: $inst}]}
                else
                    {ok: false, error: pkg_err("missing_version"; "Installed package \($id) is unavailable";
                        {blocking_id: $id, required: $forced.required, available: [], remedy: "Reinstall \($id) from source \($want)."})}
                end
             else
                if $cand == null then
                    {ok: false, error: pkg_err("missing_version"; "Package \($id) \($forced.required) is not available in source \($want)";
                        {blocking_id: $id, required: $forced.required,
                         available: ([$inst.version] | if $inst != null then . else [] end),
                         remedy: "Update source \($want) to publish \($id) \($forced.required)."})}
                elif (selectable_candidate($cand) | not) then
                    {ok: false, error: source_choice_error($id; $cs; $cand; $inst)}
                elif (($forced.version != null) and ($cand.version != $forced.version)) then
                    {ok: false, error: pkg_err("missing_version"; "Required version \($forced.version) of \($id) is not the current candidate (\($cand.version))";
                        {blocking_id: $id, required: $forced.version, available: [$cand.version],
                         remedy: "Publish \($id) \($forced.version) in source \($want) and replan."})}
                else
                    {ok: true, choices: [{id: $id, version: $cand.version, source_id: $want,
                        origin: "candidate", changed: ($inst == null or $inst.version != $cand.version),
                        manifest: ($cand | normalize_pkg(.; $want)), raw: $cand}]}
                end
             end)
         else
            (if ($csrc | length) == 1 then $csrc[0]
             elif $inst != null then $inst.source_id
             elif (($cands | keys) | length) == 1 then (($cands | keys)[0])
             elif (($cands | keys) | length) > 1 then
                "AMBIGUOUS:" + (($cands | keys | sort) | join(","))
             else null end) as $want |
            (if ($want != null and ($want | startswith("AMBIGUOUS:"))) then
                {ok: false, error: pkg_err("cross_source_collision"; "Package \($id) exists in multiple sources; specify a source";
                    {blocking_id: $id, required: constraint_text($cs),
                     available: ($want | split(":")[1] | split(",")),
                     remedy: "Disable competing sources or select \($id) from an explicit source."})}
             elif $want == null then
                {ok: false, error: pkg_err("missing_version"; "Package \($id) is not available";
                    {blocking_id: $id, required: constraint_text($cs), available: [],
                     remedy: "Enable or add a source containing \($id)."})}
             else
                ($cands[$want]) as $cand |
                (if $inst != null and $inst.source_id == $want then
                    [ {id: $id, version: $inst.version, source_id: $want,
                       origin: "installed", changed: false, manifest: $inst, raw: $inst} ]
                 else [] end) as $inst_opts |
                (if $cand != null and (($inst == null) or ($inst.source_id != $want) or ($inst.version != $cand.version)) then
                    [ {id: $id, version: $cand.version, source_id: $want,
                       origin: "candidate", changed: ($inst == null or $inst.version != $cand.version),
                       manifest: ($cand | normalize_pkg(.; $want)), raw: $cand} ]
                 else [] end) as $cand_opts |
                ([ $inst_opts[], $cand_opts[] ]) as $choices |
                if ($choices | length) > 0 then
                    {ok: true, choices: $choices}
                elif $cand != null then
                    {ok: false, error: source_choice_error($id; $cs; $cand; $inst)}
                else
                    {ok: false, error: source_choice_error($id; $cs; $cand; $inst)}
                end
             end)
         end)
     end);

def validate_choice($st; $id; $choice):
    ([ $st.constraints[] | select(.id == $id) ]) as $cs |
    if ($choice.origin == "candidate") then
        selectable_candidate($choice.raw) as $usable |
        if ($usable | not) then
            pkg_err("source_unverified"; "Candidate for \($id) is not installable: \(candidate_unavailable_reason($choice.raw))";
                {blocking_id: $id, required: constraint_text($cs), available: [$choice.version],
                 remedy: "Use a verified signed source for \($id) or explicitly approve the unsigned source."})
        elif (optional_ok($choice.raw) | not) then
            (pkg_optional_errors($choice.raw)[0]) as $e |
            pkg_err("invalid_manifest"; "Invalid manifest field \($e.field): \($e.reason)";
                {blocking_id: $id, required: null, available: [$choice.version],
                 remedy: "Fix manifest field \($e.field)."})
        elif (($choice.raw.version | valid_ver) | not) then
            pkg_err("invalid_manifest"; "Invalid version for \($id)";
                {blocking_id: $id, required: constraint_text($cs), available: [], remedy: "Fix package version."})
        elif (($choice.raw.firmware | type) == "array") and
             (($choice.raw.firmware | length) > 0 and ($choice.raw.firmware | index($st.firmware)) == null) then
            pkg_err("firmware_incompatible"; "Package \($id) is not compatible with firmware \($st.firmware)";
                {blocking_id: $id, required: $st.firmware, available: $choice.raw.firmware,
                 remedy: "Use a release built for firmware \($st.firmware)."})
        elif (($choice.raw.hardware // []) | length) > 0 and
             ((($st.hardware // []) | length) == 0 or
              (($choice.raw.hardware // []) | all(. as $t | (($st.hardware // []) | index($t)) == null))) then
            pkg_err("hardware_incompatible"; "Package \($id) requires hardware \($choice.raw.hardware | join(", "))";
                {blocking_id: $id, required: ($choice.raw.hardware | join(",")),
                 available: ($st.hardware // []),
                 remedy: "No detected hardware tag matches; this restricted package cannot be installed here."})
        elif vcmp($choice.manifest.min_manager; $st.manager_version) > 0 then
            pkg_err("manager_too_old"; "Package \($id) requires Nactopus manager \($choice.manifest.min_manager) or newer";
                {blocking_id: $id, required: $choice.manifest.min_manager,
                 available: [$st.manager_version],
                 remedy: "Update the Nactopus manager to \($choice.manifest.min_manager) or newer, restart it, and replan."})
        elif ($st.installed[$id] != null and vcmp($choice.version; $st.installed[$id].version) < 0) then
            pkg_err("implicit_downgrade"; "\($id) \($choice.version) would downgrade installed \($st.installed[$id].version)";
                {blocking_id: $id, required: constraint_text($cs),
                 available: [$st.installed[$id].version, $choice.version],
                 remedy: "Publish a non-downgrade version of \($id) satisfying the constraint."})
        elif ((all($cs[]; satisfies(.constraint; $choice.version))) | not) then
            pkg_err("missing_version"; "No version of \($id) satisfies \(constraint_text($cs))";
                {blocking_id: $id, required: constraint_text($cs),
                 available: ([$choice.version] + ($st.installed[$id] | if . != null then [.version] else [] end)) | unique,
                 remedy: "Publish or enable a compatible version of \($id)."})
        else
            # Either-direction conflict with a selected package.
            ([ $st.sel | to_entries[] |
               select(.key != $id and .value.changed == true or $choice.changed == true) |
               select(.key != $id) |
               .value as $other |
               select((($choice.manifest.conflicts // []) | index($other.id)) != null or
                      (($other.manifest.conflicts // []) | index($id)) != null) |
               .key ] | sort | .[0]) as $conflict |
            if $conflict != null then
                pkg_err("conflict"; "Package \($id) conflicts with \($conflict)";
                    {blocking_id: $id, required: null,
                     available: ([$choice.version] + ($st.sel[$conflict] | if . != null then [.version] else [] end)),
                     remedy: "Disable or remove \($conflict) explicitly before installing \($id).", conflict_with: $conflict})
            else
                # Add constraints from this manifest and validate constraints on
                # already-selected packages.
                (reduce ($choice.manifest.depends // [])[] as $d (
                    $st;
                    .constraints += [{id: $d.id, constraint: $d.version, source_id: $choice.source_id, from: $id, kind: "depends"}] |
                    .required = ((.required + [$d.id]) | unique)
                )) as $st1 |
                (reduce ($choice.manifest.lockstep // [])[] as $l (
                    $st1;
                    .constraints += [{id: $l, constraint: ("=" + $choice.version), source_id: $choice.source_id, from: $id, kind: "lockstep"}] |
                    .required = ((.required + [$l]) | unique)
                )) as $st2 |
                ([ $st2.constraints[] |
                   select($st2.sel[.id] != null) |
                   select(satisfies(.constraint; $st2.sel[.id].version) | not) ]) as $bad |
                if ($bad | length) > 0 then
                    ($bad[0]) as $b |
                    (if ($b.kind == "lockstep") then
                        pkg_err("lockstep_violation"; "Lockstep package \($b.id) must match version required by \($b.from) (\($b.constraint))";
                            {blocking_id: $b.id, required: $b.constraint,
                             available: [$st2.sel[$b.id].version],
                             remedy: "Publish a matching \($b.id) version and replan the lockstep bundle."})
                     else
                        pkg_err("missing_version"; "Package \($b.id) \($st2.sel[$b.id].version) does not satisfy \($b.constraint) required by \($b.from)";
                            {blocking_id: $b.id, required: $b.constraint,
                             available: [$st2.sel[$b.id].version],
                             remedy: "Publish or enable a compatible \($b.id) version."})
                     end)
                else
                    {ok: true, state: ($st2 | .sel[$id] = $choice | .changed = ((.changed + (if $choice.changed then [$id] else [] end)) | unique))}
                end
            end
        end
    else
        # Installed package choice: still enforce constraints and conflicts with
        # changed packages, but no compatibility re-check (offline management).
        if ((all($cs[]; satisfies(.constraint; $choice.version))) | not) then
            (($st.by_source_id[$id][$choice.source_id].version) // null) as $cv |
            pkg_err("missing_version"; "No version of \($id) satisfies \(constraint_text($cs))";
                {blocking_id: $id, required: constraint_text($cs),
                 available: (([$choice.version] + (if $cv != null then [$cv] else [] end)) | unique),
                 remedy: "Publish or enable a compatible version of \($id)."})
        else
            ([ $st.sel | to_entries[] |
               select(.key != $id and .value.changed == true) |
               .value as $other |
               select((($choice.manifest.conflicts // []) | index($other.id)) != null or
                      (($other.manifest.conflicts // []) | index($id)) != null) |
               .key ] | sort | .[0]) as $conflict |
            if $conflict != null then
                pkg_err("conflict"; "Package \($id) conflicts with \($conflict)";
                    {blocking_id: $id, required: null, available: [$choice.version, $st.sel[$conflict].version],
                     remedy: "Disable or remove \($conflict) explicitly before changing \($id).", conflict_with: $conflict})
            else
                (reduce ($choice.manifest.depends // [])[] as $d (
                    $st;
                    .constraints += [{id: $d.id, constraint: $d.version, source_id: $choice.source_id, from: $id, kind: "depends"}] |
                    .required = ((.required + [$d.id]) | unique)
                )) as $st1 |
                (reduce ($choice.manifest.lockstep // [])[] as $l (
                    $st1;
                    .constraints += [{id: $l, constraint: ("=" + $choice.version), source_id: $choice.source_id, from: $id, kind: "lockstep"}] |
                    .required = ((.required + [$l]) | unique)
                )) as $st2 |
                ([ $st2.constraints[] |
                   select($st2.sel[.id] != null) |
                   select(satisfies(.constraint; $st2.sel[.id].version) | not) ]) as $bad |
                if ($bad | length) > 0 then
                    ($bad[0]) as $b |
                    pkg_err("missing_version"; "Package \($b.id) does not satisfy \($b.constraint) required by \($b.from)";
                        {blocking_id: $b.id, required: $b.constraint,
                         available: [$st2.sel[$b.id].version],
                         remedy: "Publish or enable a compatible \($b.id) version."})
                else
                    {ok: true, state: ($st2 | .sel[$id] = $choice
                        | .changed = ((.changed + (if $choice.changed then [$id] else [] end)) | unique))}
                end
            end
        end
    end;

def kahn_result($sel):
    def ready($remaining):
        [ $remaining[] as $id |
          select(all(($sel[$id].manifest.depends // [])[];
              (.id as $d | (($remaining | index($d)) == null) or ($d == $id)))) |
          $id ] | sort;
    def loop($remaining; $out):
        if ($remaining | length) == 0 then {order: $out, remaining: []}
        else
            (ready($remaining)) as $r |
            if ($r | length) == 0 then {order: $out, remaining: ($remaining | sort)}
            else ($r[0]) as $n |
                loop(($remaining | map(select(. != $n))); ($out + [$n]))
            end
        end;
    loop(($sel | keys | sort); []);
def selected_order($sel): (kahn_result($sel).order);
def find_cycle($sel):
    (kahn_result($sel).remaining) as $rem |
    if ($rem | length) == 0 then null
    else
        def walk($node; $path):
            ([ ($sel[$node].manifest.depends // [])[] | .id |
               select(($rem | index(.)) != null) ] | sort) as $nexts |
            if ($nexts | length) == 0 then null
            else
                ($nexts[0]) as $n |
                if ($path | index($n)) != null then ($path + [$n])
                else walk($n; ($path + [$n])) end
            end;
        ($rem[0]) as $start |
        (walk($start; [$start])) // [$start]
    end;
def solve($st):
    def try_choices($st0; $id0; $choices; $first_err):
        if ($choices | length) == 0 then
            {ok: false, error: $first_err}
        else
            ($choices[0]) as $c |
            (validate_choice($st0; $id0; $c)) as $res |
            if $res.ok == true then
                (solve($res.state)) as $r |
                if $r.ok == true then $r
                else try_choices($st0; $id0; $choices[1:]; ($first_err // $r.error)) end
            else
                try_choices($st0; $id0; $choices[1:]; ($first_err // ($res.error // $res)))
            end
        end;
    ([ $st.required[] | select($st.sel[.] == null) ] | sort) as $unresolved |
    if ($unresolved | length) == 0 then
        (find_cycle($st.sel)) as $cyc |
        if $cyc != null then
            {ok: false, error: pkg_err("dependency_cycle"; "Dependency cycle: \($cyc | join(" -> "))";
                {blocking_id: $cyc[0], required: null, available: [], remedy: "Remove the dependency cycle from the affected packages.", path: $cyc})}
        else
            {ok: true, state: $st}
        end
    else
        ($unresolved[0]) as $id |
        (choices_for($st; $id)) as $ch |
        if $ch.ok == false then {ok: false, error: $ch.error}
        else try_choices($st; $id; $ch.choices; null) end
    end;

def reason_for($sel; $installed; $forced; $operation; $id):
    ($forced[$id]) as $f |
    ($sel[$id].manifest) as $m |
    ([ $sel | to_entries[] |
       select(.key != $id and .value.changed == true) |
       .key as $k | .value.manifest as $om |
       select((((($om.lockstep // []) | index($id)) != null) or
               ((($m.lockstep // []) | index($k)) != null))) |
       $k ] | length) as $locklinked |
    ([ $sel | to_entries[] |
       select(.key != $id and .value.changed == true) |
       select((((.value.manifest.depends // []) | map(.id) | index($id)) != null)) |
       .key ] | length) as $depchanged |
    ([ $sel | to_entries[] |
       select(.key != $id) |
       select((((.value.manifest.depends // []) | map(.id) | index($id)) != null)) |
       .key ] | length) as $depall |
    if ($f != null and $f.root == true) then
        (if $operation == "update_all" then "update_available" else "requested" end)
    elif $locklinked > 0 then "lockstep"
    elif $depchanged > 0 then "dependency"
    elif ($depall > 0 and $installed[$id] != null and $installed[$id].version != $sel[$id].version) then "reverse_dependent"
    else "dependency" end;

def make_steps($sel; $installed; $forced; $operation; $root; $desired):
    selected_order($sel) as $order |
    $order as $_
    | [ $order[] as $id |
        ($sel[$id]) as $s |
        ($installed[$id]) as $old |
        [
          (if $s.changed == true and $s.origin == "candidate" and $old == null then
              {action: "install", pkg: $id, source_id: $s.source_id,
               from_version: null, to_version: $s.version,
               reason: reason_for($sel; $installed; $forced; $operation; $id)}
           else empty end),
          (if $s.changed == true and $old != null and $s.version != $old.version then
              {action: "update", pkg: $id, source_id: $s.source_id,
               from_version: $old.version, to_version: $s.version,
               reason: reason_for($sel; $installed; $forced; $operation; $id)}
           else empty end),
          (if ($desired[$id] == true) and ($old == null or ($old.enabled != true)) and
              (($s.changed == true and $s.origin == "candidate") or ($operation == "enable")) and
              (($old != null) or ($operation == "enable") or ($forced[$id].root != true)) then
              {action: "enable", pkg: $id, source_id: $s.source_id,
               from_version: ($old.version // $s.version), to_version: ($old.version // $s.version),
               reason: (if $operation == "enable" and $id == $root and $old != null and $old.enabled != true then "requested" else "prerequisite" end)}
           else empty end)
        ][]
      ] |
    if ($operation == "disable") then
        ($installed[$root]) as $old |
        (if ($old.enabled != true) then []
         else [{action: "disable", pkg: $root, source_id: $old.source_id,
                from_version: $old.version, to_version: $old.version, reason: "requested"}] end)
    elif ($operation == "uninstall") then
        ($installed[$root]) as $old |
        [{action: "uninstall", pkg: $root, source_id: $old.source_id,
          from_version: $old.version, to_version: null, reason: "requested"}]
    elif ($operation == "enable") then
        # Prerequisites' enable/install steps precede the root via topology; if
        # the root was already enabled only prerequisite changes remain.
        .
    else . end;

def compute_desired($sel; $installed; $operation; $root):
    # Installed packages keep their enabled state unless this operation enables
    # or disables them. New installs stay disabled unless enabling prerequisites.
    (reduce ($sel | keys[]) as $id (
        {};
        .[$id] = (if $installed[$id] != null then ($installed[$id].enabled == true) else false end)
    )) as $base |
    (if $operation == "enable" then
        $base | .[$root] = true
     elif $operation == "disable" then
        $base | .[$root] = false
     elif $operation == "uninstall" then
        $base | .[$root] = false
     else $base end) as $d0 |
    # Propagate activation to selected direct dependencies of active packages.
    def propagate($d):
        reduce ($d | to_entries[] | select(.value == true)) as $e ($d;
            . as $cur |
            reduce (($sel[$e.key].manifest.depends // [])[] | .id) as $dep ($cur;
                if ($sel[$dep] != null) then .[$dep] = true else . end
            )
        );
    if $operation == "install" then $d0
    elif $operation == "update" or $operation == "update_all" or $operation == "enable" then
        propagate(propagate(propagate($d0)))
    else $d0 end;

def plan_from_solution($st; $installed; $forced; $operation; $root; $desired; $warnings):
    ($st.sel) as $sel |
    (make_steps($sel; $installed; $forced; $operation; $root; $desired)) as $steps |
    ([ $steps[] as $step |
        (if $step.action == "install" or $step.action == "update" then
            ($sel[$step.pkg].manifest.requires_reboot == true)
         elif $step.action == "uninstall" then false
         else
            (($installed[$step.pkg].requires_reboot == true) or
             ($sel[$step.pkg].manifest.requires_reboot == true))
         end)
     ] | any) as $reboot |
    ([ $steps[] | select(.action == "update") | .pkg as $p |
        (setting_reset_keys($installed[$p].settings_values // {}; $sel[$p].manifest.settings_schema // [])) as $rk |
        select(($rk | length) > 0) |
        {pkg: $p, keys: $rk, message: "Settings reset for \($p): \($rk | join(", "))"} ]) as $reset_rows |
    ([ $warnings[] ] + [ $reset_rows[].message ]) as $all_warnings |
    {ok: true, code: "ok", message: "",
     data: {
        steps: $steps,
        requires_reboot: $reboot,
        warnings: $all_warnings,
        resolution: {
            desired_enabled: $desired,
            settings_resets: ($reset_rows | map({pkg: .pkg, keys: .keys})),
            selected: ($sel | with_entries(.value |= {version, source_id, origin, changed})),
            order: selected_order($sel)
        }
     }};

def precheck_manifests($installed; $catalog):
    # Validate installed/catalog entries needed by the solver.
    (if ([ $installed[] | select(optional_ok(.) | not) ] | length) > 0 then
        ([ $installed[] | select(optional_ok(.) | not) ][0]) as $p |
        (pkg_optional_errors($p)[0]) as $e |
        pkg_err("invalid_manifest"; "Invalid installed manifest field \($e.field): \($e.reason)";
            {blocking_id: ($p.id // null), required: null, available: [], remedy: "Repair or reinstall the affected package."})
     elif ([ $catalog[] | select(optional_ok(.) | not) ] | length) > 0 then
        ([ $catalog[] | select(optional_ok(.) | not) ][0]) as $p |
        (pkg_optional_errors($p)[0]) as $e |
        pkg_err("invalid_manifest"; "Invalid catalog manifest field \($e.field): \($e.reason)";
            {blocking_id: ($p.id // null), required: null, available: [], remedy: "Fix the catalog entry and republish."})
     elif ([ $installed[] | select(((.id | valid_id) | not) or ((.version | valid_ver) | not)) ] | length) > 0 then
        pkg_err("invalid_manifest"; "Invalid installed package id or version";
            {blocking_id: null, required: null, available: [], remedy: "Repair or reinstall the affected package."})
     elif ([ $catalog[] | select(((.id | valid_id) | not) or ((.version | valid_ver) | not)) ] | length) > 0 then
        pkg_err("invalid_manifest"; "Invalid catalog package id or version";
            {blocking_id: null, required: null, available: [], remedy: "Fix the catalog entry and republish."})
     elif ([ $installed[].id ] | length) != ([ $installed[].id ] | unique | length) then
        pkg_err("invalid_manifest"; "Duplicate installed package id";
            {blocking_id: null, required: null, available: [], remedy: "Remove the duplicate installed package."})
     elif ([ $catalog[] | {id: .id, source_id: (.source_id // "official")} ] as $pairs |
           ($pairs | length) != ($pairs | unique | length)) then
        pkg_err("invalid_catalog"; "Duplicate package id in the same source";
            {blocking_id: null, required: null, available: [], remedy: "Publish one candidate per source and package id."})
     else {ok: true} end);

def run:
    . as $raw |
    if ($raw.mode // "") == "validate" then
        validate_mode($raw.package // {})
    else
        ($raw.operation // "") as $operation |
        ($raw.pkg // null) as $pkg |
        ($raw.source_id // null) as $source_id |
        ($raw.manager_version // "0.0.0") as $manager |
        ($raw.firmware // "unknown") as $firmware |
        (($raw.hardware // []) | if type == "array" then map(select(type == "string" and length > 0)) else [] end) as $hardware |
        (if ($raw.installed | type) == "array" then $raw.installed else [] end | map(normalize_pkg(.; "official"))) as $installed_arr |
        (if ($raw.catalog | type) == "array" then $raw.catalog else [] end |
            map(normalize_pkg(.; (.source_id // "official")))) as $catalog_arr |
        if ([ "install", "update", "update_all", "enable", "disable", "uninstall" ] | index($operation)) == null then
            pkg_err("invalid_input"; "Unknown operation: \($operation)";
                {blocking_id: $pkg, required: null, available: [], remedy: "Use install, update, update_all, enable, disable or uninstall."})
        elif ($operation != "update_all") and (($pkg | valid_id) | not) then
            pkg_err("invalid_input"; "Invalid or missing package id";
                {blocking_id: $pkg, required: null, available: [], remedy: "Provide a valid package id."})
        elif $source_id != null and (($source_id | valid_id) | not) then
            pkg_err("invalid_input"; "Invalid source id";
                {blocking_id: $pkg, required: null, available: [], remedy: "Provide a valid source id."})
        elif (($manager | valid_ver) | not) then
            pkg_err("invalid_input"; "Invalid running manager version: \($manager)";
                {blocking_id: $pkg, required: null, available: [], remedy: "Repair the manager VERSION file."})
        else
            (precheck_manifests($installed_arr; $catalog_arr)) as $pre |
            if $pre.ok != true then $pre
            else
                (reduce $installed_arr[] as $p ({}; .[$p.id] = $p)) as $installed |
                (reduce $catalog_arr[] as $p ({}; .[$p.id] = ((.[$p.id] // {}) + {($p.source_id): $p}))) as $by_source_id |
                {
                    installed: $installed, catalog: $catalog_arr, by_source_id: $by_source_id,
                    manager_version: $manager, firmware: $firmware, hardware: $hardware,
                    operation: $operation, pkg: $pkg, source_id: $source_id,
                    forced: {}, sel: {}, constraints: [], required: ($installed | keys),
                    changed: []
                } as $base |
                # Force the requested root(s).
                (if $operation == "install" then
                    if $installed[$pkg] != null then
                        {ok: false, error: pkg_err("already_installed"; "Package is already installed.";
                            {blocking_id: $pkg, required: null, available: [$installed[$pkg].version],
                             remedy: "Use update or enable instead."})}
                    else
                        ([ $by_source_id[$pkg] // {} | to_entries[] |
                           select($source_id == null or .key == $source_id) ]) as $matches |
                        if ($matches | length) == 0 then
                            {ok: false, error: pkg_err("missing_version"; "Package \($pkg) is not available in the current sources";
                                {blocking_id: $pkg, required: ($source_id // "any source"), available: [],
                                 remedy: "Enable or add a source publishing \($pkg)."})}
                        elif ($matches | length) > 1 then
                            {ok: false, error: pkg_err("cross_source_collision"; "Package \($pkg) exists in multiple sources; specify a source";
                                {blocking_id: $pkg, required: null,
                                 available: ([ $matches[].key ] | sort),
                                 remedy: "Select an explicit source or disable competing sources."})}
                        else
                            ($matches[0]) as $m |
                            ($m.value) as $cand |
                            if (selectable_candidate($cand) | not) then
                                {ok: false, error: pkg_err("source_unverified"; "Package \($pkg) from \($m.key) is browse-only: \(candidate_unavailable_reason($cand))";
                                    {blocking_id: $pkg, required: null, available: [$cand.version],
                                     remedy: "Confirm a verified signed source or explicitly approve the unsigned source before installing \($pkg)."})}
                            else
                                ($base | .forced[$pkg] = {root: true, source_id: $m.key, mode: "candidate",
                                    version: null, required: "=latest"} |
                                 .required = ((.required + [$pkg]) | unique)) as $st |
                                {ok: true, state: $st}
                            end
                        end
                    end
                 elif $operation == "update" then
                    ($installed[$pkg]) as $old |
                    if $old == null then
                        {ok: false, error: pkg_err("not_installed"; "Package is not installed.";
                            {blocking_id: $pkg, required: null, available: [], remedy: "Install \($pkg) first."})}
                    elif $source_id != null and $source_id != $old.source_id then
                        {ok: false, error: pkg_err("source_conflict"; "Update must come from the installed source \($old.source_id)";
                            {blocking_id: $pkg, required: $old.source_id, available: [$source_id],
                             remedy: "Use the recorded source id or reinstall the package to move sources."})}
                    else
                        ($by_source_id[$pkg][$old.source_id]) as $cand |
                        if $cand == null then
                            {ok: false, error: pkg_err("missing_version"; "No candidate is available from source \($old.source_id)";
                                {blocking_id: $pkg, required: $old.source_id, available: [$old.version],
                                 remedy: "Enable or sync the originating source."})}
                        elif (selectable_candidate($cand) | not) then
                            {ok: false, error: pkg_err("source_unverified"; "Source \($old.source_id) cannot update \($pkg): \(candidate_unavailable_reason($cand))";
                                {blocking_id: $pkg, required: $old.source_id, available: [$old.version],
                                 remedy: "Verify/pin the source, explicitly approve an unsigned source, or sync a fresh catalog before updating."})}
                        elif vcmp($cand.version; $old.version) == 0 then
                            {ok: false, error: pkg_err("already_latest"; "Package is already at the latest version.";
                                {blocking_id: $pkg, required: (">" + $old.version), available: [$old.version],
                                 remedy: "Nothing to update."})}
                        elif vcmp($cand.version; $old.version) < 0 then
                            {ok: false, error: pkg_err("implicit_downgrade"; "Package \($pkg) would be downgraded to \($cand.version)";
                                {blocking_id: $pkg, required: (">" + $old.version), available: [$old.version, $cand.version],
                                 remedy: "Publish a non-downgrade release."})}
                        else
                            ($base | .forced[$pkg] = {root: true, source_id: $old.source_id, mode: "candidate",
                                version: $cand.version, required: ("=" + $cand.version)} |
                             .required = ((.required + [$pkg]) | unique)) as $st |
                            {ok: true, state: $st}
                        end
                    end
                 elif $operation == "update_all" then
                    (reduce ($installed | to_entries | sort_by(.key)[]) as $e (
                        $base;
                        ($by_source_id[$e.key][$e.value.source_id]) as $cand |
                        if $cand != null and selectable_candidate($cand) and
                           (vcmp($cand.version; $e.value.version) > 0) then
                            .forced[$e.key] = {root: true, source_id: $e.value.source_id, mode: "candidate",
                                version: $cand.version, required: ("=" + $cand.version)} |
                            .required = ((.required + [$e.key]) | unique)
                        else . end
                    )) as $st |
                    {ok: true, state: $st}
                 elif $operation == "enable" then
                    ($installed[$pkg]) as $old |
                    if $old == null then
                        {ok: false, error: pkg_err("not_installed"; "Package is not installed.";
                            {blocking_id: $pkg, required: null, available: [], remedy: "Install \($pkg) first."})}
                    elif $source_id != null and $source_id != $old.source_id then
                        {ok: false, error: pkg_err("source_conflict"; "Package \($pkg) belongs to source \($old.source_id)";
                            {blocking_id: $pkg, required: $old.source_id, available: [$source_id],
                             remedy: "Use the recorded source id."})}
                    elif $old.quarantined == true then
                        {ok: false, error: pkg_err("quarantined"; "Package is quarantined; disable or uninstall to recover.";
                            {blocking_id: $pkg, required: null, available: [$old.version],
                             remedy: "Disable or uninstall \($pkg) to clear quarantine before enabling."})}
                    elif $old.enabled == true and $old.installing == true then
                        {ok: false, error: pkg_err("incomplete_install"; "Package installation incomplete.";
                            {blocking_id: $pkg, required: null, available: [$old.version],
                             remedy: "Repair or uninstall \($pkg)."})}
                    else
                        ($base | .forced[$pkg] = {root: true, source_id: $old.source_id, mode: "installed",
                            version: $old.version, required: ("=" + $old.version)} |
                         .required = ((.required + [$pkg]) | unique)) as $st |
                        {ok: true, state: $st}
                    end
                 elif $operation == "disable" then
                    ($installed[$pkg]) as $old |
                    if $old == null then
                        {ok: false, error: pkg_err("not_installed"; "Package is not installed.";
                            {blocking_id: $pkg, required: null, available: [], remedy: "Package is not installed."})}
                    else
                        ([ $installed[] | select(.id != $pkg and .enabled == true) |
                           select((.depends // []) | any(.id == $pkg)) | .id ] | sort) as $deps |
                        if ($deps | length) > 0 then
                            {ok: false, error: pkg_err("dependent_in_use"; "Cannot disable \($pkg); enabled dependent \($deps[0]) requires it";
                                {blocking_id: $pkg, required: "no enabled dependents",
                                 available: $deps, remedy: "Disable dependent package(s) first: \($deps | join(", ")).", dependent: $deps[0]})}
                        else
                            ($base | .forced[$pkg] = {root: true, source_id: $old.source_id, mode: "installed",
                                version: $old.version, required: ("=" + $old.version)} |
                             .required = ((.required + [$pkg]) | unique) |
                             .disable_action = true) as $st |
                            {ok: true, state: $st}
                        end
                    end
                 elif $operation == "uninstall" then
                    ($installed[$pkg]) as $old |
                    if $old == null then
                        {ok: false, error: pkg_err("not_installed"; "Package is not installed.";
                            {blocking_id: $pkg, required: null, available: [], remedy: "Package is not installed."})}
                    else
                        ([ $installed[] | select(.id != $pkg) |
                           select((.depends // []) | any(.id == $pkg)) | .id ] | sort) as $deps |
                        if ($deps | length) > 0 then
                            {ok: false, error: pkg_err("dependent_in_use"; "Cannot uninstall \($pkg); installed dependent \($deps[0]) requires it";
                                {blocking_id: $pkg, required: "no installed dependents",
                                 available: $deps, remedy: "Uninstall dependent package(s) first: \($deps | join(", ")).", dependent: $deps[0]})}
                        else
                            ($base | .forced[$pkg] = {root: true, source_id: $old.source_id, mode: "installed",
                                version: $old.version, required: ("=" + $old.version)} |
                             .required = ((.required + [$pkg]) | unique) |
                             .uninstall_action = true) as $st |
                            {ok: true, state: $st}
                        end
                    end
                 else {ok: false, error: pkg_err("invalid_input"; "Unknown operation"; {remedy: "Use a supported operation."})}
                 end) as $prep |
                if $prep.ok != true then $prep.error
                elif $operation == "disable" or $operation == "uninstall" then
                    # No dependency changes; produce the single guarded step.
                    (if $operation == "disable" then
                        [{action: "disable", pkg: $pkg, source_id: $installed[$pkg].source_id,
                          from_version: $installed[$pkg].version, to_version: $installed[$pkg].version,
                          reason: "requested"}]
                     else
                        [{action: "uninstall", pkg: $pkg, source_id: $installed[$pkg].source_id,
                          from_version: $installed[$pkg].version, to_version: null,
                          reason: "requested"}]
                     end) as $steps |
                    {ok: true, code: "ok", message: "",
                     data: {steps: $steps,
                            requires_reboot: ($installed[$pkg].requires_reboot == true and $operation == "disable"),
                            warnings: [],
                            resolution: {desired_enabled: (if $operation == "disable" then {($pkg): false} else {} end),
                                         settings_resets: [],
                                         selected: {($pkg): {version: $installed[$pkg].version, source_id: $installed[$pkg].source_id, origin: "installed", changed: false}},
                                         order: [$pkg]}}}
                else
                    (solve($prep.state)) as $solved |
                    if $solved.ok != true then $solved.error
                    else
                        ($solved.state) as $sf |
                        (compute_desired($sf.sel; $installed; $operation; $pkg)) as $desired |
                        (plan_from_solution($sf; $installed; $sf.forced; $operation; $pkg; $desired; [])) as $plan |
                        if $operation == "update_all" and ($plan.data.steps | length) == 0 then
                            ($plan | .data.warnings += ["No package updates are available."])
                        elif $operation == "enable" and ($plan.data.steps | length) == 0 then
                            ($plan | .data.warnings += ["Package is already enabled."])
                        else $plan end
                    end
                end
            end
        end
    end;

run
