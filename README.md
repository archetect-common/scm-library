# scm-library

Foundational Archetect library for source-control concerns. Prompts
for provider / owner / visibility / default branch (and, when
standalone, the repo name), runs `git init` + an initial commit, and
optionally creates the remote and pushes. Supports both **scaffold
mode** (the repo lives in a subdirectory the caller rendered) and
**in-place mode** (the destination directory *is* the repo) — the
right mode is auto-detected from the inputs.

GitHub is the only provider today; the option labels are shaped so a
`GitLab (Instructions)` / `GitLab (Publish)` pair can slot in later
without breaking callers.

## API shape

scm-library exposes a small Lua module via `lib/init.lua`, surfaced to
consumers as `require("scm")` when they mount it with `library: true`:

| Call | When to use it |
|---|---|
| `scm.prompt(context)` | Early — populates `context.scm` from answers / prompts, no side effects |
| `scm.finalize(context)` | Late — reads `context.scm`, runs `git init` + commit, publishes or prints instructions |
| `scm.run(context)` | One-shot combo of the two |

The split exists so parents can insert work **between** the two phases
— most commonly, conditional content rendering driven by the answered
provider.

Everything is driven by context keys. Anything the user answers
interactively can equally be supplied via `-a key=value` on the CLI or
via a YAML answers file, so the library is fully automatable.

## Modes

`finalize` works in two modes, chosen automatically by comparing
`repo_name` against the basename of the destination directory:

### Scaffold mode (default)

`repo_name` names a subdirectory under the destination. The caller
has already rendered files into `<destination>/<repo_name>/` and
scm-library turns that subdirectory into a repo. This is how the
scaffolding starters (`catalog-starter-archetype`,
`library-starter-archetype`, `archetype-starter-archetype`) work —
the parent pre-sets `repo_name` to something like
`my-project-catalog` while the destination is a parent directory.

### In-place mode

The destination directory *is* the repo — no subdirectory. Triggered
when `repo_name` equals `basename(destination)`. Use this to set up
SCM on an existing project that isn't yet revision-controlled:

```sh
cd /path/to/my-existing-project
archetect render https://github.com/archetect-common/scm-library.git#v1
```

The repo-name prompt defaults to the basename of the destination, so
accepting the default triggers in-place mode. Typing a different name
falls back to scaffold mode (creating a sibling subdirectory).

Parents that want to force in-place from a script can simply pre-set
`repo_name` to match the destination basename:

```lua
context:set("repo_name", "whatever-your-dest-basename-is")
scm.prompt(context)
```

## Usage — parent with content rendering (two-phase)

```yaml
# parent archetype.yaml
catalog:
  scm:
    source: "https://github.com/archetect-common/scm-library.git#v1"
    library: true
```

```lua
-- parent archetype.lua
local scm = require("scm")

-- 1. Gather SCM intent up front with the other prompts.
scm.prompt(context)

-- 2. Render content. Now you can branch on the answered provider.
directory.render("contents/base", context)
if context:get("scm").provider ~= "None" then
    directory.render("contents/github", context)
end

-- 3. Run side effects last — against the tree you just rendered.
scm.finalize(context)
```

## Usage — parent one-shot

When there's nothing to do between prompt and finalize, use `run`:

```yaml
# parent archetype.yaml
catalog:
  scm:
    source: "https://github.com/archetect-common/scm-library.git#v1"
    library: true
```

```lua
require("scm").run(context)
```

Or, without `library: true`, plain `catalog.render` works — it
executes the library's own shim, which just calls `run`:

```yaml
catalog:
  scm:
    source: "https://github.com/archetect-common/scm-library.git#v1"
```

```lua
context:merge(catalog.render("scm", context))
```

## Standalone usage

### Scaffold a new project directory

```sh
archetect render https://github.com/archetect-common/scm-library.git#v1 \
    --dest /path/to/parent-dir \
    -a repo_name=my-service
```

Creates `/path/to/parent-dir/my-service/` and runs `git init` inside it.

### Set up SCM on an existing project

```sh
cd /path/to/my-existing-project
archetect render https://github.com/archetect-common/scm-library.git#v1
```

Prompts for the repo name (pre-filled with `my-existing-project`),
provider, owner, visibility, and branch. Accepting the default
repo-name triggers in-place mode: `git init` runs at the destination
root, not in a subdirectory.

## Context keys

### Input (any of these can be pre-set to skip the corresponding prompt)

| Key | Values | Notes |
|---|---|---|
| `scm_provider` | `None`, `GitHub (Instructions)`, `GitHub (Publish)` | Default: `None` — SCM is opt-in |
| `repo_name` (or `project_name`) | any string | Required; parent usually pre-sets. Standalone prompt defaults to `basename(destination)` |
| `github_owner` | org or user | GitHub providers only |
| `github_visibility` | `public`, `private` | GitHub providers only |
| `github_default_branch` | branch name | GitHub providers only, defaults to `main` |

### Output (always written to `context.scm` after `prompt`)

| Field | Example | Notes |
|---|---|---|
| `scm.provider` | `GitHub (Publish)` | `None`, `GitHub (Instructions)`, `GitHub (Publish)` |
| `scm.owner` | `acme` | Empty when `provider == "None"` |
| `scm.repo_name` | `widget-service` | |
| `scm.slug` | `acme/widget-service` | `owner/repo_name` |
| `scm.visibility` | `public` | `public` / `private` |
| `scm.default_branch` | `main` | |
| `scm.ssh_url` | `git@github.com:acme/widget-service.git` | |
| `scm.https_url` | `https://github.com/acme/widget-service.git` | |

When `scm.provider == "None"`, only `provider` is guaranteed present —
treat the rest as absent.

## Finalize behavior

`finalize` inspects the render destination (honors `-d`) and branches:

| Situation | Behavior |
|---|---|
| `provider == "None"` | No-op |
| **In-place mode** (destination basename matches `repo_name`): `.git` or `.jj` at destination root | Warn and skip — don't touch an existing repo |
| **In-place mode**: clean destination | `git init` at the destination → `add -A` → initial commit → publish or instructions |
| **Scaffold mode**: `<repo_name>/.git` or `<repo_name>/.jj` exists | Warn and skip |
| **Scaffold mode**: `<repo_name>/` doesn't exist | Remote-only: `GitHub (Publish)` creates the empty remote, `GitHub (Instructions)` prints the commands. No local `git init`. |
| **Scaffold mode**: `<repo_name>/` exists without a repo | `git init` → `add -A` → initial commit → publish or instructions |

## Testing locally

```sh
archetect render --local \
    /Users/jimmie/personal/archetect-common/scm-library
```

When a parent archetype is under development, `--local` also causes
its library dependencies to resolve to the local checkouts configured
via `archetect config` — including this one — so changes here take
effect immediately without cutting a new tag.

## Credentials

`GitHub (Publish)` resolves a token in this order:

1. `GITHUB_TOKEN` env var, if set
2. `gh auth token` (from the GitHub CLI)

If neither yields a token, or the API call otherwise fails, the
library logs a warning and falls back to printing the manual
instructions — the local commit is preserved.

## Release versioning

This library comes wired with the
[`archetect-actions/repository-release`](https://github.com/archetect-actions/repository-release)
action. Trigger a `minor_release` via the GitHub Actions tab to cut
`v1.0` and an auto-updating `v1` floating tag.
