require "tmpdir"
require_relative "android-production-draft"

FakeBundle = Struct.new(:version_code)
FakeBundleList = Struct.new(:bundles)

class FakePlayService
  attr_reader :uploaded_bundles, :deobfuscation_uploads

  def initialize(existing_version_codes)
    @existing_version_codes = existing_version_codes
    @uploaded_bundles = []
    @deobfuscation_uploads = []
  end

  def list_edit_bundles(_package_name, _edit_id)
    FakeBundleList.new(@existing_version_codes.map { |code| FakeBundle.new(code) })
  end

  def upload_edit_bundle(_package_name, _edit_id, **options)
    @uploaded_bundles << options
    FakeBundle.new(63)
  end

  def upload_edit_deobfuscationfile(_package_name, _edit_id, version_code, type, **options)
    @deobfuscation_uploads << [version_code, type, options]
  end
end

class FakeCommitService
  attr_reader :validated_edits, :committed_edits

  def initialize
    @validated_edits = []
    @committed_edits = []
  end

  def validate_edit(package_name, edit_id)
    @validated_edits << [package_name, edit_id]
  end

  def commit_edit(package_name, edit_id, **options)
    @committed_edits << [package_name, edit_id, options]
  end
end

def assert_equal(expected, actual)
  raise "Expected #{expected.inspect}, got #{actual.inspect}" unless expected == actual
end

Dir.mktmpdir do |directory|
  mapping_path = File.join(directory, "mapping.txt")
  File.write(mapping_path, "mapping")

  service = FakePlayService.new([63])
  version_code = upload_bundle_and_deobfuscation(
    service, PACKAGE_NAME, "edit-id", "63", mapping_path: mapping_path
  )
  assert_equal 63, version_code
  assert_equal 0, service.uploaded_bundles.length
  assert_equal 0, service.deobfuscation_uploads.length

  service = FakePlayService.new([])
  version_code = upload_bundle_and_deobfuscation(
    service, PACKAGE_NAME, "edit-id", "63", mapping_path: mapping_path
  )
  assert_equal 63, version_code
  assert_equal 1, service.uploaded_bundles.length
  assert_equal %w[proguard nativeCode],
    service.deobfuscation_uploads.map { |upload| upload[1] }
end

service = FakeCommitService.new
committed = finalize_production_edit(
  service, PACKAGE_NAME, "edit-id", "63", validate_only: true
)
assert_equal false, committed
assert_equal [[PACKAGE_NAME, "edit-id"]], service.validated_edits
assert_equal 0, service.committed_edits.length

service = FakeCommitService.new
committed = finalize_production_edit(
  service, PACKAGE_NAME, "edit-id", "63", validate_only: false
)
assert_equal true, committed
assert_equal 0, service.validated_edits.length
assert_equal [
  [PACKAGE_NAME, "edit-id", { changes_in_review_behavior: "ERROR_IF_IN_REVIEW" }]
], service.committed_edits

puts "Android production draft tests passed."
