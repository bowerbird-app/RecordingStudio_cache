# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.11.0] - 2026-12-31

### Changed
- Root and dummy GitHub pins move to Recording Studio `v7.17.0` (`~> 7.17`) and FlatPack `v0.5.42` (`~> 0.5`). Dummy siblings: Accessible `v0.70.0` (`~> 0.70`), Trashable `v1.3.4` (`~> 1.3`), Root Switchable `v0.22.1` (`~> 0.22`), Metrics `v0.11.1` (`~> 0.11`).
- The gemspec stays `recording_studio >= 7.0`, `< 8.0` and `rails >= 8.1.0`. Core `v7.17.0` is inside that range. `flat_pack` stays out of the gemspec. Runtime dependencies of this gem are unchanged.
- Security: lockfile-only dependency updates (action_text-trix 2.1.19 → 2.1.21, crass 1.0.8 → 1.0.10, simplecov 1.3.2 → 1.3.3)

### Upgrade notes
- Minor bump to `0.11.0`. Cache keys, policies, TTLs, instrumentation, `RateLimiter`, and the edge-cache adapter contract from `0.10.0` are unchanged. No new runtime dependency and no migration in this gem.
- Hosts stay on Recording Studio `>= 7.0`, `< 8.0`. This repo's test app uses the tags above. Recording Studio `v7.17.0` needs FlatPack `>= 0.5.19`. Hosts moving from FlatPack 0.2 rebuild Tailwind after the pin change.

## [0.10.0] - 2026-12-30

### Changed
- **BREAKING:** Purge adapters receive `call(batch)` instead of `call(payload)`. `batch` is `{ tags:, purges: }`. Each purge entry keeps `recording_id`, `public_path`, `tags`, `reason`, and `event`. An unmigrated adapter that still reads `payload[:recording_id]` or `payload[:public_path]` receives a Hash batch and those top-level keys are missing.
- **BREAKING:** `purge_edge.recording_studio_cache` subscribers now get one payload per batch (per adapter call). Readers of per-purge fields on the event payload break.
- A purge for one recording sends that recording tag and any explicit tags. The root tag stays on `Cache-Tag` headers. Root-wide purges (`root_id:` with no recording, or `scope: :root`) still send the root tag.
- Purges that share a transaction coalesce into as few adapter calls as `max_tags_per_request` (default `100`) allows. Extra unique tags split across more calls. Each purge entry belongs to exactly one chunk. Identical payloads in one transaction stay one entry.
- A committed savepoint merges into the parent flush. Rollback still drops that savepoint's purges.
- If one adapter chunk raises, later chunks still run. Failures are reported on `purge_edge.recording_studio_cache` and `Rails.error.report`. The first error is re-raised after every chunk is attempted.

### Added
- `RecordingStudioCache::EdgeCache.batch { ... }`. Nestable. Purges inside an open transaction stay on that transaction until commit. Rollback drops only that transaction's purges. When the batch closes, collected purges from committed work and from purges issued outside a transaction still dispatch, even if the block raised.
- Opt-in `RecordingStudioCache::EdgeCache::BatchMiddleware` wraps each request in `EdgeCache.batch`. Opt-in `RecordingStudioCache::EdgeCache::BatchJob` wraps each ActiveJob `perform`. Hosts enable them. Sibling gems keep calling `purge`.
- `edge_cache.max_tags_per_request` on `RecordingStudioCache.configuration.edge_cache`. YAML, `config.x`, `configure`, `to_h`, and `reset_configuration!` carry the key.
- `EdgeCache.purge` accepts `scope: :root` for a recording-scoped call that must also evict the workspace root tag.
- Root and dummy lockfiles use `nokogiri` `1.20.0` so Bundler Audit clears GHSA-6hw9-9f4r-6qjx, GHSA-gqcm-cgjr-rj43, and GHSA-m2m9-x8hc-cr69 (fixed in `>= 1.19.8`).

