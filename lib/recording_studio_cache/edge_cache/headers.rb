# frozen_string_literal: true

module RecordingStudioCache
  module EdgeCache
    module Headers
      HEADER_CACHE_CONTROL = "Cache-Control"
      HEADER_CACHE_TAG = "Cache-Tag"
      TAG_FORMAT = /\A[^\s,\x00-\x1f]+\z/

      module_function

      def cache_control(max_age: nil, s_maxage: nil, stale_while_revalidate: nil, public: true)
        settings = EdgeCache.settings
        [
          public ? "public" : "private",
          "max-age=#{integer_or_default(max_age, settings.max_age, :max_age)}",
          "s-maxage=#{integer_or_default(s_maxage, settings.s_maxage, :s_maxage)}",
          "stale-while-revalidate=#{integer_or_default(stale_while_revalidate, settings.stale_while_revalidate,
                                                       :stale_while_revalidate)}"
        ].join(", ")
      end

      def cache_tag(recording: nil, root_id: nil, recording_id: nil, tags: nil)
        resolved_root_id, resolved_recording_id = resolve_ids(recording, root_id, recording_id)
        collected = []
        namespace = RecordingStudioCache.configuration.namespace
        collected << "#{namespace}:root:#{resolved_root_id}" if resolved_root_id
        collected << "#{namespace}:rec:#{resolved_recording_id}" if resolved_recording_id
        collected.concat(Array(tags))
        normalized = normalize_tags(collected)
        raise ArgumentError, "cache_tag requires recording, root_id, recording_id, or tags" if normalized.empty?

        normalized.join(", ")
      end

      def headers(recording: nil, root_id: nil, recording_id: nil, tags: nil, # rubocop:disable Metrics/ParameterLists
                  max_age: nil, s_maxage: nil, stale_while_revalidate: nil, public: true)
        return {} unless EdgeCache.settings.enabled?

        control = cache_control(max_age: max_age, s_maxage: s_maxage,
                                stale_while_revalidate: stale_while_revalidate, public: public)
        tag = cache_tag(recording: recording, root_id: root_id, recording_id: recording_id, tags: tags)
        { HEADER_CACHE_CONTROL => control, HEADER_CACHE_TAG => tag }
      end

      def resolve_ids(recording, root_id, recording_id)
        if recording
          recording = KeyBuilder.normalize_recording!(recording)
          root_id ||= KeyBuilder.root_id_for(recording)
          recording_id ||= recording.id
        end

        [presence_id(root_id), presence_id(recording_id)]
      end

      def presence_id(value)
        return if value.nil?

        text = value.to_s.strip
        text.empty? ? nil : text
      end

      def normalize_tags(tags)
        tags.flatten.compact.filter_map { |tag| normalize_tag(tag) }.uniq.sort
      end

      def normalize_tag(tag)
        text = tag.to_s.strip
        return if text.empty?
        unless text.match?(TAG_FORMAT)
          raise ArgumentError, "cache tag cannot contain commas, whitespace, or control characters: #{tag.inspect}"
        end

        text
      end

      def integer_or_default(value, default, name)
        return default if value.nil?

        integer = Integer(value, exception: false)
        unless integer && integer >= 0
          raise ArgumentError, "#{name} must be a non-negative Integer, got #{value.inspect}"
        end

        integer
      end
      private_class_method :presence_id, :normalize_tag, :integer_or_default
    end
  end
end
