require "json"

module GuidedDiscovery
  # Complete source-bound proposal ledger. Dispositions remain proposals until
  # the owner explicitly accepts or rejects each row.
  class SourceDisposition
    VERSION = "source_disposition_v1".freeze
    STATES = %w[facts_proposed no_material_fact duplicate conflict needs_clarification excluded].freeze
    RELATIONAL = %w[duplicate conflict].freeze

    def self.prepare(rows:, candidates:, entities:, dispositions:, sources:)
      raise ArgumentError, "Invalid source disposition envelope" unless
        rows.is_a?(Array) && rows.any? && candidates.is_a?(Array) && entities.is_a?(Array) &&
        dispositions.is_a?(Array) && dispositions.size == rows.size && sources.is_a?(Hash)

      source_rows = rows.to_h { |row| [row.dig("answer", "id"), row] }
      ids = source_rows.keys
      raise ArgumentError, "Invalid source rows" unless rows.size == source_rows.size && ids.all? { |id| id.is_a?(String) }
      raise ArgumentError, "Missing current source binding" unless (ids - sources.keys).empty? &&
        ids.all? { |id| sources.fetch(id)["active"] == true && /\\A[0-9a-f]{64}\\z/.match?(sources.fetch(id)["digest"].to_s) }
      referenced = (candidates + entities).flat_map { |row| row.fetch("source_ids") }.uniq
      raise ArgumentError, "Candidate source outside packet" unless (referenced - ids).empty?

      by_id = {}
      dispositions.each do |row|
        unless row.is_a?(Hash) && row.keys.sort == %w[disposition reason related_source_ids source_id] &&
            ids.include?(row["source_id"]) && STATES.include?(row["disposition"]) &&
            valid_text?(row["reason"], 300) && row["related_source_ids"].is_a?(Array) &&
            row["related_source_ids"].all? { |id| id.is_a?(String) && ids.include?(id) } &&
            row["related_source_ids"].uniq == row["related_source_ids"] &&
            !row["related_source_ids"].include?(row["source_id"])
          raise ArgumentError, "Invalid source disposition"
        end
        raise ArgumentError, "Duplicate source disposition" if by_id.key?(row["source_id"])
        if RELATIONAL.include?(row["disposition"])
          raise ArgumentError, "Related source required" unless row["related_source_ids"].any?
        elsif row["related_source_ids"].any?
          raise ArgumentError, "Unexpected related source"
        end
        by_id[row["source_id"]] = row
      end
      raise ArgumentError, "Incomplete source disposition coverage" unless by_id.keys.sort == ids.sort

      by_id.each_value do |row|
        id = row.fetch("source_id")
        cited = referenced.include?(id)
        if (row.fetch("disposition") == "facts_proposed") != cited
          raise ArgumentError, "Source disposition does not match proposed facts"
        end
        if RELATIONAL.include?(row.fetch("disposition"))
          row.fetch("related_source_ids").each do |related|
            unless by_id.fetch(related).fetch("disposition") == "facts_proposed"
              raise ArgumentError, "Related source must carry a proposed fact"
            end
          end
          if row.fetch("disposition") == "duplicate" && row.fetch("related_source_ids").size != 1
            raise ArgumentError, "Duplicate must identify one source"
          end
        end
      end

      by_id.values.map do |row|
        id = row.fetch("source_id")
        source_ref = { "id" => id, "digest" => sources.fetch(id).fetch("digest") }
        related = row.fetch("related_source_ids").sort.map do |related_id|
          { "id" => related_id, "digest" => sources.fetch(related_id).fetch("digest") }
        end
        body = { "source_ref" => source_ref, "disposition" => row.fetch("disposition"),
          "reason" => row.fetch("reason").strip, "related_source_refs" => related, "state" => "proposed" }
        body.merge("id" => "SD-#{Plan.digest([VERSION, body])}")
      end.sort_by { |row| row.dig("source_ref", "id") }
    rescue KeyError, TypeError, NoMethodError => error
      raise ArgumentError, "Invalid source disposition: #{error.class}"
    end

    def self.valid_text?(value, maximum)
      value.is_a?(String) && value.valid_encoding? && !value.strip.empty? &&
        value.length <= maximum && !value.match?(/[\u0000-\u001f\u007f]/)
    end
    private_class_method :valid_text?
  end
end