### Upgrade notes
- Minor bump to `0.10.0` with a breaking adapter and notification contract. Existing `Rails.cache` keys, policies, TTLs, and `RateLimiter` are unchanged. No new runtime dependency and no migration in this gem.
- Hosts must update purge adapters from `call(payload)` to `call(batch)` and enqueue one job per batch. An unmigrated adapter that expects the old per-purge payload will receive a Hash batch. See README "Upgrading from 0.9".
- Update `purge_edge.recording_studio_cache` subscribers to read `tags` and `purges`. Per-purge field readers on the event payload break.
- Downstream migration order: RecordingStudio_cache `0.10.0`, then publishable (`~> 0.10`, forward `scope: :root`), then presskits (`~> 0.10`, notification tests), then press_centers (`~> 0.10`, adapter tests), then featured_in (adapter migration to the batch Hash; drop the host-side root-tag filter; enable `BatchMiddleware` and the global `BatchJob` `on_load`). Hosts that want one adapter call per request or job enable `BatchMiddleware` and `ActiveSupport.on_load(:active_job) { include RecordingStudioCache::EdgeCache::BatchJob }`. Including `BatchJob` only in `ApplicationJob` misses engine jobs that inherit `ActiveJob::Base` directly.
- Transaction safety from `0.9.0` stays: after-commit dispatch, including non-joinable transactions, and rollback fires nothing.
- The `:null` adapter stays the default. Dispatch stays synchronous after commit. Hosts that need a delay enqueue the CDN job themselves.

## [0.9.0] - 2026-12-24

### Added
- Global `edge_cache` config on `RecordingStudioCache.configuration`: `enabled` (default `false`), `max_age` (`0`), `s_maxage` (`300`), `stale_while_revalidate` (`60`), and `purge_adapter` (`:null` or a callable). YAML, `config.x`, `configure`, `to_h`, and `reset_configuration!` all carry these keys.
- Vendor-neutral helpers on `RecordingStudioCache::EdgeCache`: `cache_control`, `cache_tag`, `headers`, and `purge`.
- Transaction-safe purge dispatch. Inside a transaction the adapter runs after commit, including `requires_new: true` savepoints. Rollback drops that work. Disabled config and the `:null` adapter stay no-ops.
- `purge` accepts `recording`, `recording_id`, `root_id`, or `tags`. Identical payloads in one transaction call the adapter once.
- `purge_edge.recording_studio_cache` instrumentation with payload keys `recording_id`, `public_path`, `tags`, `reason`, and `event`.

### Changed
- README, gemspec, and install templates now split app `Rails.cache` plus generic edge-cache primitives (this gem), publishability policy (`RecordingStudio_publishable` / domain gems), and R2 static publish (`RecordingStudioArtifacts`).
- Cache tags reject commas, whitespace, and control characters. Host purge adapters handle their own errors so after-commit callbacks stay quiet.
- Dummy lockfile updates for Bundler Audit and Brakeman: `brakeman` `8.1.1`, `action_text-trix` `2.1.21`, `bootsnap` `1.27.1`, `crass` `1.0.10`, `kamal` `2.13.0`, `net-ssh` `8.3.0`, `puma` `8.2.1`, `rack` `3.2.9`, `rdoc` `8.2.0`, `websocket-driver` `0.9.2`, `websocket-extensions` `0.3.0`. Root lockfile follows the same `puma`, `rack`, `rdoc`, and websocket bumps.
- Root and dummy `.ruby-version` move from `3.3.6` to `3.3.14` so Brakeman's Ruby2Shell check (CVE-2026-132825) stays clean.

### Upgrade notes
- Minor bump to `0.9.0`. Existing `Rails.cache` keys, policies, TTLs, instrumentation, and `RateLimiter` are unchanged.
- Edge caching stays off until a host sets `config.edge_cache.enabled = true` and a purge adapter. No new runtime dependency and no migration in this gem.
- Sibling gems that emit public `Cache-Control` / `Cache-Tag` headers or CDN purges can call `RecordingStudioCache::EdgeCache` without going through Publishable controllers.

