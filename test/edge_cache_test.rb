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
    assert_equal 100, settings.max_tags_per_request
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
      config.edge_cache.max_tags_per_request = 50
    end

    snapshot = RecordingStudioCache.configuration.to_h.fetch(:edge_cache)
    assert_equal true, snapshot.fetch(:enabled)
    assert_equal 10, snapshot.fetch(:max_age)
    assert_equal 120, snapshot.fetch(:s_maxage)
    assert_equal 15, snapshot.fetch(:stale_while_revalidate)
    assert_equal "Proc", snapshot.fetch(:purge_adapter)
    assert_equal 50, snapshot.fetch(:max_tags_per_request)

    RecordingStudioCache.reset_configuration!
    refute RecordingStudioCache.configuration.edge_cache.enabled?
    assert_equal :null, RecordingStudioCache.configuration.edge_cache.purge_adapter

    RecordingStudioCache.configuration.merge!(
      "edge_cache" => {
        "enabled" => true,
        "max_age" => 0,
        "s_maxage" => 300,
        "stale_while_revalidate" => 60,
        "purge_adapter" => "null",
        "max_tags_per_request" => 25
      }
    )

    settings = RecordingStudioCache.configuration.edge_cache
    assert settings.enabled?
    assert_equal :null, settings.purge_adapter
    assert_equal 25, settings.max_tags_per_request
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

    error = assert_raises(ArgumentError) { settings.max_tags_per_request = 0 }
    assert_match(/max_tags_per_request must be a positive Integer/, error.message)

    error = assert_raises(ArgumentError) { settings.max_tags_per_request = -1 }
    assert_match(/max_tags_per_request must be a positive Integer/, error.message)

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

  def test_custom_adapter_receives_batch_and_notification_outside_transaction
    RecordingStudioCache.configuration.edge_cache.enabled = true
    RecordingStudioCache.configuration.edge_cache.purge_adapter = ->(batch) { @received << batch }

    payload = RecordingStudioCache::EdgeCache.purge(
      recording_id: "rec-1",
      root_id: "root-1",
      public_path: "/posts/hello",
      tags: ["presskit"],
      reason: "revise",
      event: "revised"
    )

    expected_entry = {
      recording_id: "rec-1",
      public_path: "/posts/hello",
      tags: ["presskit", "rsc:rec:rec-1"],
      reason: "revise",
      event: "revised"
    }
    expected_batch = { tags: ["presskit", "rsc:rec:rec-1"], purges: [expected_entry] }
    assert_equal expected_entry, payload
    assert_equal [expected_batch], @received
    assert_equal 1, @events.size
    assert_equal "purge_edge.recording_studio_cache", @events.first.name
    assert_equal expected_batch, @events.first.payload.slice(:tags, :purges)
  end

  def test_recording_purge_excludes_root_tag_while_headers_keep_it
    recording = FakeRecording.new(id: "rec-1", root_recording_id: "root-1")
    RecordingStudioCache.configuration.namespace = "rsc"
    RecordingStudioCache.configuration.edge_cache.enabled = true
    RecordingStudioCache.configuration.edge_cache.purge_adapter = ->(batch) { @received << batch }

    headers = RecordingStudioCache::EdgeCache.headers(recording: recording, tags: ["presskit"])
    payload = RecordingStudioCache::EdgeCache.purge(recording: recording, tags: ["presskit"])

    assert_equal "presskit, rsc:rec:rec-1, rsc:root:root-1", headers.fetch("Cache-Tag")
    assert_equal ["presskit", "rsc:rec:rec-1"], payload.fetch(:tags)
    refute_includes payload.fetch(:tags), "rsc:root:root-1"
    assert_equal ["presskit", "rsc:rec:rec-1"], @received.first.fetch(:tags)
  end

  def test_root_wide_purge_includes_root_tag
    recording = FakeRecording.new(id: "rec-1", root_recording_id: "root-1")
    RecordingStudioCache.configuration.namespace = "rsc"
    RecordingStudioCache.configuration.edge_cache.enabled = true
    RecordingStudioCache.configuration.edge_cache.purge_adapter = ->(batch) { @received << batch }

    root_payload = RecordingStudioCache::EdgeCache.purge(root_id: "root-1", reason: "sitemap")
    scoped_payload = RecordingStudioCache::EdgeCache.purge(recording: recording, scope: :root, tags: ["presskit"])

    assert_equal ["rsc:root:root-1"], root_payload.fetch(:tags)
    assert_equal ["presskit", "rsc:rec:rec-1", "rsc:root:root-1"], scoped_payload.fetch(:tags)
    assert_equal ["rsc:root:root-1"], @received.first.fetch(:tags)
    assert_equal ["presskit", "rsc:rec:rec-1", "rsc:root:root-1"], @received.last.fetch(:tags)
  end

  def test_purge_scope_root_requires_a_root_and_rejects_unknown_scope
    RecordingStudioCache.configuration.edge_cache.enabled = true
    RecordingStudioCache.configuration.edge_cache.purge_adapter = ->(_batch) {}

    error = assert_raises(ArgumentError) { RecordingStudioCache::EdgeCache.purge(tags: ["presskit"], scope: :root) }
    assert_match(/scope: :root requires recording or root_id/, error.message)

    error = assert_raises(ArgumentError) { RecordingStudioCache::EdgeCache.purge(root_id: "root-1", scope: :tree) }
    assert_match(/scope must be :root/, error.message)
  end

  def test_more_than_max_tags_are_chunked_across_adapter_calls
    RecordingStudioCache.configuration.edge_cache.enabled = true
    RecordingStudioCache.configuration.edge_cache.purge_adapter = ->(batch) { @received << batch }
    tags = 101.times.map { |index| format("tag-%03d", index) }

    RecordingStudioCache::EdgeCache.purge(tags: tags, reason: "bulk", event: "purged")

    assert_equal 2, @received.size
    assert_equal 100, @received.first.fetch(:tags).size
    assert_equal 1, @received.last.fetch(:tags).size
    received_tags = @received.flat_map { |batch| batch.fetch(:tags) }
    assert_equal tags.sort, received_tags
    assert_equal 2, @events.size
    assert_equal @received.first.fetch(:tags), @events.first.payload.fetch(:tags)
    assert_equal 1, @received.first.fetch(:purges).size
    assert_empty @received.last.fetch(:purges)
  end

  def test_max_tags_per_request_controls_chunk_size
    RecordingStudioCache.configuration.edge_cache.enabled = true
    RecordingStudioCache.configuration.edge_cache.max_tags_per_request = 2
    RecordingStudioCache.configuration.edge_cache.purge_adapter = ->(batch) { @received << batch }

    RecordingStudioCache::EdgeCache.purge(tags: %w[a b c])

    received_tags = @received.map { |batch| batch.fetch(:tags) }
    assert_equal [%w[a b], %w[c]], received_tags
    assert_equal 1, @received.first.fetch(:purges).size
    assert_empty @received.last.fetch(:purges)
  end

  def test_each_purge_entry_belongs_to_exactly_one_chunk
    RecordingStudioCache.configuration.edge_cache.enabled = true
    RecordingStudioCache.configuration.edge_cache.max_tags_per_request = 2
    RecordingStudioCache.configuration.edge_cache.purge_adapter = ->(batch) { @received << batch }

    RecordingStudioCache::EdgeCache.batch do
      RecordingStudioCache::EdgeCache.purge(recording_id: "rec-a", public_path: "/a", tags: ["shared"])
      RecordingStudioCache::EdgeCache.purge(recording_id: "rec-b", public_path: "/b", tags: ["shared"])
      RecordingStudioCache::EdgeCache.purge(recording_id: "rec-c", public_path: "/c", tags: ["shared"])
    end

    assigned_ids = @received.flat_map { |batch| batch.fetch(:purges).map { |entry| entry.fetch(:recording_id) } }
    assigned_paths = @received.flat_map { |batch| batch.fetch(:purges).map { |entry| entry.fetch(:public_path) } }
    purge_count = @received.sum { |batch| batch.fetch(:purges).size }
    assert_equal %w[rec-a rec-b rec-c], assigned_ids
    assert_equal %w[/a /b /c], assigned_paths
    assert_equal assigned_ids.uniq, assigned_ids
    assert(@received.all? { |batch| batch.fetch(:tags).size <= 2 })
    assert_equal 3, purge_count
  end

  def test_batch_coalesces_purges_outside_a_transaction
    RecordingStudioCache.configuration.edge_cache.enabled = true
    RecordingStudioCache.configuration.edge_cache.purge_adapter = ->(batch) { @received << batch }

    result = RecordingStudioCache::EdgeCache.batch do
      RecordingStudioCache::EdgeCache.purge(recording_id: "rec-a", public_path: "/a")
      RecordingStudioCache::EdgeCache.purge(recording_id: "rec-b", public_path: "/b")
      :done
    end

    purged_ids = @received.first.fetch(:purges).map { |entry| entry.fetch(:recording_id) }
    assert_equal :done, result
    assert_equal 1, @received.size
    assert_equal %w[rec-a rec-b], purged_ids
    assert_equal ["rsc:rec:rec-a", "rsc:rec:rec-b"], @received.first.fetch(:tags)
  end

  def test_nested_batch_dispatches_once_at_the_outer_block
    RecordingStudioCache.configuration.edge_cache.enabled = true
    RecordingStudioCache.configuration.edge_cache.purge_adapter = ->(batch) { @received << batch }

    RecordingStudioCache::EdgeCache.batch do
      RecordingStudioCache::EdgeCache.purge(recording_id: "rec-outer")
      RecordingStudioCache::EdgeCache.batch do
        RecordingStudioCache::EdgeCache.purge(recording_id: "rec-inner")
        assert_empty @received
      end
      assert_empty @received
    end

    purged_ids = @received.first.fetch(:purges).map { |entry| entry.fetch(:recording_id) }
    assert_equal 1, @received.size
    assert_equal %w[rec-outer rec-inner], purged_ids
  end

  def test_batch_without_a_block_raises
    error = assert_raises(ArgumentError) { RecordingStudioCache::EdgeCache.batch }
    assert_match(/requires a block/, error.message)
  end

  def test_batch_without_a_block_does_not_close_an_outer_batch
    RecordingStudioCache.configuration.edge_cache.enabled = true
    RecordingStudioCache.configuration.edge_cache.purge_adapter = ->(batch) { @received << batch }

    RecordingStudioCache::EdgeCache.batch do
      RecordingStudioCache::EdgeCache.purge(recording_id: "rec-outer")
      error = assert_raises(ArgumentError) { RecordingStudioCache::EdgeCache.batch }
      assert_match(/requires a block/, error.message)
      assert_empty @received
    end

    purged_ids = @received.first.fetch(:purges).map { |entry| entry.fetch(:recording_id) }
    assert_equal 1, @received.size
    assert_equal ["rec-outer"], purged_ids
  end

  def test_failed_batch_still_dispatches_purges_issued_outside_a_transaction
    RecordingStudioCache.configuration.edge_cache.enabled = true
    RecordingStudioCache.configuration.edge_cache.purge_adapter = ->(batch) { @received << batch }

    error = assert_raises(RuntimeError) do
      RecordingStudioCache::EdgeCache.batch do
        RecordingStudioCache::EdgeCache.purge(recording_id: "rec-fail")
        raise "stop"
      end
    end

    purged_ids = @received.first.fetch(:purges).map { |entry| entry.fetch(:recording_id) }
    assert_equal "stop", error.message
    assert_equal 1, @received.size
    assert_equal ["rec-fail"], purged_ids
  end

  def test_inner_batch_raise_still_flushes_when_outer_rescues
    RecordingStudioCache.configuration.edge_cache.enabled = true
    RecordingStudioCache.configuration.edge_cache.purge_adapter = ->(batch) { @received << batch }

    RecordingStudioCache::EdgeCache.batch do
      RecordingStudioCache::EdgeCache.batch do
        RecordingStudioCache::EdgeCache.purge(recording_id: "rec-inner")
        raise "inner"
      end
    rescue RuntimeError
      RecordingStudioCache::EdgeCache.purge(recording_id: "rec-outer")
    end

    purged_ids = @received.first.fetch(:purges).map { |entry| entry.fetch(:recording_id) }
    assert_equal 1, @received.size
    assert_equal %w[rec-inner rec-outer], purged_ids
  end

  def test_batch_flush_failure_keeps_the_original_error
    RecordingStudioCache.configuration.edge_cache.enabled = true
    reported = []
    RecordingStudioCache.configuration.edge_cache.purge_adapter = ->(_batch) { raise "cdn down" }
    error_subscriber = subscribe_reported_errors(reported)

    error = assert_raises(RuntimeError) do
      RecordingStudioCache::EdgeCache.batch do
        RecordingStudioCache::EdgeCache.purge(recording_id: "rec-flush-fail")
        raise "stop"
      end
    end

    assert_equal "stop", error.message
    assert(reported.any? { |entry| entry.message == "cdn down" }) if error_subscriber
    assert_equal "cdn down", notification_exception_message(@events.first)
  ensure
    Rails.error.unsubscribe(error_subscriber) if error_subscriber
  end

  def test_batch_job_helper_coalesces_purges_from_one_perform
    require "active_job"
    RecordingStudioCache.configuration.edge_cache.enabled = true
    RecordingStudioCache.configuration.edge_cache.purge_adapter = ->(batch) { @received << batch }
    job_class = Class.new(ActiveJob::Base) do
      include RecordingStudioCache::EdgeCache::BatchJob

      def perform
        RecordingStudioCache::EdgeCache.purge(recording_id: "rec-job-a", public_path: "/a")
        RecordingStudioCache::EdgeCache.purge(recording_id: "rec-job-b", public_path: "/b")
      end
    end

    job_class.perform_now
    purged_ids = @received.first.fetch(:purges).map { |entry| entry.fetch(:recording_id) }

    assert_equal 1, @received.size
    assert_equal %w[rec-job-a rec-job-b], purged_ids
  end

  def test_middleware_coalesces_purges_from_one_request
    RecordingStudioCache.configuration.edge_cache.enabled = true
    RecordingStudioCache.configuration.edge_cache.purge_adapter = ->(batch) { @received << batch }
    app = lambda do |_env|
      RecordingStudioCache::EdgeCache.purge(recording_id: "rec-mw-a", public_path: "/a")
      RecordingStudioCache::EdgeCache.purge(recording_id: "rec-mw-b", public_path: "/b")
      [200, { "content-type" => "text/plain" }, ["ok"]]
    end

    status, = RecordingStudioCache::EdgeCache::BatchMiddleware.new(app).call({})
    purged_ids = @received.first.fetch(:purges).map { |entry| entry.fetch(:recording_id) }

    assert_equal 200, status
    assert_equal 1, @received.size
    assert_equal %w[rec-mw-a rec-mw-b], purged_ids
  end

  def test_middleware_closes_the_response_body_when_flush_raises
    RecordingStudioCache.configuration.edge_cache.enabled = true
    RecordingStudioCache.configuration.edge_cache.purge_adapter = ->(_batch) { raise "cdn down" }
    closed = false
    body = Object.new
    body.define_singleton_method(:each) { |&block| block.call("ok") }
    body.define_singleton_method(:close) { closed = true }
    app = lambda do |_env|
      RecordingStudioCache::EdgeCache.purge(recording_id: "rec-mw-close", public_path: "/c")
      [200, { "content-type" => "text/plain" }, body]
    end

    error = assert_raises(RuntimeError) do
      RecordingStudioCache::EdgeCache::BatchMiddleware.new(app).call({})
    end

    assert_equal "cdn down", error.message
    assert closed
  end

  def test_first_failed_chunk_still_dispatches_later_chunks_and_reraises
    RecordingStudioCache.configuration.edge_cache.enabled = true
    RecordingStudioCache.configuration.edge_cache.max_tags_per_request = 1
    calls = []
    reported = []
    RecordingStudioCache.configuration.edge_cache.purge_adapter = lambda do |batch|
      calls << batch
      raise "cdn down" if calls.size == 1
    end
    error_subscriber = subscribe_reported_errors(reported)

    error = assert_raises(RuntimeError) do
      RecordingStudioCache::EdgeCache.purge(tags: %w[alpha beta], reason: "bulk", event: "purged")
    end

    dispatched_tags = calls.map { |batch| batch.fetch(:tags) }
    assert_equal "cdn down", error.message
    assert_equal 2, calls.size
    assert_equal [%w[alpha], %w[beta]], dispatched_tags
    assert_equal 2, @events.size
    assert_equal "cdn down", notification_exception_message(@events.first)
    assert(reported.any? { |entry| entry.message == "cdn down" }) if error_subscriber
  ensure
    Rails.error.unsubscribe(error_subscriber) if error_subscriber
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
    assert_equal(
      [
        { tags: ["rsc:root:root-1"], purges: [root_payload] },
        { tags: ["presskit"], purges: [tag_payload] }
      ],
      @received
    )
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

  private

  def subscribe_reported_errors(reported)
    return unless defined?(Rails) && Rails.respond_to?(:error) && Rails.error.respond_to?(:subscribe)

    subscriber = Object.new
    subscriber.define_singleton_method(:report) do |error, **_kwargs|
      reported << error
    end
    Rails.error.subscribe(subscriber)
    subscriber
  end

  def notification_exception_message(event)
    exception = event.payload[:exception_object] || event.payload[:exception]
    return exception.message if exception.respond_to?(:message)
    return exception.last if exception.is_a?(Array)

    exception.to_s
  end
end
