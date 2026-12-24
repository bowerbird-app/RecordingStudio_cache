# frozen_string_literal: true

require "test_helper"
require "securerandom"

class EdgeCacheTest < Minitest::Test
  FakeRecording = Struct.new(:id, :root_recording_id, keyword_init: true)

  def setup
    RecordingStudioCache.reset_configuration!
    @received = []
    @events = []
    @subscriber = ActiveSupport::Notifications.subscribe("purge_edge.recording_studio_cache") do |*args|
      @events << ActiveSupport::Notifications::Event.new(*args)
    end
  end

  def teardown
    ActiveSupport::Notifications.unsubscribe(@subscriber)
    RecordingStudioCache.reset_configuration!
  end

  def test_edge_cache_defaults_are_off
    settings = RecordingStudioCache.configuration.edge_cache

    refute settings.enabled?
    assert_equal 0, settings.max_age
    assert_equal 300, settings.s_maxage
    assert_equal 60, settings.stale_while_revalidate
    assert_equal :null, settings.purge_adapter
    refute settings.dispatch?
  end

  def test_configure_yaml_and_to_h_round_trip_edge_cache
    adapter = ->(payload) { @received << payload }

    RecordingStudioCache.configure do |config|
      config.namespace = "edge"
      config.edge_cache.enabled = true
      config.edge_cache.max_age = 10
      config.edge_cache.s_maxage = 120
      config.edge_cache.stale_while_revalidate = 15
      config.edge_cache.purge_adapter = adapter
    end

    snapshot = RecordingStudioCache.configuration.to_h.fetch(:edge_cache)
    assert_equal true, snapshot.fetch(:enabled)
    assert_equal 10, snapshot.fetch(:max_age)
    assert_equal 120, snapshot.fetch(:s_maxage)
    assert_equal 15, snapshot.fetch(:stale_while_revalidate)
    assert_equal "Proc", snapshot.fetch(:purge_adapter)

    RecordingStudioCache.reset_configuration!
    refute RecordingStudioCache.configuration.edge_cache.enabled?
    assert_equal :null, RecordingStudioCache.configuration.edge_cache.purge_adapter

    RecordingStudioCache.configuration.merge!(
      "edge_cache" => {
        "enabled" => true,
        "max_age" => 0,
        "s_maxage" => 300,
        "stale_while_revalidate" => 60,
        "purge_adapter" => "null"
      }
    )

    settings = RecordingStudioCache.configuration.edge_cache
    assert settings.enabled?
    assert_equal :null, settings.purge_adapter
    refute settings.dispatch?
  end

  def test_invalid_edge_cache_options_and_adapter_raise
    settings = RecordingStudioCache.configuration.edge_cache

    error = assert_raises(ArgumentError) { settings.enabled = "yes" }
    assert_match(/enabled must be true or false/, error.message)

    error = assert_raises(ArgumentError) { settings.max_age = -1 }
    assert_match(/max_age must be a non-negative Integer/, error.message)

    error = assert_raises(ArgumentError) { settings.purge_adapter = :cloudflare }
    assert_match(/purge_adapter must be :null or respond to #call/, error.message)

    error = assert_raises(ArgumentError) { settings.purge_adapter = Object.new }
    assert_match(/purge_adapter must be :null or respond to #call/, error.message)

    error = assert_raises(ArgumentError) { settings.merge!(unknown: true) }
    assert_match(/unknown edge_cache option: unknown/, error.message)

    error = assert_raises(ArgumentError) { RecordingStudioCache.configuration.edge_cache = "nope" }
    assert_match(/edge_cache must be a Hash/, error.message)
  end

  def test_cache_control_uses_defaults_and_overrides
    assert_equal(
      "public, max-age=0, s-maxage=300, stale-while-revalidate=60",
      RecordingStudioCache::EdgeCache.cache_control
    )
    assert_equal(
      "private, max-age=30, s-maxage=90, stale-while-revalidate=5",
      RecordingStudioCache::EdgeCache.cache_control(
        max_age: 30,
        s_maxage: 90,
        stale_while_revalidate: 5,
        public: false
      )
    )

    RecordingStudioCache.configuration.edge_cache.max_age = 12
    assert_equal(
      "public, max-age=12, s-maxage=300, stale-while-revalidate=60",
      RecordingStudioCache::EdgeCache.cache_control
    )
  end

  def test_cache_tag_is_stable_deduplicated_and_aligned_with_key_builder
    root_id = "root-1"
    recording = FakeRecording.new(id: "rec-9", root_recording_id: root_id)
    RecordingStudioCache.configuration.namespace = "rsc"

    from_recording = RecordingStudioCache::EdgeCache.cache_tag(recording: recording, tags: ["zeta", "rsc:root:root-1"])
    from_ids = RecordingStudioCache::EdgeCache.cache_tag(
      root_id: root_id,
      recording_id: recording.id,
      tags: ["zeta", " zeta ", ""]
    )

    expected = "rsc:rec:rec-9, rsc:root:root-1, zeta"
    assert_equal expected, from_recording
    assert_equal expected, from_ids
    assert_equal root_id, RecordingStudioCache::KeyBuilder.root_id_for(recording)
  end

  def test_headers_are_empty_until_enabled_and_helpers_stay_callable
    recording = FakeRecording.new(id: "rec-1", root_recording_id: "root-1")

    assert_equal({}, RecordingStudioCache::EdgeCache.headers(recording: recording))
    assert_equal "rsc:rec:rec-1, rsc:root:root-1", RecordingStudioCache::EdgeCache.cache_tag(recording: recording)

    RecordingStudioCache.configuration.edge_cache.enabled = true
    headers = RecordingStudioCache::EdgeCache.headers(recording: recording)

    assert_equal "public, max-age=0, s-maxage=300, stale-while-revalidate=60", headers.fetch("Cache-Control")
    assert_equal "rsc:rec:rec-1, rsc:root:root-1", headers.fetch("Cache-Tag")
  end

  def test_disabled_and_null_adapter_are_noops
    adapter_calls = 0
    adapter = ->(_payload) { adapter_calls += 1 }

    result = RecordingStudioCache::EdgeCache.purge(recording_id: "rec-1", public_path: "/p", reason: "revise",
                                                   event: "revised")
    assert_nil result
    assert_equal 0, adapter_calls
    assert_empty @events

    RecordingStudioCache.configuration.edge_cache.enabled = true
    RecordingStudioCache.configuration.edge_cache.purge_adapter = adapter
    RecordingStudioCache.configuration.edge_cache.purge_adapter = :null

    result = RecordingStudioCache::EdgeCache.purge(recording_id: "rec-1")
    assert_nil result
    assert_equal 0, adapter_calls
    assert_empty @events
  end

  def test_custom_adapter_receives_standard_payload_and_notification_outside_transaction
    RecordingStudioCache.configuration.edge_cache.enabled = true
    RecordingStudioCache.configuration.edge_cache.purge_adapter = ->(payload) { @received << payload }

    payload = RecordingStudioCache::EdgeCache.purge(
      recording_id: "rec-1",
      root_id: "root-1",
      public_path: "/posts/hello",
      tags: ["presskit"],
      reason: "revise",
      event: "revised"
    )

    expected = {
      recording_id: "rec-1",
      public_path: "/posts/hello",
      tags: ["presskit", "rsc:rec:rec-1", "rsc:root:root-1"],
      reason: "revise",
      event: "revised"
    }
    assert_equal expected, payload
    assert_equal [expected], @received
    assert_equal 1, @events.size
    assert_equal "purge_edge.recording_studio_cache", @events.first.name
    assert_equal expected, @events.first.payload.slice(:recording_id, :public_path, :tags, :reason, :event)
  end

  def test_purge_requires_recording_recording_id_root_id_or_tags
    RecordingStudioCache.configuration.edge_cache.enabled = true
    RecordingStudioCache.configuration.edge_cache.purge_adapter = ->(_payload) {}

    error = assert_raises(ArgumentError) { RecordingStudioCache::EdgeCache.purge(public_path: "/x") }
    assert_match(/purge requires recording, recording_id, root_id, or tags/, error.message)

    error = assert_raises(ArgumentError) { RecordingStudioCache::EdgeCache.purge(tags: ["", "  "]) }
    assert_match(/purge requires recording, recording_id, root_id, or tags/, error.message)
  end

  def test_purge_accepts_root_id_or_tags_without_recording
    RecordingStudioCache.configuration.edge_cache.enabled = true
    RecordingStudioCache.configuration.edge_cache.purge_adapter = ->(payload) { @received << payload }
    RecordingStudioCache.configuration.namespace = "rsc"

    root_payload = RecordingStudioCache::EdgeCache.purge(root_id: "root-1", reason: "sitemap", event: "purged")
    tag_payload = RecordingStudioCache::EdgeCache.purge(tags: ["presskit"], reason: "api", event: "purged")

    assert_nil root_payload.fetch(:recording_id)
    assert_equal ["rsc:root:root-1"], root_payload.fetch(:tags)
    assert_nil tag_payload.fetch(:recording_id)
    assert_equal ["presskit"], tag_payload.fetch(:tags)
    assert_equal [root_payload, tag_payload], @received
  end

  def test_cache_tag_rejects_commas_whitespace_and_control_characters
    error = assert_raises(ArgumentError) do
      RecordingStudioCache::EdgeCache.cache_tag(root_id: "root-1", tags: ["press,kit"])
    end
    assert_match(/commas, whitespace, or control characters/, error.message)

    error = assert_raises(ArgumentError) do
      RecordingStudioCache::EdgeCache.cache_tag(root_id: "root-1", tags: ["press kit"])
    end
    assert_match(/commas, whitespace, or control characters/, error.message)

    error = assert_raises(ArgumentError) do
      RecordingStudioCache::EdgeCache.cache_tag(root_id: "root-1", tags: ["press\nkit"])
    end
    assert_match(/commas, whitespace, or control characters/, error.message)

    error = assert_raises(ArgumentError) do
      RecordingStudioCache::EdgeCache.cache_tag(root_id: "root-1", tags: ["press\rkit"])
    end
    assert_match(/commas, whitespace, or control characters/, error.message)

    error = assert_raises(ArgumentError) do
      RecordingStudioCache::EdgeCache.cache_tag(root_id: "root-1", tags: ["press\tkit"])
    end
    assert_match(/commas, whitespace, or control characters/, error.message)

    error = assert_raises(ArgumentError) do
      RecordingStudioCache::EdgeCache.cache_tag(root_id: "root-1", tags: ["press\u0001kit"])
    end
    assert_match(/commas, whitespace, or control characters/, error.message)
  end
end