## [0.8.0] - 2026-11-19

### Changed
- Root and dummy GitHub pins move to Recording Studio `v7.8.0` (`~> 7.8`) and FlatPack `v0.2.0` (`~> 0.2`). Dummy siblings: Accessible `v0.55.0` (`~> 0.55`), Trashable `v1.2.3` (`~> 1.2`), Root Switchable `v0.16.1` (`~> 0.16`), Metrics `v0.9.2` (`~> 0.9`).
- The gemspec stays `recording_studio >= 7.0`, `< 8.0` and `rails >= 8.1.0`. Core `v7.8.0` is inside that range. `flat_pack` stays out of the gemspec.
- The dummy importmap drops the manual `flat_pack/heroicons` pin. The captured install page drops that pin and the `flat-pack--icon` controller.

### Upgrade notes
- Minor bump to `0.8.0`. Cache keys, policies, TTLs, instrumentation, and `RateLimiter` are unchanged. No new migration in this gem.
- Hosts MUST run the Recording Studio 7.4, 7.5 and 7.7 migrations if they have not. This dummy does not copy them.
- flat_pack 0.2.0 is supported; hosts moving to 0.2 must remove the manual `flat_pack/heroicons` importmap pin and any `flat-pack--icon` controller registration.

## [0.7.1] - 2026-11-18

### Changed
- Root and dummy GitHub pins move to the latest releases: Recording Studio `v7.7.1` and FlatPack `v0.1.378`. Dummy siblings: Accessible `v0.54.0`, Trashable `v1.2.0`, Root Switchable `v0.16.0`, Metrics `v0.9.1`.
- The gemspec stays `recording_studio >= 7.0`, `< 8.0` and `rails >= 8.1.0`. Core `v7.7.1` is inside that range.
- Root and dummy lockfiles use Puma `8.1.1` so Bundler Audit clears the `8.0.2` advisories (fixed in `>= 8.0.3`).

### Upgrade notes
- Patch bump to `0.7.1`. Cache keys, policies, TTLs, instrumentation, and `RateLimiter` are unchanged. No new migration in this gem.
- Hosts stay on Recording Studio `>= 7.0`, `< 8.0`. This repo's test app uses the tags above. Core `v7.4` through `v7.7` add the root-type creation index, the recording root invariant, and the replacement root index. Run those Recording Studio migrations in the host. This dummy does not copy them. Trashable `v1.2.0` adds `purge_at` and no longer ships its own hook registry; this gem does not call it.

## [0.7.0] - 2026-11-15

### Changed
- Recording Studio dependency is `>= 7.0`, `< 8.0`. Root and dummy pin is tag `v7.0.0`. Rails gemspec floor is `>= 8.1.0` (no pessimistic cap).
- Dummy sibling tags that can resolve with core 7: Accessible `v0.43.1`, Trashable `v0.16.1`, Root Switchable `v0.15.1`. Metrics stays `v0.8.0`. FlatPack stays tag `v0.1.366`.
- Seeds and tests that created roots call `create_root_recording!`. Lookups stay on `root_recording_for`. Dummy `authorize_write` allows a persisted user to start a root when `recording`, `root_recording`, and `parent_recording` are nil. Later writes still go through Accessible.
- Seeds find kept children with `Recording.kept`. Trashable 0.16 removed `recording_studio_trashable_kept_sql`.
- Dummy copies Recording Studio 6.9's `recording_studio_events.root_recording_id` migration. Event writes need that column. Core 7.0.0 adds no migration for the root split.
- Dummy root-switch scope lists Accessible `:view` roots.
- Dummy lockfile `msgpack` is `1.8.7` (CVE-2026-126366).

