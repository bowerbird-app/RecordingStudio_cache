# frozen_string_literal: true

require "recording_studio_cache/edge_cache/settings"
require "recording_studio_cache/edge_cache/headers"
require "recording_studio_cache/edge_cache/purge"
require "recording_studio_cache/edge_cache/batch_middleware"
require "recording_studio_cache/edge_cache/batch_job"

module RecordingStudioCache
  # Vendor-neutral HTTP edge-cache headers and a transaction-safe purge bus.
  # Publishability, viewer policy, and R2/static publish stay in sibling gems.
  #
  # Purge adapters implement +call(batch)+. +batch+ is a Hash with:
  # * +tags+ — unique tags for this call, at most +max_tags_per_request+
  # * +purges+ — Array of Hashes with +recording_id+, +public_path+, +tags+,
  #   +reason+, and +event+. Each purge entry belongs to exactly one chunk.
  # Hosts coalesce a request or job with opt-in +BatchMiddleware+ or +BatchJob+.
  # +EdgeCache.batch+ is the same collector for a single caller.
  module EdgeCache
    NOTIFICATION = Purge::NOTIFICATION
    HEADER_CACHE_CONTROL = Headers::HEADER_CACHE_CONTROL
    HEADER_CACHE_TAG = Headers::HEADER_CACHE_TAG

    class << self
      def settings
        RecordingStudioCache.configuration.edge_cache
      end

      def cache_control(...)
        Headers.cache_control(...)
      end

      def cache_tag(...)
        Headers.cache_tag(...)
      end

      def headers(...)
        Headers.headers(...)
      end

      def purge(...)
        Purge.call(...)
      end

      def batch(&)
        Purge.batch(&)
      end
    end
  end
end
