PACKAGE_NAME = "com.atmzaiinformationtechnologyltd.agentplease".freeze
BUNDLE_PATH = "android/app/build/outputs/bundle/release/app-release.aab".freeze
MAPPING_PATH = "android/app/build/outputs/mapping/release/mapping.txt".freeze
NATIVE_SYMBOLS_PATH =
  "android/app/build/outputs/native-debug-symbols/release/native-debug-symbols.zip".freeze

def upload_bundle_and_deobfuscation(
  service,
  package_name,
  edit_id,
  version,
  mapping_path: MAPPING_PATH,
  native_symbols_path: NATIVE_SYMBOLS_PATH
)
  existing_bundle = service.list_edit_bundles(package_name, edit_id).bundles&.find do |bundle|
    bundle.version_code.to_i == Integer(version)
  end
  if existing_bundle
    puts "Reusing uploaded bundle version #{existing_bundle.version_code}."
    return existing_bundle.version_code
  end

  bundle = service.upload_edit_bundle(
    package_name,
    edit_id,
    upload_source: BUNDLE_PATH,
    content_type: "application/octet-stream"
  )
  if File.file?(mapping_path)
    service.upload_edit_deobfuscationfile(
      package_name,
      edit_id,
      bundle.version_code,
      "proguard",
      upload_source: mapping_path,
      content_type: "application/octet-stream"
    )
  end
  service.upload_edit_deobfuscationfile(
    package_name,
    edit_id,
    bundle.version_code,
    "nativeCode",
    upload_source: native_symbols_path,
    content_type: "application/octet-stream"
  )
  bundle.version_code
end

def finalize_production_edit(service, package_name, edit_id, version, validate_only:)
  if validate_only
    service.validate_edit(package_name, edit_id)
    puts "Validated Android production release for version #{version}."
    return false
  end

  service.commit_edit(
    package_name,
    edit_id,
    changes_in_review_behavior: "ERROR_IF_IN_REVIEW"
  )
  puts "Android production release #{version} was sent for review in Play Console."
  true
end

def run_production_draft
  require "google/apis/androidpublisher_v3"
  require "googleauth"
  require "json"
  require "stringio"

  version = ENV.fetch("AGENT_PLEASE_VERSION")
  notes = File.read(ENV.fetch("PLAY_RELEASE_NOTES_FILE")).strip
  raise "Release notes are empty" if notes.empty?
  raise "Play release notes exceed 500 characters" if notes.length > 500

  credentials = Google::Auth::ServiceAccountCredentials.make_creds(
    json_key_io: StringIO.new(ENV.fetch("PLAY_SERVICE_ACCOUNT_JSON")),
    scope: "https://www.googleapis.com/auth/androidpublisher"
  )
  service = Google::Apis::AndroidpublisherV3::AndroidPublisherService.new
  service.client_options.open_timeout_sec = 60
  service.client_options.read_timeout_sec = 300
  service.client_options.send_timeout_sec = 300
  service.authorization = credentials
  edit = service.insert_edit(PACKAGE_NAME)
  committed = false
  begin
    bundle_version_code =
      upload_bundle_and_deobfuscation(service, PACKAGE_NAME, edit.id, version)
    release = Google::Apis::AndroidpublisherV3::TrackRelease.new(
      name: "#{version} (#{version})",
      status: "draft",
      version_codes: [bundle_version_code.to_s],
      release_notes: [
        Google::Apis::AndroidpublisherV3::LocalizedText.new(
          language: "en-GB",
          text: notes
        )
      ]
    )
    track = begin
      service.get_edit_track(PACKAGE_NAME, edit.id, "production")
    rescue Google::Apis::ClientError
      Google::Apis::AndroidpublisherV3::Track.new(
        track: "production",
        releases: []
      )
    end
    retained_releases = (track.releases || []).reject do |existing|
      existing.status == "draft"
    end
    service.update_edit_track(
      PACKAGE_NAME,
      edit.id,
      "production",
      Google::Apis::AndroidpublisherV3::Track.new(
        track: "production",
        releases: retained_releases + [release]
      )
    )
    committed = finalize_production_edit(
      service,
      PACKAGE_NAME,
      edit.id,
      version,
      validate_only: ENV["PLAY_VALIDATE_ONLY"] == "true"
    )
  rescue Google::Apis::Error => e
    warn e.body
    raise
  ensure
    service.delete_edit(PACKAGE_NAME, edit.id) unless committed
  end
end

run_production_draft if $PROGRAM_NAME == __FILE__