### Upgrade notes
- Minor bump to `0.7.0`. Cache keys, policies, TTLs, instrumentation, and `RateLimiter` are unchanged.
- Hosts need Recording Studio `>= 7.0`, `< 8.0`. `root_recording_for` no longer creates a root. Create with `create_root_recording!`.
- `authorize_write` receives `recording`, `root_recording`, and `parent_recording` as nil on that create. Allow it only for actors who may start a root.
- No new migration in this gem.

## [0.6.3] - 2026-11-05

### Changed
- Root and dummy lockfiles use Rails `8.1.4.1`. Rack stays `3.2.8`, nokogiri `1.19.7`, loofah `2.25.3`, rails-html-sanitizer `1.7.2`. Dummy `net-ssh` stays `7.3.8`.

### Upgrade notes
- Patch bump to `0.6.3`. Cache keys, policies, TTLs, instrumentation, `RateLimiter`, gemspec floors, and git pins are unchanged. Hosts should use Rails `8.1.4.1` or newer in the `~> 8.1.0` range.

## [0.6.2] - 2026-11-04

### Changed
- Root and dummy Recording Studio pin is tag `v6.3.0`. FlatPack pin is tag `v0.1.341`.
- Dummy sibling tags: Accessible `v0.24.0`, Root Switchable `v0.11.3`, Metrics `v0.7.1`. Trashable stays `v0.12.0`.

### Upgrade notes
- Patch bump to `0.6.2`. Cache keys, policies, TTLs, instrumentation, `RateLimiter`, gemspec floors (`recording_studio >= 6.1.0`, `rails ~> 8.1.0`), and `config.layout` are unchanged. Hosts can keep Recording Studio `>= 6.1.0`.

## [0.6.1] - 2026-11-02

### Changed
- Dummy Metrics pin is tag `v0.7.0`. The Bundler `Gem::Dependency` / `Gem::Specification` shim is gone.
- Dummy `/docs/install`, `/docs/methods`, and `/docs/config` copy describes Cache instead of GemTemplate placeholders.
- Dummy root-switch `internal_route?` rescues `ActionController::RoutingError` only.
- Root and dummy lockfiles use `rack` `3.2.8`.

### Upgrade notes
- Patch bump to `0.6.1`. Cache keys, policies, TTLs, instrumentation, and `RateLimiter` are unchanged.

## [0.6.0] - 2026-10-27

### Changed
- Recording Studio dependency is `>= 6.1.0` (root and dummy pin `v6.1.0`).
- FlatPack pin is ref `1fcbafe94f8eb118f0a22182f63f5110fcc97a56` (`0.1.319`). `flat_pack` is not a runtime dependency.
- Dummy sibling tags: Accessible `v0.22.0`, Trashable `v0.12.0`, Root Switchable `v0.11.0`, Metrics `v0.6.1`.
- `RecordingStudioCache::Configuration#layout` is `nil` by default. `layout=` validates with `RecordingStudio::Layout.accept`. `merge!` and `to_h` include it.
- The dummy host uses `recording_studio_layout` (Devise stays on `"application"`). Page titles come from `content_for :title` and `:subtitle`. Back/close uses `flat_pack_page_nav`. Right-side actions use `register_page_nav`.

### Added
- `test/support/widen_recording_studio_requirement.rb`, loaded before Bundler setup, so Metrics `v0.6.1` (still `recording_studio ~> 4.2`) resolves with 6.1.0.

### Upgrade notes
- Bump to `0.6.0`. Cache keys, policy names, TTLs, instrumentation payloads, and `RateLimiter` are unchanged.
- Hosts need Recording Studio `>= 6.1.0` and a FlatPack git source at `>= 0.1.315`. This gem still does not talk to Redis, Solid Cache, or Cloudflare.
- Set `config.layout` only when this surface should override `RecordingStudio.configuration.layout`. `nil` keeps the core default.

## [0.5.0] - 2026-10-13

