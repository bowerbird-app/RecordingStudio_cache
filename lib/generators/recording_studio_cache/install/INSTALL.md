===============================================================================

RecordingStudioCache has been installed.

This gem wraps Rails.cache for recording-scoped app payloads and ships
vendor-neutral Cache-Control / Cache-Tag / purge primitives. It is headless
(no engine mount or product UI). Publishability policy belongs to
RecordingStudio_publishable / domain gems. Static HTML/JSON/YAML publish to
Cloudflare R2 belongs to RecordingStudioArtifacts.

Next steps:
1. Ensure the host sets a cache store (Solid Cache recommended on DO App Platform).
2. Edit config/initializers/recording_studio_cache.rb for namespace/policies/entries.
3. Call RecordingStudioCache.fetch(recording, :api_payload, policy: :api_payload) { … }.
4. Leave edge_cache.enabled false until a public surface needs CDN headers or purge.

===============================================================================
