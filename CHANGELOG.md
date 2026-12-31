# Changelog

## [1.1.0](https://github.com/srobroek/repo-template/compare/v1.0.0...v1.1.0) (2026-12-24)


### Features

* add a baseline THREAT_MODEL.md ([07002aa](https://github.com/srobroek/repo-template/commit/07002aadf561c2cc58bb7f29057cb45d6f20db8f))
* package allowlists, local-state gitignore and a package-contents check ([f2fc09f](https://github.com/srobroek/repo-template/commit/f2fc09f063b1b17dcd5e2552804308f0b4200cce))
* **python:** add xdist, time-machine, timeout, socket and snapshot test defaults ([0db3c43](https://github.com/srobroek/repo-template/commit/0db3c43e3e681123ff8d90b453b047a8c57413f1))
* **rust:** add line-tables-only dev debuginfo, nextest config and insta ([9c23146](https://github.com/srobroek/repo-template/commit/9c23146ff8212e62b0d9860196ae65194e672363))
* **setup:** enable immutable releases in setup-repo.sh ([5c938ed](https://github.com/srobroek/repo-template/commit/5c938ed4ffe980c79aa82e0669edcb6ed435f618))
* **template:** add a hygiene answer for the shared hygiene.yml job ([aeb0cc7](https://github.com/srobroek/repo-template/commit/aeb0cc75cd553ce18416db72170de37b90d09706))
* **template:** add check-jsonschema and ast-grep hooks, a hadolint baseline and uv bytecode ([29da204](https://github.com/srobroek/repo-template/commit/29da20468a69a7033245eb8a9ee23b7bacf1e692))
* **template:** align the prek hooks with the ci-workflows baseline ([621264a](https://github.com/srobroek/repo-template/commit/621264a1b87cabf635dede8f7089ee94be06b7cc))
* **template:** stage the fast jobs first and add the light profile ([ea2f158](https://github.com/srobroek/repo-template/commit/ea2f158e742eb0c4572e9bc082407cc177831639))
* **ts,go:** add the vitest junit reporter, fast-check and go test -shuffle ([6fa1f28](https://github.com/srobroek/repo-template/commit/6fa1f282bbf4960d1f0230d7e2c4753522b6649e))


### Bug Fixes

* **template:** pin rendered callers to ci-workflows v1.9.1 so rc-gate handles pull_request ([e7aebc4](https://github.com/srobroek/repo-template/commit/e7aebc43bc48e7fb499619550b4ec6869fde7668))

## 1.0.0 (2026-12-20)


### Features

* **ci:** test tiers, the heavy gate and the require_rc question ([673f644](https://github.com/srobroek/repo-template/commit/673f644e3ef0beb2f5e5c7e22d184f68f3ab1848))