### Added
- `RecordingStudioCache::RateLimiter` — shared rate limiter with `:null`,
  `:rails_cache`, and `:redis` backends (ported from RecordingStudioEmbeddable
  semantics). Returns `allowed?` / `blocked?`, `retry_after`, and `count`.
- Strategies: `:fixed` (calendar window bucket) and `:ttl` (rolling key expiry).
- `separator:` (default `":"`) and `storage_key:` so sibling gems can preserve
  legacy key shapes (e.g. Oauth `recording_studio_oauth/register/#{ip}`).
- `rescue_errors:` (default: connection/IO/timeout + `Redis::BaseError` when
  loaded). Pass `[StandardError]` for Embeddable / Downloadable / RootSwitchable.
- README mapping for Embeddable, Downloadable, RootSwitchable, Users OTP, and
  Oauth register limiters (including OTP key-migration note).

### Fixed
- `backend: :redis` without a client that responds to `eval` raises `ArgumentError`
  (including when the optional `redis` gem is missing) instead of silently allowing.
- Redis counters use one Lua `EVAL`: `INCR`, `EXPIRE` when `count == 1` or
  `TTL == -1`, return count + TTL — blocked `:ttl` hits no longer extend the
  window, and keys left without expiry get a TTL on the next hit.

### Upgrade notes
- Bump to `0.5.0`. No breaking changes to the existing fetch/invalidate API.
- Redis stays optional: `backend: :redis` requires `redis:` responding to `eval`.
  The `redis` gem is not a runtime dependency.
- Default `rescue_errors:` is narrow; siblings that rescue `StandardError` today
  should pass `rescue_errors: [StandardError]`.
- OTP switch PRs must not reuse keys that still hold a boolean `true` (increment
  would raise); use a new key or migrate/clear first.
- Sibling gems can switch their local limiters to this API in follow-up PRs;
  this release only adds the shared primitive.

## [0.4.0] - 2026-10-08

### Changed
- Root generation replaces integer tree versions. Public API: `root_generation_for`,
  `key_for(..., root_generation:)`, invalidate payload `root_generation`, key segment `rg`.
- Key schema bumped to `SCHEMA_VERSION = 2` (abandons `v1` / `tv` keys).
- Generation tokens are opaque UUIDs written with `unless_exist: true` on seed (no
  `increment`). Concurrent invalidation no longer races through a non-atomic fallback.
- Entry names no longer select a policy. Use `policy:` or `register_entry` /
  YAML `entry_policies`. Unknown keyword options raise `ArgumentError`.
- YAML / `policies=` merges into built-in policies (keeps `:default`) instead of replacing them.
- Headless install: no engine mount, no Tailwind `@source` steps, no migrations generator,
  no example capability, no engine `HomeController` routes.

### Added
- First-class `vary:` hash on fetch/read/write/delete/exist? (stable digest key segment `/v/{digest}`).
- Redis-backed CI service + concurrent invalidation / key-loss coverage.
- Read instrumentation `hit` uses `exist?` so cached `nil` is not reported as a miss.

### Removed
- `TreeVersion` / `tree_version_for` / `key_for(tree_version:)` / `tv` key segment.
- Template example capability, pages migration, migrations generator, `docs/gem_template/`.
- Committed `coverage/` and `test/dummy/coverage/` (gitignored).

### Upgrade notes
- Bump to `0.4.0`. Old `v1` cache keys are abandoned; no migration of Redis/Solid Cache keys.
- Replace `tree_version_for` with `root_generation_for` and `key_for(..., tree_version:)` with
  `root_generation:`. Treat generation values as opaque strings, not integers.
- Pass `policy:` or `register_entry` for non-default TTLs (`:api_payload` as an entry name
  alone no longer picks the `:api_payload` policy).
- Re-run `bin/rails generate recording_studio_cache:install` if you relied on engine mount
  or Tailwind `@source` lines from the old generator — remove those host lines; install is
  gem + optional initializer/YAML only.

