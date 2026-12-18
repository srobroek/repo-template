# Shared configuration bases

`copier update` rewrites the files in this directory from
[srobroek/repo-template](https://github.com/srobroek/repo-template). Do not
edit them here. Each tool's own config file at the repository root extends
its base, and repository-specific settings go in that root file:

| Base | Extended by |
| --- | --- |
| `biome-base.json` | `biome.json` (`extends`) |
| `ruff.toml` | `pyproject.toml` (`[tool.ruff] extend`) |
| `gitleaks.toml` | `.gitleaks.toml` (`[extend] path`) |
| `markdownlint.yaml` | `.markdownlint-cli2.yaml` (`config.extends`) |

Tools without an extends mechanism (`.editorconfig`, `rustfmt.toml`,
`deny.toml`) are synced whole at the repository root.
