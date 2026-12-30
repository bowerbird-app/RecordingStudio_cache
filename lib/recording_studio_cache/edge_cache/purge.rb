# frozen_string_literal: true

module RecordingStudioCache
  module EdgeCache
    module Purge
      NOTIFICATION = "purge_edge.recording_studio_cache"
      PENDING_KEY = :recording_studio_cache_pending_edge_purges

      module_function

      def call(recording: nil, recording_id: nil, root_id: nil, public_path: nil, # rubocop:disable Metrics/ParameterLists
               tags: nil, reason: nil, event: nil, scope: nil)
        return unless EdgeCache.settings.dispatch?

        payload = build_payload(recording, recording_id, root_id, public_path, tags, reason, event, scope)
        schedule_dispatch(payload)
        payload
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
        return dispatch([payload]) unless transaction_open?

        transaction = ActiveRecord::Base.connection.current_transaction
        frame = pending_frame(transaction)
        frame << payload unless frame.include?(payload)
      end
      private_class_method :schedule_dispatch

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
        dispatch(payloads)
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

      def dispatch(payloads)
        return if payloads.empty?

        tags = Headers.normalize_tags(payloads.flat_map { |payload| payload[:tags] })
        tags.each_slice(EdgeCache.settings.max_tags_per_request) do |slice|
          batch = { tags: slice, purges: payloads }
          ActiveSupport::Notifications.instrument(NOTIFICATION, batch.dup) do
            EdgeCache.settings.purge_adapter.call(batch)
          end
        end
      end
      private_class_method :dispatch

      def transaction_open?
        defined?(ActiveRecord::Base) && ActiveRecord::Base.connected? &&
          ActiveRecord::Base.connection.transaction_open?
      end
      private_class_method :transaction_open?
    end
  end
end