## [0.3.0] - 2026-10-07

### Added
- Renamed gem identity `gem_template` → `recording_studio_cache`.
- App-side Rails.cache API: `fetch` / `read` / `write` / `delete` / `exist?` with recording + root scoping.
- Tree-version invalidation via `invalidate_tree!` (keys embed `{namespace}/v1/r/{root}/tv/{version}/…`).
- Named cache policies (`:default`, `:api_payload`, `:short`, `:long`) with `expires_in` + `race_ttl`.
- ActiveSupport::Notifications under `*.recording_studio_cache`.
- README boundary vs RecordingStudioArtifacts / Cloudflare; Solid Cache as host default (no Redis hard dependency).
- Dummy home demo + integration test for fetch/invalidate.

### Upgrade notes
- Hosts choose `Rails.cache` backend (Solid Cache recommended on DO App Platform). This gem does not provision Redis or CDN.

## [0.2.3] - 2026-10-01

### Changed
- Dummy and root GitHub tags: Recording Studio `v4.2.0` → `v4.2.1`, Accessible `v0.9.1` → `v0.10.1`, Root Switchable `v0.5.0` → `v0.5.1`, FlatPack `v0.1.177` → `v0.1.196`.
- Root and dummy lockfiles refreshed to current releases, including Rails `8.1.4`. The gem test suite requires `minitest-mock` because Minitest 6 moved `Object#stub` out of minitest.
- Dummy `image_processing` constraint `~> 1.2` → `~> 2.2`. `ruby-vips` is a direct dependency with `require: false`, because image_processing 2 treats the processor as optional and the app should boot before libvips is installed.
- Dummy schema includes the Accessible 0.10 `recording_studio_access_invitations` table.

### Fixed
- Dummy Tailwind now scans the installed FlatPack components and Recording Studio views. `tailwindcss:build` links those engines under `test/dummy/vendor/engines`, because git gems are checked out as `bundler/gems/<name>-<rev>` and the old `vendor/bundle/**/flatpack/` glob never matched.
- Dummy layouts load `flat_pack/application` (component CSS such as `.fp-button`) on both the Devise layout and the Recording Studio default layout.
- Dummy importmap pins `flat_pack/tiptap` and `flat_pack/local_time`, matching the FlatPack install contract.

### Upgrade notes
- Point host and dummy Gemfiles at Recording Studio `v4.2.1`, Accessible `v0.10.1`, Root Switchable `v0.5.1`, and FlatPack `v0.1.196`.
- Run `bin/rails generate recording_studio_accessible:migrations`, then `bin/rails db:migrate`, to add access invitations.
- Rebuild Tailwind after the FlatPack tag bump: `bin/rails tailwindcss:build`.
- Hosts still on `gem "image_processing", "~> 1.2"` should move to `~> 2.2` and add `gem "ruby-vips"` (or `gem "mini_magick"`).

## [0.2.2] - 2026-09-11

### Changed
- Gemspec `recording_studio` floor `~> 4.1` → `~> 4.2` so copied addons match Accessible 0.7+.
- Dummy Accessible tag `v0.6.0` → `v0.9.1`; FlatPack tag `v0.1.133` → `v0.1.177`. Recording Studio stays `v4.2.0`; Root Switchable stays `v0.5.0`.
- Root `Gemfile.lock` Rails `8.1.1` → `8.1.3.1` (with `json` `2.21.2`, `mail` `2.9.1`, `nokogiri` `1.19.4`) to match the dummy host lock and Active Storage CVE-2026-66066.
- Extra Cloud Agent skills now come from the plugin catalog (`skill-sources.json`) instead of a hardcoded extra URL. A missing or invalid catalog is skipped so Recording Studio skills still fetch. Failures still warn and exit 0.
- Docs and pin tests no longer mention `recording_studio/v3.0.0`, FlatPack `v0.1.133`, or Accessible `v0.6.0`.

