# CK Claude Plugins

> Plugins for [Claude Code](https://www.anthropic.com/claude-code) that keep AI-assisted software engineering grounded in your real design.

**📖 Documentation:** **https://ckandrinirina.github.io/ck-claude-plugins/**

This repository is the home of **`ck-marketplace`**, the Claude Code marketplace for five plugins. It holds the documentation site and the maintainer tooling; each plugin lives in its own repo, and the marketplace manifest itself is served from [`ckandrinirina/ck-code`](https://github.com/ckandrinirina/ck-code) (hence the install command below).

| Plugin | What it does | Docs |
|---|---|---|
| **[ck-code](https://ckandrinirina.github.io/ck-claude-plugins/ck-code.html)** | Spec-driven workflow: design → plan → team → build → ship. Architecture docs, epics & stories, per-project expert skills, TDD with SOLID checks, parallel worktree builds and GitHub Issues integration. | [ck-code repo](https://github.com/ckandrinirina/ck-code) |
| **[ck-code-lite](https://ckandrinirina.github.io/ck-claude-plugins/ck-code-lite.html)** | The same workflow trimmed to five skills and two files: `start` (architecture + flat plan), `design` (optional Claude Design or Figma hand-off), `build` (failing test first, isolated QA, manual sign-off), `ship` (commit + PR), `release` (+ `report`). No epics, no generators. | [ck-code-lite repo](https://github.com/ckandrinirina/ck-code-lite) |
| **[ck-oneshot](https://ckandrinirina.github.io/ck-claude-plugins/ck-oneshot.html)** | Builds the first version of a new project in one run from your documents: parallel doc readers, one blueprint, one question, waves of parallel unit builders with a model per unit, verified by install, typecheck, build, lint and a boot smoke, then handed over in ck-code-lite's layout. `shot` (+ `report`). | [ck-oneshot repo](https://github.com/ckandrinirina/ck-oneshot) |
| **[ck-tools](https://ckandrinirina.github.io/ck-claude-plugins/ck-tools.html)** | Utility toolkit: `deliver` (commit + PR), `implement` (on-the-go stories), `dependency-upgrade`, `gh-issue`, `release-prep`, `showcase`, `bmad-guide` (orientation for BMAD Method projects). | [ck-tools repo](https://github.com/ckandrinirina/ck-tools) |
| **[ck-unity](https://ckandrinirina.github.io/ck-claude-plugins/ck-unity.html)** | Unity companion: `setup` picks and installs the Editor bridge for your Unity version (Unity's official plugin on Unity 6+), writes the Unity rules into CLAUDE.md and wires git, Smart Merge and LFS; `ck-unity` runs EditMode/PlayMode tests and compile checks headless for the workflow plugins; hooks keep scenes, prefabs and `.meta` files out of hand edits. `doctor` checks it all. | [ck-unity repo](https://github.com/ckandrinirina/ck-unity) |

`ck-code` delivers features; `ck-oneshot` builds a first version and hands over to `ck-code-lite`; `ck-tools` handles the surrounding work; `ck-unity` adds Unity to any of them. They're built to coexist without overlapping.

**`ck-code` or `ck-code-lite`?** They are alternatives, not companions — enable one per project. Start with `ck-code-lite` to get an app working; move to `ck-code` when the task list outgrows a single file or more than one person is planning the work. Moving up is one command — `/ck-code:migrate` converts a lite project's plan and architecture doc to the full layout in a single revertable commit.

## Install

```bash
# From inside Claude Code — add the marketplace once
/plugin marketplace add ckandrinirina/ck-code

# Install whichever plugins you want
/plugin install ck-code@ck-marketplace
/plugin install ck-code-lite@ck-marketplace
/plugin install ck-oneshot@ck-marketplace
/plugin install ck-tools@ck-marketplace
/plugin install ck-unity@ck-marketplace   # in a Unity project, next to a workflow plugin
```

Restart your Claude Code session, then enable a plugin per project in its `.claude/settings.json`:

```json
{ "enabledPlugins": { "ck-code@ck-marketplace": true } }
```

See the **[documentation site](https://ckandrinirina.github.io/ck-claude-plugins/)** for the full workflow, command reference, examples and changelog.

## The documentation site

The site under [`site/`](./site) is a static, no-framework page deployed to GitHub Pages by [`.github/workflows/deploy-pages.yml`](./.github/workflows/deploy-pages.yml). The changelog page is sourced live from each plugin's own `CHANGELOG.md`, so it stays the single source of truth.

## License

Proprietary © 2026 ckandrinirina. All rights reserved. You may install and use the plugins for free; modifying, forking for redistribution or republishing them needs written permission. See [`LICENSE`](./LICENSE). Versions released before this license remain under MIT.
