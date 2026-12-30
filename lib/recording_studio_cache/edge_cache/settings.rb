# frozen_string_literal: true

module RecordingStudioCache
  module EdgeCache
    # Global edge-cache defaults. Off until a host opts in.
    class Settings
      KNOWN_KEYS = %i[enabled max_age s_maxage stale_while_revalidate purge_adapter max_tags_per_request].freeze
      DEFAULT_MAX_AGE = 0
      DEFAULT_S_MAXAGE = 300
      DEFAULT_STALE_WHILE_REVALIDATE = 60
      DEFAULT_MAX_TAGS_PER_REQUEST = 100

      attr_reader :enabled, :max_age, :s_maxage, :stale_while_revalidate, :purge_adapter, :max_tags_per_request

      def initialize
        @enabled = false
        @max_age = DEFAULT_MAX_AGE
        @s_maxage = DEFAULT_S_MAXAGE
        @stale_while_revalidate = DEFAULT_STALE_WHILE_REVALIDATE
        @purge_adapter = :null
        @max_tags_per_request = DEFAULT_MAX_TAGS_PER_REQUEST
      end

      def enabled?
        enabled == true
      end

      def enabled=(value)
        unless [true, false].include?(value)
          raise ArgumentError, "edge_cache.enabled must be true or false, got #{value.inspect}"
        end

        @enabled = value
      end

      def max_age=(value)
        @max_age = non_negative_integer!(:max_age, value)
      end

      def s_maxage=(value)
        @s_maxage = non_negative_integer!(:s_maxage, value)
      end

      def stale_while_revalidate=(value)
        @stale_while_revalidate = non_negative_integer!(:stale_while_revalidate, value)
      end

      def purge_adapter=(value)
        @purge_adapter = normalize_adapter!(value)
      end

      def max_tags_per_request=(value)
        integer = coerce_integer(value)
        unless integer&.positive?
          raise ArgumentError, "edge_cache.max_tags_per_request must be a positive Integer, got #{value.inspect}"
        end

        @max_tags_per_request = integer
      end

      def null_adapter?
        purge_adapter == :null
      end

      def dispatch?
        enabled? && !null_adapter?
      end

      def merge!(hash)
        raise ArgumentError, "edge_cache must be a Hash, got #{hash.class}" unless hash.respond_to?(:each)

        hash.each do |key, value|
          name = key.to_sym
          raise ArgumentError, "unknown edge_cache option: #{name}" unless KNOWN_KEYS.include?(name)

          public_send("#{name}=", value)
        end
        self
      end

      def to_h
        {
          enabled: enabled,
          max_age: max_age,
          s_maxage: s_maxage,
          stale_while_revalidate: stale_while_revalidate,
          purge_adapter: adapter_label,
          max_tags_per_request: max_tags_per_request
        }
      end

      private

      def adapter_label
        return :null if null_adapter?
        return purge_adapter.name if purge_adapter.is_a?(Class) && purge_adapter.name

        purge_adapter.class.name
      end

      def normalize_adapter!(value)
        return :null if value.nil? || value == :null || value.to_s == "null"
        return value if callable_adapter?(value)

        raise ArgumentError,
              "edge_cache.purge_adapter must be :null or respond to #call(batch), got #{value.inspect}"
      end

      def callable_adapter?(value)
        value.respond_to?(:call)
      end

      def non_negative_integer!(name, value)
        integer = coerce_integer(value)
        unless integer && integer >= 0
          raise ArgumentError, "edge_cache.#{name} must be a non-negative Integer, got #{value.inspect}"
        end

        integer
      end

      def coerce_integer(value)
        Integer(value, exception: false)
      end
    end
  end
end