### Added
- After skills, the Cloud Agent fetch hook lists plugin `*.mdc` rules from `RecordingStudio_cursor_plugin` into `.cursor/rules/` (gitignored, not packaged). A missing rules directory warns and skips. Failures still exit 0.
- Cloud Agent skill-fetch hook so copied addons load Recording Studio skills at Build time. `.cursor/environment.json` names the environment `recording-studio-gem-template`. `install` is `.cursor/install.sh`, which runs `.cursor/fetch-skills.sh` after provisioning. `snapshot` is omitted on purpose so Builds run install instead of reusing a laptop Personal snapshot. The script lists `recording-studio-*` skill ids from the public GitHub contents API and writes each `SKILL.md` into `.cursor/skills/` (gitignored, not packaged). Failures warn and still exit 0.
- Dummy Accessible migration for `depends_on_recording_id` (Accessible 0.8+).

### Upgrade notes
- Bump addon gemspecs to `spec.add_dependency "recording_studio", "~> 4.2"`.
- Point host/dummy Gemfiles at Accessible `v0.9.1` and FlatPack `v0.1.177` (Recording Studio tag stays `v4.2.0`).
- Run `bin/rails generate recording_studio_accessible:migrations` then `bin/rails db:migrate`. Do not hand-edit Accessible tables.
- Rebuild Tailwind after the FlatPack tag bump: `bin/rails tailwindcss:build`.
- Align root gem-suite `Gemfile.lock` Rails to `8.1.3.1` if it is still on `8.1.1`.

## [0.2.1] - 2026-09-01

### Added
- Full Cloud Agent development environment. `.cursor/install.sh` now provisions the whole stack at Build time on Cursor's default image — Ruby (pinned by `.ruby-version`), PostgreSQL 16, gem dependencies for both the gem and the dummy host app, the seeded dummy database, and compiled Tailwind/FlatPack CSS — then runs the existing `.cursor/fetch-skills.sh`. `snapshot` stays omitted so Builds run `install` as before.
- `.cursor/start.sh` per-boot hook that starts PostgreSQL and waits for readiness.
- `.cursor/environment.json` now declares `start` plus `rails-server` and `tailwind-watch` terminals and exposes port 3000, so a fresh Cloud Agent boots straight into a running, signed-in-ready dummy app.

### Notes
- The install script is idempotent; running it against a warm machine reuses the existing Ruby, packages, and gems.
- No gem runtime code changed. `.cursor/` files are excluded from the packaged gem.

## [0.2.0] - 2026-08-21

New addons copied from this template are born on Recording Studio 4.x.

### Added
- Gemspec dependency `recording_studio`, `~> 4.1`
- Dummy host wiring for Accessible (`enable_capability(:accessible, on: Workspace)`) and an opt-in `RecordingStudio::Capabilities::Example.to` mixin. `.to` wraps core 4.2.0 `include_for` (not a fourth verb, and not a raw `enable_capability` / `set_capability_options` path). Installing the gem does not enable the mixin globally; only dummy Workspace opts in.
- `bin/rename_gem` leftover-identity rewrite/verification for README, homepage, and changelog URLs that still say `RecordingStudioCache` or point at `bowerbird-app/recording_studio_cache`

### Changed
- Dummy GitHub tags: Recording Studio `v4.2.0`, Accessible `v0.6.0`, Root Switchable `v0.5.0`, FlatPack `v0.1.133`
- Dummy authenticated layout is Recording Studio's default layout plus FlatPack CSS/JS; Devise keeps its own sign-in layout
- Dummy app security pins: Rails `8.1.3.1`, `json` `2.21.2`, `mail` `2.9.1`, Brakeman `8.0.6`
- Require `RecordingStudio::Hooks` and `RecordingStudio::Services::BaseService` from core instead of shipping copies

