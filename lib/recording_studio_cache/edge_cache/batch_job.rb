# frozen_string_literal: true

module RecordingStudioCache
  module EdgeCache
    # Opt-in ActiveJob helper. Include in ApplicationJob so each perform runs
    # inside EdgeCache.batch.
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
