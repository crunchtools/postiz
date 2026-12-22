# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.8.13] - 2026-12-22

### Security

- The Temporal server and its SQL tool now build with grpc-gateway 2.29.0, clearing GHSA-6gx8-r37x-4vw8 (Critical), where a request header could bypass method-based access controls.

### Changed

- CI now pins the 0.35.2 sdlc-bootstrap image, which carries the Hummingbird mirror-lag fix.

## [0.8.12] - 2026-12-17

### Security

- Postiz is built from a fork revision with vite 8.3.8, clearing GHSA-p4f5-76q4-ffq7 (Critical) in vite 8.3.5, which failed the 0.8.11 image scan. 0.8.11 was never published.

## [0.8.11] - 2026-12-17

### Security

- The image scan no longer makes an exception for the critical zip-library flaw (GHSA-m665-v7pm-7grj) inside the Temporal SDK's native engine: Postiz now builds against Temporal SDK 1.27, whose engine no longer carries it. The Sentry and cross-spawn security fixes that were patched in at build time now live in the Postiz source itself, and the build pulls that source from the crunchtools organization.

## [0.8.10] - 2026-12-17

### Changed

- Re-cut of 0.8.9, whose image passed its scan but whose boot job hit an sdlc free-disk bug (fixed in sdlc 0.34.2); no code changes.

## [0.8.9] - 2026-12-16

### Security

- The image scan temporarily accepts one critical zip-library flaw (GHSA-m665-v7pm-7grj) inside the Temporal SDK's native engine, which Postiz's workers need and which only a Temporal SDK upgrade can fix. The exception comes out when that upgrade lands. The image also drops the engine's unused builds for other platforms.

## [0.8.8] - 2026-12-16

### Changed

- Re-cut of 0.8.7, whose image scan failed; built under sdlc 0.34.1 so a failing scan names each Critical.

## [0.8.7] - 2026-12-16

### Changed

- Replaced the retired tctl admin tool in the image with the maintained Temporal CLI (1.10.2), built from source on Go 1.26.12 with grpc 1.83.2 and golang.org/x/net 0.62.0 already in its own module list. The start script now creates the default namespace with it, so the image builds again after 0.8.6 failed compiling tctl.

## [0.8.6] - 2026-12-16

### Security

- Rebuilt the bundled Temporal server, its SQL tool and tctl with Go 1.26.12 and fixed releases of grpc, pgx and golang.org/x/net, clearing the Critical vulnerabilities that failed the 0.8.5 image scan.

## [0.8.5] - 2026-12-16

### Security

- The Postiz build moves Sentry (@sentry/nextjs, nestjs, react, profiling-node) from 10.56.0 to 10.75.2 for GHSA-mchm-gjx6-7h55 (Critical), which failed the 0.8.4 image scan, and overrides cross-spawn to 7.1.x for GHSA-ghv9-86vm-4v8m (Critical). The change ships as a patch applied to the pinned fork checkout, lockfile included, until the fork carries it.

## [0.8.4] - 2026-12-16

### Changed
- ci.yml's `gate` job gains `id-token: write`, so sdlc's scott-rules check can ask the Ashigaru Desk whether Scott approved a fenced rule change (a2271).
- Gatehouse triage receives the review job's result (`review_result`), so a PR whose review died before posting anything is held instead of passing.

