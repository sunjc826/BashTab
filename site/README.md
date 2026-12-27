# Site customization

This directory holds **fleet-shared environment glue** for BashTab: files that
must apply to *every* project embedding this checkout, regardless of which
top-level module activates.

`bu_entrypoint.sh` sources `site/*.sh` in glob order (profile.d-style) **after**
the machine-local config (`config/bu_config_local.sh`) and **before** capability
probing (`bu_cap_init`). A missing or empty directory is a no-op — behavior is
identical to not having this directory at all.

## Two layers

| Layer | Path | Scope | Version control |
|-------|------|-------|-----------------|
| **Site** | `site/*.sh` | A fleet of hosts sharing one config (same module system, same package tool) | **Committed** and deployed with the checkout |
| **Local** | `config/bu_config_local.sh` | A genuinely per-machine setting (managed by `bu set-config`) | Gitignored |

A "site" is by definition shared across many hosts, so its glue belongs in the
repository: a downstream fork/branch commits its site files once, and every
host the checkout is cloned to gets them. Do **not** gitignore `site/*.sh`.

## Sourcing order

1. `config/bu_config_local.sh` (per-machine)
2. `site/*.sh` (fleet-shared, glob order)
3. `config/bu_config_static.sh` and `config/bu_config_dynamic.sh` (framework defaults)

## Capability resolver hook

The primary use case is making on-demand binaries visible to capability
probing. On managed environments (HPC clusters, environment-modules/Lmod
sites), tools like `fzf`, `jq`, and `node` are absent from the base shell's
`PATH` until a site-specific load command runs.

Set `BU_CAP_MISS_RESOLVER` to the name of a function. When `bu_cap_probe`
misses a capability (both the primary and fallback binaries are absent), it
calls the resolver as:

```bash
"$BU_CAP_MISS_RESOLVER" <cap> <binary>
```

with stdout/stderr discarded, then re-runs `command -v`. If the resolver makes
the binary available (e.g. by running `module load` and updating `PATH`), the
capability is populated normally; otherwise it stays empty. The resolver is
never allowed to abort activation — a failing or no-op resolver leaves the
framework in its degraded-but-working baseline.

Example:

```bash
# site/00_hpc_module.sh
__bu_site_resolve_module() {
    local cap=$1 binary=$2
    # Make the binary available on demand via the site's module system.
    module load "$binary" 2>/dev/null || return 1
}

BU_CAP_MISS_RESOLVER=__bu_site_resolve_module
```

`./setup` sources `site/*.sh` as well, and calls the resolver as
`<resolver> node node` when `node` is missing or older than 18. BashTab is not
loaded there: apart from `BU_DIR`, a site file and its resolver cannot count on
any `bu_*` function or variable. The resolver has to put a real `node` binary
on `PATH`, ideally in front, with `corepack` next to it if pnpm is not
installed. A site `node` function that loads node on first use is only tried
when the resolver did not provide one.

## Capability preset hook

Probing runs on every activation, and part of it is slow: when `docker` is
found, `docker info` is run to learn whether it needs sudo. On a group of hosts
that are set up alike the answers never change, so a site can supply them.

Set `BU_CAP_PRESET` to the name of a function. `bu_cap_init` calls it, without
arguments, instead of probing:

- To answer for this host, assign the `BU_CAP` entries the probe would (name →
  path, plus `docker,sudo`, which is `sudo` or empty) and return 0. Nothing is
  probed and `BU_CAP_MISS_RESOLVER` is not called, so **a capability the preset
  leaves out counts as missing**.
- To decline (not one of its hosts), return non-zero. Anything it put in
  `BU_CAP` is discarded and the normal probe runs. This never aborts activation.

If the variable is empty or names no function, the normal probe runs. The
platform (`BU_PLATFORM_*`) is detected either way, before the preset is called.

Example:

```bash
# site/10_cap_preset.sh
_site_cap_preset()
{
    [[ "$HOSTNAME" == build-* ]] || return 1    # not one of our hosts: probe
    # ...and every other capability these hosts have
    BU_CAP=([jq]=/usr/bin/jq [docker]=/usr/bin/docker [docker,sudo]=)
}

# BU_CAP_PRESET= in the environment brings the probe back
: "${BU_CAP_PRESET=_site_cap_preset}"
```

To see what the probe finds on a host, as a starting point for the list, run
`declare -p BU_CAP` in an activated shell with the preset turned off.

## Shopt synopsis overrides

`bu get-shopt-option` ships a static synopsis table covering vanilla bash's
shopt options. Distros that patch bash with extra options (e.g. Red Hat-family
bash ships a downstream `syslog_history` option) would otherwise list those
options with a blank description.

Populate the global associative array `BU_SHOPT_SYNOPSIS_OVERRIDES` to add or
reword descriptions. Its entries merge over the static table; leave it
unset/empty for byte-identical vanilla behavior.

```bash
# site/01_shopt_synopsis.sh
# Red Hat-family bash ships a downstream shopt option absent from the vanilla
# table; give it a description (and optionally reword a vanilla one).
declare -A -g BU_SHOPT_SYNOPSIS_OVERRIDES=(
    [syslog_history]="Log shell commands to syslog when enabled"
    # [nullglob]="Patterns matching nothing expand to the empty string"
)
```

The `declare -A -g` is required: `site/*.sh` is sourced through BashTab's
custom `source` function, so a bare `declare -A` would create a function-local
that vanishes when the file returns (see the notes below).

## Notes for site file authors

- `site/*.sh` is sourced through BashTab's custom `source` function, so a
  top-level `declare` (without `-g`) creates a function-local that vanishes
  when the file returns. Use `declare -g` (or plain assignments) for globals.
- Keep files idempotent: they are re-sourced on every activation (no
  `--__bu-once`), so prefer function definitions and exported variables.
