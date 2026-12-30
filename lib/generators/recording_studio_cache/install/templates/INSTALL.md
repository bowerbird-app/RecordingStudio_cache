RecordingStudioCache install complete.

Next steps:

1. Review `config/initializers/recording_studio_cache.rb` (namespace, policies, entry→policy registry, optional `edge_cache`).
2. Configure the host `Rails.cache` backend (Solid Cache recommended on DO App Platform; Redis optional).
3. Optional: `config/recording_studio_cache.yml` for environment-specific settings.
4. Use `RecordingStudioCache.fetch(recording, :api_payload, policy: :api_payload) { … }` from host code or sibling gems.
5. Or `config.register_entry :api_payload, policy: :api_payload` so the entry name maps to a policy.
6. Call `RecordingStudioCache.invalidate_tree!(root)` after tree mutations.
7. Public surfaces may call `RecordingStudioCache::EdgeCache.headers` and `.purge` after setting `config.edge_cache.enabled = true`.
8. Optional: `config.middleware.use RecordingStudioCache::EdgeCache::BatchMiddleware` and `ActiveSupport.on_load(:active_job) { include RecordingStudioCache::EdgeCache::BatchJob }` so one request or job coalesces purges. Including `BatchJob` only in `ApplicationJob` misses engine jobs that inherit `ActiveJob::Base`.

This gem is headless (no engine mount, no UI). Publishability, drafts, embargo, and
viewer security belong to RecordingStudio_publishable / domain gems. Static
HTML/JSON/YAML publish to Cloudflare R2 belongs to RecordingStudioArtifacts.
