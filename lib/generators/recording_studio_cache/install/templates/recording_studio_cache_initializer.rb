# frozen_string_literal: true

# App-side cache helpers over Rails.cache. This gem does not configure the
# cache backend — the host chooses Solid Cache (recommended on DO App Platform),
# Redis, memory, or null. Do not hard-require Redis for this gem.
#
# This gem also builds vendor-neutral Cache-Control / Cache-Tag headers and
# dispatches CDN purges through a host adapter. Publishability, drafts, embargo,
# and viewer security stay in RecordingStudio_publishable / domain gems.
# Static HTML/JSON/YAML publish to Cloudflare R2 stays in RecordingStudioArtifacts.
RecordingStudioCache.configure do |config|
  # Key namespace prefix (default: "rsc")
  # config.namespace = "rsc"

  # Optional dedicated store; defaults to Rails.cache
  # config.cache_store = Rails.cache

  # Named policies (ttl + race_condition_ttl for stampede-friendly fetch)
  # config.register_policy :api_payload, expires_in: 1.minute, race_ttl: 2.seconds
  # config.register_policy :dashboard, expires_in: 30.seconds, race_ttl: 2.seconds

  # Entry names do not imply a policy. Map them explicitly, or pass policy: per call.
  # config.register_entry :api_payload, policy: :api_payload

  # Edge cache is off until a public surface opts in. Non-CDN hosts keep :null.
  # config.edge_cache.enabled = true
  # config.edge_cache.max_age = 0
  # config.edge_cache.s_maxage = 300
  # config.edge_cache.stale_while_revalidate = 60
  # config.edge_cache.purge_adapter = :null
  # config.edge_cache.purge_adapter = ->(batch) { CdnPurge.call(batch) }
  # config.edge_cache.max_tags_per_request = 100
end

# Optional: coalesce purges from every ActiveJob, including engine jobs that
# inherit ActiveJob::Base. Including BatchJob only in ApplicationJob misses those.
# ActiveSupport.on_load(:active_job) { include RecordingStudioCache::EdgeCache::BatchJob }
