require "test_helper"
require "tempfile"
require "base64"

class CaseArtifactTest < ActiveSupport::TestCase
  test "allowlisted file bytes, not browser mime or filename alone, determine admissibility" do
    png = Base64.decode64("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScL/nwAAAABJRU5ErkJggg==")
    with_upload(png, "sample.png", "application/octet-stream") do |upload|
      result = GuidedDiscovery::CaseArtifact.prepare(upload)
      assert_equal "image/png", result.fetch(:type)
      assert_equal Digest::SHA256.hexdigest(png), result.fetch(:digest)
    end
    with_upload(png, "fake.pdf", "application/pdf") do |upload|
      assert_raises(GuidedDiscovery::CaseArtifact::Invalid) { GuidedDiscovery::CaseArtifact.prepare(upload) }
    end
    with_upload("fictional practice file\n", "notes.txt", "image/png") do |upload|
      assert_equal "text/plain", GuidedDiscovery::CaseArtifact.prepare(upload).fetch(:type)
    end
    with_upload("bad\x00bytes", "bad.txt", "text/plain") do |upload|
      assert_raises(GuidedDiscovery::CaseArtifact::Invalid) { GuidedDiscovery::CaseArtifact.prepare(upload) }
    end
    with_upload("", "empty.txt", "text/plain") do |upload|
      assert_raises(GuidedDiscovery::CaseArtifact::Invalid) { GuidedDiscovery::CaseArtifact.prepare(upload) }
    end
  end

  private

  def with_upload(bytes, name, type)
    Tempfile.create(["case-artifact", ".tmp"]) do |file|
      file.binmode
      file.write(bytes)
      file.flush
      yield ActionDispatch::Http::UploadedFile.new(tempfile: file, filename: name, type: type)
    end
  end
end
