# HudsonKit editor dependency

`hudsonkit-0.4.0-57e71397.tgz` is built from the public
[Hudson revision 57e71397163a097c8507a008426bfb5da6fed47b](https://github.com/hudsonkit/hudson/tree/57e71397163a097c8507a008426bfb5da6fed47b),
using its `packages/web/hudsonkit` source. This revision is Apache-2.0.
The archive retains upstream `LICENSE.md` and `NOTICE`; readable copies are
beside it as `hudsonkit-LICENSE.md` and `hudsonkit-NOTICE`.

The previous FSL archive is replaced by this build of the public Apache source.
No upstream runtime source was changed. The build manifest adds React/Node type
packages and the declared optional peers needed for the complete declaration
build outside Hudson's workspace. The original upstream package manifest is
restored before packing. Runtime dependencies and optional peers retain their
own licenses.

To rebuild, use Bun 1.4.0, Node.js, curl, tar, and shasum, then run:

```bash
services/editor/ui/vendor/rebuild-hudsonkit.sh
```

The script downloads a source archive pinned by revision and SHA-256, installs
the locked build dependencies with lifecycle hooks disabled, builds JavaScript,
types and CSS, runs upstream packaging checks, and replaces the vendor archive.
It removes its temporary build directory on exit. Set `TALKIE_VENDOR_BUILD_ROOT`
to select a temporary build parent. No service is installed or started.

After rebuilding, run `bun install --ignore-scripts` in `services/editor/ui`
to refresh the dependency integrity in its lockfile, then run `bun run build`
and `bun run typecheck` there. A package build does not establish native UI
interaction behavior.