### Removed
- Copied `lib/recording_studio_cache/hooks.rb` and `lib/recording_studio_cache/services/base_service.rb`
- Product-shipped `ExampleService`
- Custom `flat_pack_sidebar` authenticated shell

### Upgrade notes
- Point dummy or host Gemfiles at Recording Studio `v4.2.0` (not `recording_studio/v3.0.0`)
- Add `spec.add_dependency "recording_studio", "~> 4.1"` to addon gemspecs
- Include `RecordingStudio::UsesDefaultLayout` (or set `layout "recording_studio/default_layout"`) for authenticated screens
- Delete any copied Hooks or BaseService files and require the core classes
- Keep recordable declarations; they are required, not a v3-only concern
- If Accessible is bundled, call `RecordingStudio.enable_capability(:accessible, on: Workspace)` (or your root type)

## [0.1.2] - 2026-07-21

### Changed
- Bumped the dummy app FlatPack dependency from `v0.1.33` to `v0.1.129`

## [0.1.1] - 2026-04-28

### Changed
- Bumped the dummy app FlatPack dependency from `0.1.2` to `0.1.33` and pinned it by tag in `test/dummy/Gemfile`

## [0.1.0] - 2025-12-04

### Added
- Initial release
- Rails mountable engine structure
- PostgreSQL with UUID primary keys support
- TailwindCSS v4 integration
- GitHub Codespaces devcontainer configuration
- Docker Compose setup with PostgreSQL and Redis
- Install generator for host applications
- Comprehensive README and documentation
- Basic test suite with Minitest

[Unreleased]: https://github.com/bowerbird-app/RecordingStudio_cache/compare/v0.11.0...HEAD
[0.11.0]: https://github.com/bowerbird-app/RecordingStudio_cache/compare/v0.10.0...v0.11.0
[0.10.0]: https://github.com/bowerbird-app/RecordingStudio_cache/compare/v0.9.0...v0.10.0
[0.9.0]: https://github.com/bowerbird-app/RecordingStudio_cache/compare/v0.8.0...v0.9.0
[0.8.0]: https://github.com/bowerbird-app/RecordingStudio_cache/compare/v0.7.1...v0.8.0
[0.7.1]: https://github.com/bowerbird-app/RecordingStudio_cache/compare/v0.7.0...v0.7.1
[0.7.0]: https://github.com/bowerbird-app/RecordingStudio_cache/compare/v0.6.3...v0.7.0
[0.6.3]: https://github.com/bowerbird-app/RecordingStudio_cache/compare/v0.6.2...v0.6.3
[0.6.2]: https://github.com/bowerbird-app/RecordingStudio_cache/compare/v0.6.1...v0.6.2
[0.6.1]: https://github.com/bowerbird-app/RecordingStudio_cache/compare/v0.6.0...v0.6.1
[0.6.0]: https://github.com/bowerbird-app/RecordingStudio_cache/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/bowerbird-app/RecordingStudio_cache/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/bowerbird-app/RecordingStudio_cache/releases/tag/v0.4.0
[0.3.0]: https://github.com/bowerbird-app/RecordingStudio_cache/releases/tag/v0.3.0
[0.2.3]: https://github.com/bowerbird-app/RecordingStudio_cache/releases/tag/v0.2.3
[0.2.2]: https://github.com/bowerbird-app/recording_studio_cache/releases/tag/v0.2.2
[0.2.1]: https://github.com/bowerbird-app/recording_studio_cache/releases/tag/v0.2.1
[0.2.0]: https://github.com/bowerbird-app/recording_studio_cache/releases/tag/v0.2.0
[0.1.2]: https://github.com/bowerbird-app/recording_studio_cache/releases/tag/v0.1.2
[0.1.1]: https://github.com/bowerbird-app/recording_studio_cache/releases/tag/v0.1.1
[0.1.0]: https://github.com/bowerbird-app/recording_studio_cache/releases/tag/v0.1.0
