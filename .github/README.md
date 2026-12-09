# Optional build checks

The Apple Build Checks workflow runs only through `workflow_dispatch`.
It checks architecture boundaries, server contracts, and native compilation.
It does not publish packages, deploy sites, sign releases, or launch apps.

Run checks locally for ordinary development. To use a hosted runner, select
**Actions → Apple Build Checks → Run workflow** and choose the ref to validate.
Keep hosted execution manual unless the maintainer explicitly enables automatic
triggers.
