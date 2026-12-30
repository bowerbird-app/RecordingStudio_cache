# frozen_string_literal: true

module RecordingStudioCache
  module EdgeCache
    # Opt-in ActiveJob helper. Prefer ActiveSupport.on_load(:active_job) so
    # engine jobs that inherit ActiveJob::Base also wrap perform in EdgeCache.batch.
    # Including only in ApplicationJob covers jobs that inherit ApplicationJob.
    module BatchJob
      extend ActiveSupport::Concern

      included do
        around_perform do |_job, block|
          EdgeCache.batch { block.call }
        end
      end
    end
  end
end
