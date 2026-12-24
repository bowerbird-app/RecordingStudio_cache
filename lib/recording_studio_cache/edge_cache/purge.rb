# frozen_string_literal: true

module RecordingStudioCache
  module EdgeCache
    module Purge
      NOTIFICATION = "purge_edge.recording_studio_cache"
      PENDING_KEY = :recording_studio_cache_pending_edge_purges

      module_function

      def call(recording: nil, recording_id: nil, root_id: nil, public_path: nil, # rubocop:disable Metrics/ParameterLists
               tags: nil, reason: nil, event: nil)
        return unless EdgeCache.settings.dispatch?

        payload = build_payload(recording, recording_id, root_id, public_path, tags, reason, event)
        schedule_dispatch(payload)
        payload
      end

      def build_payload(recording, recording_id, root_id, public_path, tags, reason, event) # rubocop:disable Metrics/ParameterLists
        resolved_root_id, resolved_recording_id = Headers.resolve_ids(recording, root_id, recording_id)
        unless resolved_root_id || resolved_recording_id || Headers.normalize_tags(Array(tags)).any?
          raise ArgumentError, "purge requires recording, recording_id, root_id, or tags"
        end

        tag_header = Headers.cache_tag(root_id: resolved_root_id, recording_id: resolved_recording_id, tags: tags)
        { recording_id: resolved_recording_id, public_path: public_path, tags: tag_header.split(", "),
          reason: reason, event: event }
      end
      private_class_method :build_payload

      def schedule_dispatch(payload)
        return flush(payload) unless transaction_open?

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
        payloads.each { |payload| flush(payload) }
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

      def flush(payload)
        ActiveSupport::Notifications.instrument(NOTIFICATION, payload.dup) do
          EdgeCache.settings.purge_adapter.call(payload)
        end
      end
      private_class_method :flush

      def transaction_open?
        defined?(ActiveRecord::Base) && ActiveRecord::Base.connected? &&
          ActiveRecord::Base.connection.transaction_open?
      end
      private_class_method :transaction_open?
    end
  end
end
