# frozen_string_literal: true

module RecordingStudioCache
  module EdgeCache
    # Opt-in Rack middleware. Wrap each request in EdgeCache.batch so purges
    # from separate after-commit callbacks share one adapter call.
    # config.middleware.use inserts this inside ActionDispatch::Executor.
    class BatchMiddleware
      def initialize(app)
        @app = app
      end

      def call(env)
        response = nil
        EdgeCache.batch { response = @app.call(env) }
        response
      rescue Exception => e # rubocop:disable Lint/RescueException -- close the body, then re-raise
        close_response_body(response)
        raise e
      end

      private

      def close_response_body(response)
        body = response && response[2]
        body.close if body.respond_to?(:close)
      end
    end
  end
end
