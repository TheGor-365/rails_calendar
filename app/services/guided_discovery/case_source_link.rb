require "uri"

module GuidedDiscovery
  # Explicit owner-authored reference, not proof of access, evidence or
  # publication rights. Never fetch the URL or supply it to an AI context.
  class CaseSourceLink
    class Invalid < StandardError; end
    class UnknownCase < StandardError; end
    VERSION = "case_source_link_v1".freeze
    MAX_BYTES = 500
    HOST = /\A(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{1,62}\z/i

    def self.read(plan:, sources:, case_id:)
      entity = current_entity!(plan, sources, case_id)
      link = plan.fetch("case_source_links", {})[case_id]
      state = link.nil? ? "missing" : current_link?(link, entity) ? "self_reported" : "stale"
      { "case_id" => case_id, "label" => entity.fetch("label"), "state" => state,
        "url" => (link.fetch("url") if state == "self_reported") }
    end

    def self.write(plan:, sources:, case_id:, url:)
      entity = current_entity!(plan, sources, case_id)
      links = plan.fetch("case_source_links", {}).dup
      url = normalize(url)
      if url.empty?
        return plan unless links.key?(case_id)
        links.delete(case_id)
      else
        links[case_id] = { "version" => VERSION, "state" => "self_reported",
          "source_refs" => entity.fetch("source_refs"), "url" => url }
      end
      links.empty? ? plan.except("case_source_links") : plan.merge("case_source_links" => links)
    end

    # Do not resurrect a link after a source becomes stale, even when a
    # later explicit entity rebind happens to use the same identity again.
    # The old URL remains only in its immutable historical revision.
    def self.reconcile(plan, sources:)
      return plan unless plan.key?("case_source_links")
      links = plan.fetch("case_source_links").to_h do |id, link|
        entity = current_entity(plan, sources, id)
        [id, entity && current_link?(link, entity) ? link : { "version" => VERSION, "state" => "stale" }]
      end
      plan.merge("case_source_links" => links)
    end

    def self.normalize(value)
      raise Invalid, "Invalid private source link" unless value.is_a?(String) && value.valid_encoding? &&
        value.bytesize <= MAX_BYTES && value.ascii_only? && !value.match?(/[\x00-\x1f\x7f]/)
      value = value.strip
      return "" if value.empty?
      uri = URI.parse(value)
      host = uri.host.to_s.downcase
      unless uri.is_a?(URI::HTTPS) && uri.scheme == "https" && HOST.match?(host) &&
          !host.end_with?(".local", ".internal", ".localhost") && uri.port == 443 &&
          uri.userinfo.nil? && uri.query.nil? && uri.fragment.nil? &&
          !value.match?(/[\\\s]/) && !value.match?(/%(?:0[0-9a-f]|1[0-9a-f]|7f|5c)/i)
        raise Invalid, "Invalid private source link"
      end
      value
    rescue URI::InvalidURIError, URI::InvalidComponentError
      raise Invalid, "Invalid private source link"
    end
    private_class_method :normalize

    def self.current_entity!(plan, sources, id)
      current_entity(plan, sources, id) || raise(UnknownCase, "Unknown or stale case")
    end

    def self.current_entity(plan, sources, id)
      return unless id.is_a?(String) && id.match?(/\AE-[0-9a-f]{64}\z/)
      entity = plan.fetch("entities").find { |row| row.fetch("kind") == "case" && row.fetch("id") == id }
      entity if entity && current_sources?(entity, sources)
    end
    private_class_method :current_entity

    # Identity metadata only; never expose source refs or the private URL.
    def self.current_case_summaries(plan:, sources:)
      plan.fetch("entities").filter_map do |entity|
        id = entity.fetch("id")
        next unless entity.fetch("kind") == "case" && id.is_a?(String) && id.match?(/\AE-[0-9a-f]{64}\z/) &&
          current_sources?(entity, sources)

        entity.slice("id", "label")
      end
    end

    def self.current_sources?(entity, sources)
      refs = entity.fetch("source_refs")
      refs.any? && refs.all? do |ref|
        source = sources[ref.fetch("id")]
        source && source["active"] == true && source["digest"] == ref.fetch("digest")
      end
    end
    private_class_method :current_sources?

    def self.current_link?(link, entity)
      link["version"] == VERSION && link["state"] == "self_reported" &&
        link["source_refs"] == entity.fetch("source_refs") && link["url"].is_a?(String)
    end
    private_class_method :current_link?
  end
end
