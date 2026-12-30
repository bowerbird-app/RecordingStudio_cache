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

  test "committed savepoint merges into the parent flush" do
    ActiveRecord::Base.connection.transaction do
      RecordingStudioCache::EdgeCache.purge(recording_id: "rec-outer", public_path: "/o",
                                            tags: ["shared"], reason: "revise", event: "revised")
      ActiveRecord::Base.connection.transaction(requires_new: true) do
        RecordingStudioCache::EdgeCache.purge(recording_id: "rec-inner", public_path: "/i",
                                              tags: ["shared"], reason: "revise", event: "revised")
        assert_empty @received
      end

      assert_empty @received
    end

    assert_equal 1, @received.size
    assert_equal %w[rec-inner rec-outer], purged_recording_ids.sort
    assert_equal ["rsc:rec:rec-inner", "rsc:rec:rec-outer", "shared"], @received.first.fetch(:tags)
  end

  test "after_commit purges inside EdgeCache.batch invoke the adapter once" do
    ActiveRecord::Base.connection.transaction do
      ActiveRecord::Base.connection.current_transaction.after_commit do
        RecordingStudioCache::EdgeCache.batch do
          RecordingStudioCache::EdgeCache.purge(recording_id: "rec-kit-a", public_path: "/a",
                                                reason: "revise", event: "revised")
          RecordingStudioCache::EdgeCache.purge(recording_id: "rec-kit-b", public_path: "/b",
                                                reason: "revise", event: "revised")
          RecordingStudioCache::EdgeCache.purge(recording_id: "rec-kit-c", public_path: "/c",
                                                reason: "revise", event: "revised")
        end
      end
      assert_empty @received
    end

    assert_equal 1, @received.size
    assert_equal %w[rec-kit-a rec-kit-b rec-kit-c], purged_recording_ids
  end

  test "batch raise after a committed transaction still dispatches" do
    error = assert_raises(RuntimeError) do
      RecordingStudioCache::EdgeCache.batch do
        ActiveRecord::Base.connection.transaction do
          RecordingStudioCache::EdgeCache.purge(recording_id: "rec-committed", public_path: "/c",
                                                reason: "revise", event: "revised")
        end
        raise "stop"
      end
    end

    assert_equal "stop", error.message
    assert_equal ["rec-committed"], purged_recording_ids
  end

  test "inner transaction rollback inside a batch dispatches nothing for it" do
    RecordingStudioCache::EdgeCache.batch do
      ActiveRecord::Base.connection.transaction do
        RecordingStudioCache::EdgeCache.purge(recording_id: "rec-rolled", public_path: "/r",
                                              reason: "revise", event: "revised")
        raise ActiveRecord::Rollback
      end
      RecordingStudioCache::EdgeCache.purge(recording_id: "rec-kept", public_path: "/k",
                                            reason: "revise", event: "revised")
    end

    assert_equal ["rec-kept"], purged_recording_ids
  end

  test "savepoint rollback inside a batch drops that savepoint purge" do
    RecordingStudioCache::EdgeCache.batch do
      ActiveRecord::Base.connection.transaction do
        ActiveRecord::Base.connection.transaction(requires_new: true) do
          RecordingStudioCache::EdgeCache.purge(recording_id: "rec-savepoint-rolled", public_path: "/s",
                                                reason: "revise", event: "revised")
          raise ActiveRecord::Rollback
        end
        RecordingStudioCache::EdgeCache.purge(recording_id: "rec-savepoint-kept", public_path: "/s",
                                              reason: "revise", event: "revised")
      end
    end

    assert_equal ["rec-savepoint-kept"], purged_recording_ids
  end

  test "batch opened inside a rolled back savepoint drops its purges" do
    ActiveRecord::Base.connection.transaction do
      ActiveRecord::Base.connection.transaction(requires_new: true) do
        RecordingStudioCache::EdgeCache.batch do
          RecordingStudioCache::EdgeCache.purge(recording_id: "rec-batch-savepoint", public_path: "/b",
                                                reason: "revise", event: "revised")
        end
        raise ActiveRecord::Rollback
      end
      RecordingStudioCache::EdgeCache.purge(recording_id: "rec-outer-kept", public_path: "/o",
                                            reason: "revise", event: "revised")
    end

    assert_equal ["rec-outer-kept"], purged_recording_ids
  end

  test "middleware coalesces after_commit purges from separate callbacks" do
    app = lambda do |_env|
      ActiveRecord::Base.connection.transaction do
        transaction = ActiveRecord::Base.connection.current_transaction
        transaction.after_commit do
          RecordingStudioCache::EdgeCache.purge(recording_id: "rec-mw-a", public_path: "/a",
                                                reason: "revise", event: "revised")
        end
        transaction.after_commit do
          RecordingStudioCache::EdgeCache.purge(recording_id: "rec-mw-b", public_path: "/b",
                                                reason: "revise", event: "revised")
        end
      end
      [200, { "content-type" => "text/plain" }, ["ok"]]
    end

    status, = RecordingStudioCache::EdgeCache::BatchMiddleware.new(app).call({})

    assert_equal 200, status
    assert_equal 1, @received.size
    assert_equal %w[rec-mw-a rec-mw-b], purged_recording_ids
  end

  test "batch job helper coalesces purges from one perform" do
    job_class = Class.new(ApplicationJob) do
      include RecordingStudioCache::EdgeCache::BatchJob

      def perform
        ActiveRecord::Base.connection.transaction do
          transaction = ActiveRecord::Base.connection.current_transaction
          transaction.after_commit do
            RecordingStudioCache::EdgeCache.purge(recording_id: "rec-job-a", public_path: "/a",
                                                  reason: "revise", event: "revised")
          end
          transaction.after_commit do
            RecordingStudioCache::EdgeCache.purge(recording_id: "rec-job-b", public_path: "/b",
                                                  reason: "revise", event: "revised")
          end
        end
      end
    end

    job_class.perform_now

    assert_equal 1, @received.size
    assert_equal %w[rec-job-a rec-job-b], purged_recording_ids
  end

  test "on_load BatchJob covers ActiveJob::Base jobs and including twice is harmless" do
    ActiveSupport.on_load(:active_job) { include RecordingStudioCache::EdgeCache::BatchJob }
    ActiveSupport.on_load(:active_job) { include RecordingStudioCache::EdgeCache::BatchJob }

    job_class = Class.new(ActiveJob::Base) do
      include RecordingStudioCache::EdgeCache::BatchJob

      def perform
        RecordingStudioCache::EdgeCache.purge(recording_id: "rec-engine-a", public_path: "/a",
                                              reason: "revise", event: "revised")
        RecordingStudioCache::EdgeCache.purge(recording_id: "rec-engine-b", public_path: "/b",
                                              reason: "revise", event: "revised")
      end
    end
    job_class.include RecordingStudioCache::EdgeCache::BatchJob

    job_class.perform_now

    assert_equal 1, @received.size
    assert_equal %w[rec-engine-a rec-engine-b], purged_recording_ids
  end

  test "batch inside an open transaction waits for commit" do
    ActiveRecord::Base.connection.transaction do
      RecordingStudioCache::EdgeCache.batch do
        RecordingStudioCache::EdgeCache.purge(recording_id: "rec-batch-a", public_path: "/a",
                                              reason: "revise", event: "revised")
        RecordingStudioCache::EdgeCache.purge(recording_id: "rec-batch-b", public_path: "/b",
                                              reason: "revise", event: "revised")
      end
      assert_empty @received
    end

    assert_equal 1, @received.size
    assert_equal %w[rec-batch-a rec-batch-b], purged_recording_ids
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
    assert_equal 100, @received.first.fetch(:purges).size
    assert_equal 1, @received.last.fetch(:purges).size
    assigned_ids = @received.flat_map { |batch| batch.fetch(:purges).map { |entry| entry.fetch(:recording_id) } }
    assert_equal recording_count, assigned_ids.size
    assert_equal assigned_ids.uniq, assigned_ids
    assert_equal recording_count, purged_recording_ids.uniq.size
    refute @received.flat_map { |batch| batch.fetch(:tags) }.any? { |tag| tag.include?(":root:") }
  end

  test "first failed chunk still dispatches the second chunk and reraises" do
    RecordingStudioCache.configuration.edge_cache.max_tags_per_request = 1
    calls = []
    reported = []
    RecordingStudioCache.configuration.edge_cache.purge_adapter = lambda do |batch|
      calls << batch
      raise "cdn down" if calls.size == 1
    end
    subscriber = Object.new
    subscriber.define_singleton_method(:report) do |error, **_kwargs|
      reported << error
    end
    Rails.error.subscribe(subscriber)

    error = assert_raises(RuntimeError) do
      ActiveRecord::Base.connection.transaction do
        RecordingStudioCache::EdgeCache.purge(tags: ["alpha"], reason: "revise", event: "revised")
        RecordingStudioCache::EdgeCache.purge(tags: ["beta"], reason: "revise", event: "revised")
      end
    end

    assert_equal "cdn down", error.message
    assert_equal 2, calls.size
    assert_equal [%w[alpha], %w[beta]], calls.map { |batch| batch.fetch(:tags) }
    assert_equal ["cdn down"], reported.map(&:message)
  ensure
    Rails.error.unsubscribe(subscriber) if subscriber
  end

  private

  def purged_recording_ids
    @received.flat_map { |batch| batch.fetch(:purges).map { |entry| entry.fetch(:recording_id) } }.uniq
  end
end
