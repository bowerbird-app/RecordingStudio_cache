# frozen_string_literal: true

module RecordingStudioCache
  module EdgeCache
    module Purge
      NOTIFICATION = "purge_edge.recording_studio_cache"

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
        raise ArgumentError, "purge requires recording or recording_id" if resolved_recording_id.nil?

        tag_header = Headers.cache_tag(root_id: resolved_root_id, recording_id: resolved_recording_id, tags: tags)
        { recording_id: resolved_recording_id, public_path: public_path, tags: tag_header.split(", "),
          reason: reason, event: event }
      end
      private_class_method :build_payload

      def schedule_dispatch(payload)
        if transaction_open?
          register_after_commit { flush(payload) }
        else
          flush(payload)
        end
      end
      private_class_method :schedule_dispatch

      def register_after_commit(&)
        connection = ActiveRecord::Base.connection
        if connection.respond_to?(:after_all_transactions_commit)
          connection.after_all_transactions_commit(&)
        else
          connection.current_transaction.after_commit(&)
        end
      end
      private_class_method :register_after_commit

      def flush(payload)
        ActiveSupport::Notifications.instrument(NOTIFICATION, payload.dup) do
          EdgeCache.settings.purge_adapter.call(payload)
        end
      end
      private_class_method :flush

      def transaction_open?
        return false unless defined?(ActiveRecord::Base)
        return false unless ActiveRecord::Base.connected?

        ActiveRecord::Base.connection.transaction_open?
      end
      private_class_method :transaction_open?
    end
  end
end
