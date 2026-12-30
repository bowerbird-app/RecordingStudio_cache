# frozen_string_literal: true

module RecordingStudioCache
  module EdgeCache
    # Opt-in Rack middleware. Wrap each request in EdgeCache.batch so purges
    # from separate after-commit callbacks share one adapter call.
    class BatchMiddleware
      def initialize(app)
        @app = app
      end

      def call(env)
        EdgeCache.batch { @app.call(env) }
      end
    end
  end
end