- Promote signs the image with the fleet cosign key (`sign: true`), because
  bootc hosts are moving to trust only signed `quay.io/crunchtools` images
  (crunchtools/rhel10-bootc-server#47). Needs the repo's `cosign-signing`
  environment to hold `COSIGN_PRIVATE_KEY` and `COSIGN_PASSWORD`.
- The container release runs constitution v1.51.0's `container-release.yml`
  (was v1.46.0) and grants it `issues: write`, so a failed scheduled rebuild
  opens an issue instead of only warning. A `v*` promote now also refuses an
  image whose `version` label names a different release of this repo; this
  image sets no `version` label of its own, so the check is inert here.

### Fixed

- `.sdlc/bin/sdlc` is sdlc's current bootstrap again: cosign comes from Red Hat's hardened image on registry.access.redhat.com, never ghcr.io (a2130).

### Security

- The image now installs the fixed nginx from Red Hat (2:1.26.3-16.el10_3.3, pinned exactly), closing the critical CVE-2026-113425 in nginx-filesystem.

## [0.8.3] - 2026-11-11

### Changed
- Container cap `--memory=4g --memory-swap=5g`, was `2g`/`3g`. At 2g the
  normal single-tenant steady state of 1759 MB sat at 85% of the cap, so
  `Container memory` on `ctr-postiz` was permanently WARNING with nothing
  wrong. Heap caps and `POSTIZ_ACTIVE_PROVIDERS` are unchanged: this buys
  headroom, it does not let the apps grow.

### Added
- `deploy/systemd/postiz.crunchtools.com.service`, the copy of record for the
  host unit on gloval. It had existed only in `/etc/systemd/system` there,
  which is not a git repository, so the unit was the one piece of this service
  with no reviewed source.

## [0.8.2] - 2026-11-07

### Changed
- `:latest` now moves on a release tag rather than on every push to `main`,
  and the branch tag is published separately. This is what makes the tag mean
  "the newest release" instead of "whatever merged last", so a container
  restart can no longer deploy unreviewed work by accident (constitution
  1.33.0).
- Otherwise toolchain only: constitution v1.29.0 and v1.31.0.

### Note — release history reconciled forward
`0.8.0` and `0.8.1` above were released and documented but **never tagged**:
`git tag` stopped at `v0.7.0` and GitHub Releases listed only `v0.2.0`. They
correspond to `33bbf2f` and `e036e60`.

They were deliberately **not** tagged retroactively. `.github/workflows/build.yml`
builds on any pushed `v*` tag and sets `:latest` from that ref, and `e036e60`
is an ancestor of what production was already running — so creating those tags
would have published an older image as `:latest` and downgraded the running
service. Tagging this release at the current head carries both of them forward
instead, which is the same content with none of that risk.

### Note — deployed by ticket from here on
This service's unit now carries `io.crunchtools.deploy=deployer` and no
`io.containers.autoupdate` label, so a merge reaches production only when a
Deploy ticket names a commit: verified against `/p/health`, with an automatic
rollback if it stops answering.

## [0.8.1] - 2026-11-02

### Fixed

- Postiz starts without internet access. `postiz-start.sh` ran
  `pnpm dlx prisma@6.5.0`, downloading the CLI and its schema engine from npm
  and binaries.prisma.sh at every boot, so a restore with no outbound network
  never came up (RT #1546). It now uses the fork's pinned Prisma 6.5.0 from
  `/app/node_modules`, with the schema engine fetched at build time.

## [0.8.0] - 2026-10-29

### Added

- Bluesky link cards: a post without media gets an `app.bsky.embed.external`
  card for its first link (Open Graph title, description and thumbnail,
  fetched through the SSRF-safe client; best effort, never fails a post).
  Link text is shortened the way bsky.app shows it, with the facet keeping the
  full URL, and the Bluesky length check counts that displayed text in
  graphemes. Fork patch 9 on `crunchtools-v2.25.3`.

## [0.7.0] - 2026-10-24

### Added

- Public `GET /find-slot/:id?after=<ISO-8601>` returns the first free slot
  strictly after that instant (400 for a non-date), so clients can step
  forward through open slots. Fork patch 8 on `crunchtools-v2.25.3`.

## [0.6.0] - 2026-10-24

### Added

- `POSTIZ_SLOT_WEEKDAYS` (e.g. `1-5`, 0 = Sunday) limits find-slot ("next
  free posting time") to those weekdays, judged in `POSTIZ_SLOT_TIMEZONE`
  (IANA zone, default UTC). Unset keeps upstream behaviour (every day). Fork
  patch 7 on `crunchtools-v2.25.3`.

## [0.5.1] - 2026-10-24

### Fixed

- v0.5.0 OOM-killed the backend (384 MB heap) and the orchestrator (256 MB)
  at boot against the production database, so the API returned 502 until
  production was rolled back. Defaults are now backend 640, orchestrator 384
  and frontend 384.

### Added

- `POSTIZ_BACKEND_HEAP_MB`, `POSTIZ_FRONTEND_HEAP_MB` and
  `POSTIZ_ORCHESTRATOR_HEAP_MB` in `/etc/postiz/env` override the heap caps,
  so production can be retuned with a restart instead of a rebuild.

## [0.5.0] - 2026-10-24

### Changed

- Postiz rebased from a February 2026 base to upstream v2.25.3, on fork
  branch `crunchtools-v2.25.3`. This brings in upstream's responsive/mobile
  UI, the self-hosted MCP connector, and the v2.25.3 JWT bypass security fix.
- MCP post tools are now upstream's: `listPostsTool` is renamed
  `postsListTool`, and `deletePostTool` keeps its name. Callers of the old
  name must switch.
- The fork's patch stack drops from 10 commits to 6. Upstream absorbed the
  MCP list/delete tools, the schedule-post error wrapping, and the X
  280-character limit. Still carried: the LinkedIn and Mastodon OAuth scope
  fixes, no close-modal confirmations, the integrationList outputSchema fix
  (now also declaring `customer`), the X credits-depleted error, and the
  `POSTIZ_ACTIVE_PROVIDERS` worker allowlist, which now composes with
  upstream's `EXCLUDE_QUEUE`.

### Removed

- `patches/`: the MCP list/delete patch file. Nothing applied it, and
  upstream now ships equivalent tools.

## [0.4.1] - 2026-10-19

### Fixed

- X posts that fail for lack of API credits now say so instead of
  "Unknown Error" (fatherlinux/postiz-app#3). Posts failed this way from
  2026-09-10 to 2026-10-18 with no visible cause.
- The fork is now pinned by commit (`POSTIZ_COMMIT`). Cloning the branch by
  name let the gha layer cache serve stale source, so fork changes never
  reached the image.

### Changed

- Added `.specify/memory/constitution.md` as a v1.18.0 manifest: it holds
  only what is specific to this repo; fleet and profile rules apply by
  reference.
- Constitution validation is pinned to the inherited release via
  `.github/workflows/constitution.yml`.
- Dependabot auto-merges GitHub Actions minor and patch updates.

## [0.4.0] - 2026-09-20

### Added
- Nightly `pg_dumpall` of the whole cluster via `postiz-backup.timer`, written
  dated and gzipped to `/root/.backups` with 14-day retention (RT #1495). The
  host's weekly backup already took its own dump; this cuts worst-case RPO from
  seven days to one and keeps dated history, so a dump that goes bad cannot
  overwrite the last good one.
- Backup and restore gates in `tests/test-container.sh`: CI now runs the dump
  and restores it over the live CI cluster, asserting postiz, temporal and
  temporal_visibility all survive the round trip. 30 tests to 41.

## [0.3.0] - 2026-09-20

### Fixed
- Dual-push CI wiring reached this repo after v0.2.0 shipped; cutting the next
  release so the version already declared in README (v0.3.0, landed via the
  memory-footprint and heap-size fixes) actually lands in both registries.

### Changed
- Cut Postiz memory footprint for single-tenant use; raised backend heap to
  384MB after 256MB crash-looped in production; stopped lowering postgres
  max_connections.

### CI
- Dual-push to GHCR per constitution Section III (RT #1480).
