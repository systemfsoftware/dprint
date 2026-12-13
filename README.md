# dprint

[![npm](https://img.shields.io/npm/v/dprint.svg)](https://www.npmjs.com/package/dprint)
[![crates.io](https://img.shields.io/crates/v/dprint.svg)](https://crates.io/crates/dprint)
[![Homebrew](https://img.shields.io/badge/dynamic/json.svg?url=https://formulae.brew.sh/api/formula/dprint.json&query=$.versions.stable&label=homebrew)](https://formulae.brew.sh/formula/dprint)

Monorepo for dprint—a pluggable and configurable code formatting platform.

## Links

- [Overview](https://dprint.dev/overview)
- [Getting Started](https://dprint.dev/install)
- [Playground](https://dprint.dev/playground)

## Nix flake

This repository ships a `flake.nix` that builds the CLI from this source and, on Linux, wraps it in a bubblewrap sandbox.

```sh
nix run github:systemfsoftware/dprint
nix build github:systemfsoftware/dprint#dprint
```

Outputs:

- `dprint-unwrapped`: the source build of the CLI.
- `dprint` (and `default`): on Linux, the same binary inside the sandbox; on Darwin, for now, the unwrapped binary.

On Linux the sandbox sees `/nix/store` read-only, a private tmpfs `/tmp`, a synthetic home directory, `/etc/resolv.conf`, `/etc/hosts` and `/etc/nsswitch.conf` when present, the project root read-write (the git toplevel when the working directory is inside a work tree, otherwise the working directory), and dprint's cache directory read-write (`$DPRINT_CACHE_DIR`, default `${XDG_CACHE_HOME:-$HOME/.cache}/dprint`). The host environment is cleared except for `TERM`, `LANG`, `LC_ALL`, `NO_COLOR`, `FORCE_COLOR` and proxy variables, and `PATH` is rebuilt from `/nix/store` entries only. Network is available by default so any `https:` or `npm:` plugin a `dprint.json` names resolves on a cold cache; set `DPRINT_OFFLINE=1` to run with no network and a read-only cache. Inside an outer sandbox that forbids nested user namespaces, the wrapper stands down through [tool-sandbox](https://github.com/systemfsoftware/tool-sandbox)'s two-key gate: it runs the binary without bubblewrap only when `SANDBOX_DELEGATED=1` (exactly `1`) is set and an `unshare --user --mount` probe fails, so the outer sandbox confines dprint — under the same path guards and with the environment scrubbed the same way, the synthetic `HOME` inside the cache directory included. `DPRINT_OFFLINE=1` is refused on a stand-down (exit 126): the network cannot be isolated without user namespaces. The signal where nesting works is refused with exit 126, any other value keeps the sandbox, and when bubblewrap cannot start the wrapper says so and names that variable. A project or cache directory that is empty, `/`, the home directory, or contains characters outside `[A-Za-z0-9_/.-]` is refused rather than silently skipped.

There is no sandbox on Darwin yet: `dprint` is the unwrapped binary there. A macOS sandbox is a follow-up.

`scripts/sandbox-conformance.sh` proves the sandbox in CI, and `nix flake check` builds the probe that script runs.

## Plugins

See https://dprint.dev/plugins/

Repos:

- [dprint-plugin-typescript](https://github.com/dprint/dprint-plugin-typescript) - TypeScript/JavaScript code formatter.
- [dprint-plugin-json](https://github.com/dprint/dprint-plugin-json) - JSON/JSONC code formatter.
- [dprint-plugin-markdown](https://github.com/dprint/dprint-plugin-markdown) - Markdown code formatter.
- [dprint-plugin-toml](https://github.com/dprint/dprint-plugin-toml) - TOML code formatter.
- [dprint-plugin-jupyter](https://github.com/dprint/dprint-plugin-jupyter) - Jupyter notebook code block formatter.
- [dprint-plugin-dockerfile](https://github.com/dprint/dprint-plugin-dockerfile) - Dockerfile code formatter.
- [dprint-plugin-sql](https://github.com/dprint/dprint-plugin-sql) - SQL code formatter (PostgreSQL, MySQL, SQL Server, SQLite, Oracle, BigQuery and Snowflake).
- [dprint-plugin-prettier](https://github.com/dprint/dprint-plugin-prettier) - Prettier wrapper plugin.
- [dprint-plugin-biome](https://github.com/dprint/dprint-plugin-biome) - Biome (JS/TS/JSON) wrapper plugin.
- [dprint-plugin-oxc](https://github.com/dprint/dprint-plugin-oxc) - Oxc (JS/TS/JSON/CSS/SCSS/Less/GraphQL/YAML/TOML) wrapper plugin.
- [dprint-plugin-bun](https://github.com/dprint/dprint-plugin-bun) - Bun (JS/TS/JSON/CSS/SCSS/Less/GraphQL/YAML/Markdown/HTML/Vue/Handlebars/TOML) wrapper plugin.
- [dprint-plugin-tidy](https://github.com/dprint/dprint-plugin-tidy) - tidy (HTML/Vue/Handlebars/CSS/SCSS/Less/JSON/YAML/TOML/XML/GraphQL/INI/Dockerfile/Markdown/JS/TS) wrapper plugin.
- [dprint-plugin-roslyn](https://github.com/dprint/dprint-plugin-roslyn) - Roslyn (C#/VB) wrapper plugin.
- [dprint-plugin-csharpier](https://github.com/dprint/dprint-plugin-csharpier) - CSharpier (C#/XML) wrapper plugin.
- [dprint-plugin-mago](https://github.com/dprint/dprint-plugin-mago) - Mago (PHP) wrapper plugin.
- [dprint-plugin-clang-format](https://github.com/dprint/dprint-plugin-clang-format) - clang-format (C/C++/Objective-C) wrapper plugin.
- [dprint-plugin-cedar](https://github.com/dprint/dprint-plugin-cedar) - cedar-policy-formatter (Cedar) wrapper plugin.
- [dprint-plugin-typstyle](https://github.com/dprint/dprint-plugin-typstyle) - Typstyle (Typst) wrapper plugin.
- [dprint-plugin-nix](https://github.com/dprint/dprint-plugin-nix) - nixfmt-rs (Nix) wrapper plugin.
- [dprint-plugin-alejandra](https://github.com/dprint/dprint-plugin-alejandra) - Alejandra (Nix) wrapper plugin.
- [dprint-plugin-kdl](https://github.com/dprint/dprint-plugin-kdl) - kdl-rs (KDL) wrapper plugin.
- [dprint-plugin-shuck](https://github.com/dprint/dprint-plugin-shuck) - shuck-formatter (sh/Bash/Zsh) wrapper plugin.
- [dprint-plugin-shfmt](https://github.com/dprint/dprint-plugin-shfmt) - shfmt (sh/Bash/Zsh) wrapper plugin.
- [dprint-plugin-stylua](https://github.com/dprint/dprint-plugin-stylua) - StyLua (Lua/Luau) wrapper plugin.
- [dprint-plugin-zig](https://github.com/dprint/dprint-plugin-zig) - zig fmt (Zig) wrapper plugin.
- [dprint-plugin-terraform](https://github.com/dprint/dprint-plugin-terraform) - Terraform, OpenTofu and HCL formatter (tofu fmt and hclfmt).
- [dprint-plugin-buildifier](https://github.com/dprint/dprint-plugin-buildifier) - buildifier (Bazel/Starlark) wrapper plugin.
- [dprint-plugin-wat](https://github.com/dprint/dprint-plugin-wat) - wat_formatter (WebAssembly Text Format) wrapper plugin.
- [dprint-plugin-ruff](https://github.com/dprint/dprint-plugin-ruff) - Ruff (Python) wrapper plugin.
- [dprint-plugin-exec](https://github.com/dprint/dprint-plugin-exec) - Formats code with any CLI executable.
- [Malva](https://github.com/g-plane/malva) - CSS, SCSS, Sass, and Less formatter
- [markup_fmt](https://github.com/g-plane/markup_fmt) - HTML, Vue, Svelte, Astro, Angular, Jinja, Twig, Nunjucks, Vento, Mustache and XML formatter.
- [pretty_graphql](https://github.com/g-plane/pretty_graphql) - GraphQL formatter.
- [pretty_yaml](https://github.com/g-plane/pretty_yaml) - YAML formatter.
- [dprint-plugin-gofumpt](https://github.com/jakebailey/dprint-plugin-gofumpt) - Go (gofumpt) formatter.
- [panache](https://github.com/jolars/dprint-plugin-panache) - Quarto, Pandoc, R Markdown, and Markdown formatter.
- [badness](https://github.com/jolars/dprint-plugin-badness) - LaTeX and BibTeX formatter.
- [arity](https://github.com/jolars/dprint-plugin-arity) - R formatter.
- [fatou](https://github.com/jolars/dprint-plugin-fatou) - Julia formatter.
- [bibtex-tidy](https://github.com/apcamargo/dprint-plugin-bibtex-tidy) - BibTeX (bibtex-tidy) formatter.
- [dprint-plugin-swift](https://github.com/drluckyspin/dprint-plugin-swift) - Swift (SwiftFormat) formatter.
- [lax-css](https://github.com/bartlomieju/lax-css) - CSS, SCSS, and Less formatter.
- [lax-markup](https://github.com/bartlomieju/lax-markup) - HTML, XML, SVG, Vue, Svelte, and Astro formatter.
- [lax-sql](https://github.com/bartlomieju/lax-sql) - SQL formatter.
- [cmakefmt](https://github.com/cmakefmt/cmakefmt) - CMake formatter.
- [cmakefmt (azais-corentin)](https://github.com/azais-corentin/cmakefmt) - CMake formatter.

## Notes

I do a lot of this development in my spare time. Please consider [sponsoring](https://dprint.dev/sponsor) if you are a commercial company using this.
