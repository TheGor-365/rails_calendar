require "digest"
require "stringio"

module GuidedDiscovery
  # Real bytes, explicit private-storage permission and immutable current
  # case binding. This is not proof of the claim, an AI source, or permission
  # to share. Reuses the existing owner-scoped Active Storage infrastructure.
  class CaseArtifact
    class Invalid < StandardError; end
    VERSION = "case_artifact_v1".freeze
    MAX_BYTES = 8.megabytes
    TYPES = {
      ".pdf" => "application/pdf", ".png" => "image/png",
      ".jpg" => "image/jpeg", ".jpeg" => "image/jpeg", ".webp" => "image/webp",
      ".txt" => "text/plain", ".md" => "text/plain"
    }.freeze
    ACCEPT = TYPES.keys.join(",").freeze

    def self.prepare(upload)
      unless upload.is_a?(ActionDispatch::Http::UploadedFile) && upload.size.between?(1, MAX_BYTES)
        raise Invalid, "Invalid case file"
      end
      name = upload.original_filename
      unless name.is_a?(String) && name.valid_encoding? && name.bytesize.between?(1, 120) &&
          !name.match?(/[\x00-\x1f\x7f\/\\]/) && name == name.strip
        raise Invalid, "Invalid case filename"
      end
      name = ActiveStorage::Filename.new(name).sanitized
      type = TYPES[File.extname(name).downcase]
      raise Invalid, "Unsupported case file" unless type
      upload.rewind
      bytes = upload.read(MAX_BYTES + 1)
      unless bytes && bytes.bytesize == upload.size && bytes.bytesize.between?(1, MAX_BYTES)
        raise Invalid, "Invalid case file size"
      end
      # Do not trust the multipart MIME or extension fallback. Text is
      # bounded UTF-8 and always served as a download, never rendered.
      actual = Marcel::MimeType.for(StringIO.new(bytes))
      if type == "text/plain"
        text = bytes.dup.force_encoding(Encoding::UTF_8)
        unless %w[text/plain application/octet-stream].include?(actual) && text.valid_encoding? &&
            !text.match?(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/)
          raise Invalid, "Invalid case text file"
        end
      elsif actual != type
        raise Invalid, "Invalid case file type"
      end
      { filename: name, type: type, bytes: bytes, digest: Digest::SHA256.hexdigest(bytes) }
    ensure
      upload.rewind if upload.is_a?(ActionDispatch::Http::UploadedFile)
    end

    def self.read(plan:, sources:, profile:, case_id:)
      entity = CaseSourceLink.current_entity!(plan, sources, case_id)
      row = plan.fetch("case_artifacts", {})[case_id]
      return { "state" => "missing" } unless row
      return { "state" => "stale" } unless current?(row, entity)
      attachment = resolve(profile, row)
      return { "state" => "unavailable" } unless attachment && attachment.blob.service.exist?(attachment.blob.key)
      { "state" => "attached", "attachment_id" => attachment.id,
        "filename" => attachment.blob.filename.to_s, "byte_size" => attachment.blob.byte_size }
    end

    def self.write(plan:, sources:, profile:, case_id:, prepared:)
      entity = CaseSourceLink.current_entity!(plan, sources, case_id)
      rows = plan.fetch("case_artifacts", {}).dup
      if prepared.nil?
        return plan unless rows.key?(case_id)
        yield
        rows.delete(case_id)
      else
        prior = rows[case_id]
        attachment = resolve(profile, prior) if prior && current?(prior, entity)
        if attachment && prior.fetch("sha256") == prepared.fetch(:digest) &&
            attachment.blob.filename.to_s == prepared.fetch(:filename) &&
            attachment.blob.content_type == prepared.fetch(:type) && attachment.blob.service.exist?(attachment.blob.key)
          return plan
        end
        yield
        blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new(prepared.fetch(:bytes)),
          filename: prepared.fetch(:filename), content_type: prepared.fetch(:type), identify: false)
        attachment = profile.discovery_case_files_attachments.create!(blob: blob)
        rows[case_id] = { "version" => VERSION, "state" => "attached", "permission" => "private_storage",
          "source_refs" => entity.fetch("source_refs"), "attachment_id" => attachment.id,
          "blob_id" => blob.id, "sha256" => prepared.fetch(:digest), "byte_size" => blob.byte_size,
          "content_type" => blob.content_type }
      end
      rows.empty? ? plan.except("case_artifacts") : plan.merge("case_artifacts" => rows)
    end

    # Stale metadata and old bytes remain only in immutable history/storage;
    # no route serves them and a later rebind cannot restore access.
    def self.reconcile(plan, sources:)
      return plan unless plan.key?("case_artifacts")
      rows = plan.fetch("case_artifacts").to_h do |id, row|
        entity = begin
          CaseSourceLink.current_entity!(plan, sources, id)
        rescue CaseSourceLink::UnknownCase
          nil
        end
        [id, entity && current?(row, entity) ? row : { "version" => VERSION, "state" => "stale" }]
      end
      plan.merge("case_artifacts" => rows)
    end

    def self.download(plan:, sources:, profile:, case_id:, attachment_id:)
      entity = CaseSourceLink.current_entity!(plan, sources, case_id)
      row = plan.fetch("case_artifacts", {})[case_id]
      raise ActiveRecord::RecordNotFound unless row && current?(row, entity) && row["attachment_id"] == attachment_id
      attachment = resolve(profile, row)
      raise ActiveRecord::RecordNotFound unless attachment
      bytes = attachment.blob.download
      unless bytes.bytesize == row.fetch("byte_size") && Digest::SHA256.hexdigest(bytes) == row.fetch("sha256")
        raise ActiveRecord::RecordNotFound
      end
      { bytes: bytes, filename: attachment.blob.filename.to_s }
    rescue ActiveStorage::FileNotFoundError, ActiveStorage::IntegrityError
      raise ActiveRecord::RecordNotFound
    end

    def self.current?(row, entity)
      row["version"] == VERSION && row["state"] == "attached" && row["permission"] == "private_storage" &&
        row["source_refs"] == entity.fetch("source_refs") && row["attachment_id"].is_a?(Integer) &&
        row["blob_id"].is_a?(Integer) && row["sha256"].is_a?(String) && Quality::SHA.match?(row["sha256"]) &&
        row["byte_size"].is_a?(Integer) && row["byte_size"].between?(1, MAX_BYTES)
    end
    private_class_method :current?

    def self.resolve(profile, row)
      attachment = profile.discovery_case_files_attachments.includes(:blob).find_by(id: row.fetch("attachment_id"))
      return unless attachment && attachment.blob_id == row["blob_id"] &&
        attachment.blob.byte_size == row["byte_size"] &&
        attachment.blob.content_type == row["content_type"] && TYPES.value?(attachment.blob.content_type)
      attachment
    end
    private_class_method :resolve
  end
end
