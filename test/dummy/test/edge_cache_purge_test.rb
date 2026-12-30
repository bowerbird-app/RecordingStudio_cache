# frozen_string_literal: true

require "test_helper"

class EdgeCachePurgeTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @original_configuration = RecordingStudioCache.instance_variable_get(:@configuration)
    RecordingStudioCache.reset_configuration!
    @received = []
    RecordingStudioCache.configure do |config|
      config.edge_cache.enabled = true
      config.edge_cache.purge_adapter = ->(batch) { @received << batch }
    end
  end

  teardown do
    RecordingStudioCache.instance_variable_set(:@configuration, @original_configuration)
  end

  test "committed transaction dispatches once after commit" do
    ActiveRecord::Base.connection.transaction do
      RecordingStudioCache::EdgeCache.purge(recording_id: "rec-commit", public_path: "/c", reason: "revise",
                                            event: "revised")
      assert_empty @received
    end

    assert_equal 1, @received.size
    assert_equal ["rec-commit"], purged_recording_ids
    assert_equal ["rsc:rec:rec-commit"], @received.first.fetch(:tags)
  end

  test "rolled back transaction does not dispatch and later commit still flushes" do
    ActiveRecord::Base.connection.transaction do
      RecordingStudioCache::EdgeCache.purge(recording_id: "rec-rollback", public_path: "/r", reason: "revise",
                                            event: "revised")
      raise ActiveRecord::Rollback
    end

    assert_empty @received

    ActiveRecord::Base.connection.transaction do
      RecordingStudioCache::EdgeCache.purge(recording_id: "rec-after", public_path: "/a", reason: "revise",
                                            event: "revised")
      assert_empty @received
    end

    assert_equal ["rec-after"], purged_recording_ids
  end

  test "savepoint rollback drops inner purge and savepoint commit waits for outer commit" do
    ActiveRecord::Base.connection.transaction do
      ActiveRecord::Base.connection.transaction(requires_new: true) do
        RecordingStudioCache::EdgeCache.purge(recording_id: "rec-inner-rollback", public_path: "/i",
                                              reason: "revise", event: "revised")
        raise ActiveRecord::Rollback
      end

      assert_empty @received

      ActiveRecord::Base.connection.transaction(requires_new: true) do
        RecordingStudioCache::EdgeCache.purge(recording_id: "rec-inner-commit", public_path: "/i",
                                              reason: "revise", event: "revised")
        assert_empty @received
      end

      assert_empty @received
    end

    assert_equal ["rec-inner-commit"], purged_recording_ids
  end

  test "outside transaction dispatches immediately" do
    refute ActiveRecord::Base.connection.transaction_open?

    RecordingStudioCache::EdgeCache.purge(recording_id: "rec-now", public_path: "/n", reason: "manual",
                                          event: "purged")

    assert_equal 1, @received.size
    assert_equal ["rec-now"], purged_recording_ids
  end

  test "dummy boot keeps edge cache off by default" do
    settings = @original_configuration.edge_cache
    refute settings.enabled?
    assert_equal :null, settings.purge_adapter
    assert_equal 100, settings.max_tags_per_request
  end

  test "outer requires_new rollback drops inner savepoint purge" do
    ActiveRecord::Base.connection.transaction(requires_new: true) do
      ActiveRecord::Base.connection.transaction(requires_new: true) do
        RecordingStudioCache::EdgeCache.purge(recording_id: "rec-nested", public_path: "/n",
                                              reason: "revise", event: "revised")
      end

      assert_empty @received
      raise ActiveRecord::Rollback
    end

    assert_empty @received
  end

  test "top-level requires_new rollback does not leak and later commit flushes" do
    ActiveRecord::Base.connection.transaction(requires_new: true) do
      RecordingStudioCache::EdgeCache.purge(recording_id: "rec-top-rollback", public_path: "/t",
                                            reason: "revise", event: "revised")
      raise ActiveRecord::Rollback
    end

    assert_empty @received

    ActiveRecord::Base.connection.transaction(requires_new: true) do
      RecordingStudioCache::EdgeCache.purge(recording_id: "rec-top-commit", public_path: "/t",
                                            reason: "revise", event: "revised")
      assert_empty @received
    end

    assert_equal ["rec-top-commit"], purged_recording_ids
  end

  test "non-joinable rollback does not purge and later commit still flushes" do
    ActiveRecord::Base.connection.transaction(requires_new: true, joinable: false) do
      RecordingStudioCache::EdgeCache.purge(recording_id: "rec-unjoinable", public_path: "/u",
                                            reason: "revise", event: "revised")
      raise ActiveRecord::Rollback
    end

    assert_empty @received

    ActiveRecord::Base.connection.transaction do
      RecordingStudioCache::EdgeCache.purge(recording_id: "rec-after-unjoinable", public_path: "/u",
                                            reason: "revise", event: "revised")
    end

    assert_equal ["rec-after-unjoinable"], purged_recording_ids
  end

  test "duplicate purges in one transaction invoke the adapter once" do
    ActiveRecord::Base.connection.transaction do
      2.times do
        RecordingStudioCache::EdgeCache.purge(recording_id: "rec-dup", public_path: "/d",
                                              reason: "revise", event: "revised")
      end
      RecordingStudioCache::EdgeCache.purge(recording_id: "rec-other", public_path: "/o",
                                            reason: "revise", event: "revised")
      assert_empty @received
    end

    assert_equal 1, @received.size
    assert_equal %w[rec-dup rec-other], purged_recording_ids
    assert_equal ["rsc:rec:rec-dup", "rsc:rec:rec-other"], @received.first.fetch(:tags)
  end

  test "single recording purge in a transaction excludes the root tag" do
    ActiveRecord::Base.connection.transaction do
      RecordingStudioCache::EdgeCache.purge(recording_id: "rec-kit", root_id: "root-workspace",
                                            tags: ["press-kit-1"], reason: "revise", event: "revised")
    end

    assert_equal 1, @received.size
    tags = @received.first.fetch(:tags)
    assert_equal ["press-kit-1", "rsc:rec:rec-kit"], tags
    refute_includes tags, "rsc:root:root-workspace"
  end

  test "root-wide purge in a transaction includes the root tag" do
    ActiveRecord::Base.connection.transaction do
      RecordingStudioCache::EdgeCache.purge(root_id: "root-workspace", reason: "workspace", event: "purged")
    end

    assert_equal [["rsc:root:root-workspace"]], @received.map { |batch| batch.fetch(:tags) }
  end

  test "n recordings in one transaction yield ceil tags over 100 adapter calls" do
    recording_count = 101
    ActiveRecord::Base.connection.transaction do
      recording_count.times do |index|
        RecordingStudioCache::EdgeCache.purge(recording_id: "rec-#{index}", reason: "revise", event: "revised")
      end
      assert_empty @received
    end

    expected_calls = (recording_count / 100.0).ceil
    assert_equal expected_calls, @received.size
    assert_equal 100, @received.first.fetch(:tags).size
    assert_equal 1, @received.last.fetch(:tags).size
    assert_equal recording_count, @received.first.fetch(:purges).size
    assert_equal recording_count, purged_recording_ids.uniq.size
    refute @received.flat_map { |batch| batch.fetch(:tags) }.any? { |tag| tag.include?(":root:") }
  end

  private

  def purged_recording_ids
    @received.flat_map { |batch| batch.fetch(:purges).map { |entry| entry.fetch(:recording_id) } }.uniq
  end
end
