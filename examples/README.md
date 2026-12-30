# Nactopus package SDK examples

All examples use synthetic data only and run from the repository root with the
canonical SDK CLI (Python 3.10+ standard library only):

```sh
python3 tools/nactopus.py validate examples/hello_app
python3 tools/nactopus.py build examples/hello_app --out /tmp/nactopus-example-dist
python3 tools/nactopus.py test examples/hello_app

python3 tools/nactopus.py validate examples/configurable_utility
python3 tools/nactopus.py build examples/configurable_utility --out /tmp/nactopus-example-dist
python3 tools/nactopus.py test examples/configurable_utility

python3 tools/nactopus.py validate examples/lockstep_bundle/base
python3 tools/nactopus.py validate examples/lockstep_bundle/addon
python3 tools/nactopus.py test examples/lockstep_bundle/base
python3 tools/nactopus.py test examples/lockstep_bundle/addon
```

* `hello_app` is a QML app with a launcher `entrypoint` (`payload/Main.qml`);
  omitted lifecycle hooks are generated as executable POSIX no-ops.
* `configurable_utility` demonstrates toggle, integer slider and select
  settings plus reversible hooks that parse the read-only `NACTOPUS_CONFIG`
  JSON copy without sourcing it.
* `lockstep_bundle/base` and `lockstep_bundle/addon` are a two-package
  lockstep set: `addon` depends on `base >=1.2.0,<2.0.0` and pins `base` to
  the same `1.2.0` version via `lockstep`.

Package signing (when added by a publisher) authenticates a publisher but
provides no isolation: hooks run with system privileges in the package
directory. `nactopus test` exercises hooks in a disposable root under an
explicit OS sandbox and refuses to run if sandbox isolation is unavailable.
