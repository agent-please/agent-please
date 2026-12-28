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

puts "Android production draft tests passed."
