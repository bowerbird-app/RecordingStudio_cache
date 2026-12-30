# frozen_string_literal: true

module RecordingStudioCache
  module EdgeCache
    # Purge scheduling, batching, and adapter dispatch.
    module Purge # rubocop:disable Metrics/ModuleLength
      NOTIFICATION = "purge_edge.recording_studio_cache"
      PENDING_KEY = :recording_studio_cache_pending_edge_purges
      BATCH_KEY = :recording_studio_cache_edge_purge_batch

      module_function

      def call(recording: nil, recording_id: nil, root_id: nil, public_path: nil, # rubocop:disable Metrics/ParameterLists
               tags: nil, reason: nil, event: nil, scope: nil)
        return unless EdgeCache.settings.dispatch?

        payload = build_payload(recording, recording_id, root_id, public_path, tags, reason, event, scope)
        schedule_dispatch(payload)
        payload
      end

      def batch
        raise ArgumentError, "EdgeCache.batch requires a block" unless block_given?

        batch_frames << []
        completed = false
        begin
          result = yield
          completed = true
          result
        ensure
          close_batch(completed)
        end
      end

      def build_payload(recording, recording_id, root_id, public_path, tags, reason, event, scope) # rubocop:disable Metrics/ParameterLists
        resolved_root_id, resolved_recording_id = Headers.resolve_ids(recording, root_id, recording_id)
        root_wide = root_wide?(scope, resolved_root_id, resolved_recording_id)
        unless resolved_recording_id || root_wide || Headers.normalize_tags(Array(tags)).any?
          raise ArgumentError, "purge requires recording, recording_id, root_id, or tags"
        end

        tags = purge_tags(resolved_root_id, resolved_recording_id, tags, root_wide)
        { recording_id: resolved_recording_id, public_path: public_path, tags: tags, reason: reason, event: event }
      end
      private_class_method :build_payload

      def root_wide?(scope, resolved_root_id, resolved_recording_id)
        if scope
          name = scope.to_sym
          raise ArgumentError, "purge scope must be :root, got #{scope.inspect}" unless name == :root
          raise ArgumentError, "purge scope: :root requires recording or root_id" unless resolved_root_id

          return true
        end

        resolved_root_id && resolved_recording_id.nil?
      end
      private_class_method :root_wide?

      def purge_tags(resolved_root_id, resolved_recording_id, tags, root_wide)
        namespace = RecordingStudioCache.configuration.namespace
        collected = []
        collected << "#{namespace}:root:#{resolved_root_id}" if root_wide && resolved_root_id
        collected << "#{namespace}:rec:#{resolved_recording_id}" if resolved_recording_id
        Headers.normalize_tags(collected.concat(Array(tags)))
      end
      private_class_method :purge_tags

      def schedule_dispatch(payload)
        return register_on_transaction(payload) if transaction_open?
        return append_payload(current_batch_frame, payload) if batch_open?

        dispatch([payload])
      end
      private_class_method :schedule_dispatch

      def register_on_transaction(payload)
        transaction = ActiveRecord::Base.connection.current_transaction
        append_payload(pending_frame(transaction), payload)
      end
      private_class_method :register_on_transaction

      def pending_frame(transaction)
        frames = pending_frames
        return frames[transaction] if frames[transaction]

        frames[transaction] = []
        transaction.after_rollback { clear_pending(transaction) }
        register_after_commit(transaction) { flush_pending(transaction) }
        frames[transaction]
      end
      private_class_method :pending_frame

      def pending_frames
        ActiveSupport::IsolatedExecutionState[PENDING_KEY] ||= {}
      end
      private_class_method :pending_frames

      def register_after_commit(transaction, &)
        return transaction.after_commit(&) unless transaction.joinable?

        # Rails 8.1 defines this on ActiveRecord. ActiveRecord::Base does not.
        # Non-joinable transactions skip all_open_transactions, so the helper
        # would yield immediately and a rollback would still purge.
        if ActiveRecord::Base.respond_to?(:after_all_transactions_commit)
          ActiveRecord::Base.after_all_transactions_commit(&)
        else
          ActiveRecord.after_all_transactions_commit(&)
        end
      end
      private_class_method :register_after_commit

      def flush_pending(transaction)
        payloads = pending_frames.delete(transaction) || []
        clear_pending_store_if_empty
        absorb_committed(payloads)
      end
      private_class_method :flush_pending

      def clear_pending(transaction)
        pending_frames.delete(transaction)
        clear_pending_store_if_empty
      end
      private_class_method :clear_pending

      def clear_pending_store_if_empty
        ActiveSupport::IsolatedExecutionState.delete(PENDING_KEY) if pending_frames.empty?
      end
      private_class_method :clear_pending_store_if_empty

      def batch_frames
        ActiveSupport::IsolatedExecutionState[BATCH_KEY] ||= []
      end
      private_class_method :batch_frames

      def batch_open?
        batch_frames.any?
      end
      private_class_method :batch_open?

      def current_batch_frame
        batch_frames.last
      end
      private_class_method :current_batch_frame

      def close_batch(completed)
        payloads = []
        payloads = batch_frames.pop || []
        ActiveSupport::IsolatedExecutionState.delete(BATCH_KEY) if batch_frames.empty?
        absorb_closed_batch(payloads)
      rescue Exception => e # rubocop:disable Lint/RescueException -- keep the original batch error
        raise unless e.is_a?(StandardError)

        report_dispatch_failure(e, { tags: [], purges: payloads })
        raise e if completed
      end
      private_class_method :close_batch

      def absorb_committed(payloads)
        return if payloads.empty?
        return merge_payloads(current_batch_frame, payloads) if batch_open?
        return merge_into_open_parent(payloads) if transaction_open?
        return merge_payloads(pending_frames.values.first, payloads) if pending_frames.any?

        dispatch(payloads)
      end
      private_class_method :absorb_committed

      def absorb_closed_batch(payloads)
        return if payloads.empty?
        return merge_payloads(current_batch_frame, payloads) if batch_open?
        return merge_into_open_parent(payloads) if transaction_open?

        dispatch(payloads)
      end
      private_class_method :absorb_closed_batch

      def merge_into_open_parent(payloads)
        frame = pending_frame(ActiveRecord::Base.connection.current_transaction)
        merge_payloads(frame, payloads)
      end
      private_class_method :merge_into_open_parent

      def append_payload(frame, payload)
        frame << payload unless frame.include?(payload)
      end
      private_class_method :append_payload

      def merge_payloads(frame, payloads)
        payloads.each { |payload| append_payload(frame, payload) }
      end
      private_class_method :merge_payloads

      def dispatch(payloads)
        return if payloads.empty?

        first_error = nil
        chunks_for(payloads).each do |batch|
          first_error = dispatch_chunk(batch, first_error)
        end
        raise first_error if first_error
      end
      private_class_method :dispatch

      def dispatch_chunk(batch, first_error)
        ActiveSupport::Notifications.instrument(NOTIFICATION, batch.dup) do
          EdgeCache.settings.purge_adapter.call(batch)
        end
        first_error
      rescue Exception => e # rubocop:disable Lint/RescueException -- later chunks must still run
        raise unless e.is_a?(StandardError)

        report_dispatch_failure(e, batch)
        first_error || e
      end
      private_class_method :dispatch_chunk

      def report_dispatch_failure(error, batch)
        return unless defined?(Rails) && Rails.respond_to?(:error) && Rails.error

        Rails.error.report(
          error,
          handled: true,
          context: { tags: batch[:tags], purge_count: Array(batch[:purges]).size }
        )
      end
      private_class_method :report_dispatch_failure

      def chunks_for(payloads)
        max = EdgeCache.settings.max_tags_per_request
        chunks = []
        bucket_purges = []
        bucket_tags = []

        payloads.each do |payload|
          bucket_tags, bucket_purges = flush_full_bucket(chunks, bucket_tags, bucket_purges, payload, max)
          bucket_purges << payload
          bucket_tags = Headers.normalize_tags(bucket_tags + payload[:tags])
        end
        chunks.concat(split_bucket(bucket_tags, bucket_purges, max))
      end
      private_class_method :chunks_for

      def flush_full_bucket(chunks, bucket_tags, bucket_purges, payload, max)
        merged = Headers.normalize_tags(bucket_tags + payload[:tags])
        return [bucket_tags, bucket_purges] if bucket_purges.empty? || merged.size <= max

        chunks.concat(split_bucket(bucket_tags, bucket_purges, max))
        [[], []]
      end
      private_class_method :flush_full_bucket

      def split_bucket(tags, purges, max)
        tags.each_slice(max).with_index.map do |slice, index|
          { tags: slice, purges: index.zero? ? purges : [] }
        end
      end
      private_class_method :split_bucket

      def transaction_open?
        defined?(ActiveRecord::Base) && ActiveRecord::Base.connected? &&
          ActiveRecord::Base.connection.transaction_open?
      end
      private_class_method :transaction_open?
    end
  end
end
