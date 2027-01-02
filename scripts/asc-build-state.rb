#!/usr/bin/env ruby
# =============================================================================
# APP STORE CONNECT — DID THE BUILD LAND, AND WHAT DID APPLE MAKE OF IT?
# =============================================================================
# The Studio upload stopped at "xcodebuild -exportArchive returned 0" (ultra-audit
# 2026-10-20, TF-4/TF-9): a key that cannot sign in, a build Apple renumbered, or a build that
# processing rejects as INVALID were all invisible to the pipeline. The legacy testflight.yml
# polled App Store Connect after every upload; this is that lesson, for Echoel Studio.
#
#   ruby scripts/asc-build-state.rb auth                 # sign in once: GET /v1/apps/<APP_ID>
#   ruby scripts/asc-build-state.rb preflight-internal <build> # require valid predecessor and free number
#   ruby scripts/asc-build-state.rb wait <build> <ver>   # poll until VALID, INVALID or FAILED
#
# Environment: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_CONTENT (the .p8 text), APP_ID.
# The key is read from the environment only and is never printed; only HTTP status codes and
# Apple's public build attributes reach the log.
#
# Exit codes: 0 = signed in / build VALID · 1 = refused (bad key, INVALID/FAILED build, a
# number that is not ours) · 0 with a ::warning:: when processing outlasts the wait — the upload
# itself already succeeded, and Apple's ingest time varies. Verified internal builds
# 10103 through 10110 must instead fail closed on unconfirmed processing.
#
# `jwt` is a dependency of the fastlane gem the workflow installs before this runs.
# =============================================================================

require 'jwt'
require 'openssl'
require 'net/http'
require 'uri'
require 'json'

def env!(name)
  value = ENV[name].to_s
  if value.empty?
    puts "::error title=ASC::#{name} is empty"
    exit 1
  end
  value
end

KEY_ID = env!('ASC_KEY_ID')
ISSUER = env!('ASC_ISSUER_ID')
KEY = env!('ASC_KEY_CONTENT')
APP_ID = env!('APP_ID')

unless KEY.include?('BEGIN PRIVATE KEY')
  puts '::error title=ASC::APP_STORE_CONNECT_PRIVATE_KEY has no PEM header (BEGIN PRIVATE KEY)'
  exit 1
end

def token
  key = OpenSSL::PKey.read(KEY)
  JWT.encode({ iss: ISSUER, exp: Time.now.to_i + 15 * 60, aud: 'appstoreconnect-v1' },
             key, 'ES256', { kid: KEY_ID })
rescue StandardError => e
  puts "::error title=ASC::the private key does not sign an ES256 token (#{e.class})"
  exit 1
end

def get(path)
  uri = URI("https://api.appstoreconnect.apple.com#{path}")
  http = Net::HTTP.new(uri.host, uri.port)
  http.use_ssl = true
  http.open_timeout = 15
  http.read_timeout = 30
  request = Net::HTTP::Get.new(uri)
  request['Authorization'] = "Bearer #{token}"
  response = http.request(request)
  [response.code.to_i, response.body.to_s]
rescue StandardError => e
  [0, e.class.to_s]
end

def summary(lines)
  path = ENV['GITHUB_STEP_SUMMARY'].to_s
  return if path.empty?
  File.open(path, 'a') { |f| f.puts(lines) }
end

case ARGV[0]
when 'auth'
  code, body = get("/v1/apps/#{APP_ID}")
  if code == 200
    puts "[OK] App Store Connect accepts the key (app #{APP_ID})"
    exit 0
  end
  # Apple names the reason in the error body (public error codes, no key material). A 403 is
  # not always the key's role: a missing or expired agreement answers 403 too (run 77,
  # 2026-11-14, the same key that signed in 30 hours before), and only the code tells them apart.
  apple = begin
    first = JSON.parse(body).fetch('errors', []).first || {}
    [first['code'], first['title']].compact.join(': ')
  rescue StandardError
    ''
  end
  hint = if apple.include?('REQUIRED_AGREEMENTS')
           'a required agreement is missing or expired; the Account Holder accepts it in App Store Connect'
         else
           { 401 => 'the key, key ID or issuer ID is wrong, or the key was revoked',
             403 => 'the key lacks the App Manager or Admin role, or an agreement is not accepted',
             404 => 'this key cannot see the app' }[code] || 'no usable answer'
         end
  puts "::error title=ASC sign-in failed::HTTP #{code} — #{hint}#{apple.empty? ? '' : " (Apple: #{apple})"}"
  exit 1

when 'preflight-10102', 'preflight-internal'
  target = ARGV[0] == 'preflight-10102' ? '10102' : ARGV[1]
  predecessor = { '10102' => '10101', '10103' => '10102', '10104' => '10103',
                  '10105' => '10104', '10106' => '10105', '10107' => '10105', '10108' => '10107', '10109' => '10108',
                  '10110' => '10109' }[target]
  abort '::error title=ASC::Not a reserved internal build number' unless predecessor
  # Read-only. Never treat a failed or malformed response as an available number.
  query = "filter%5Bapp%5D=#{APP_ID}&filter%5BpreReleaseVersion.version%5D=1.0" \
          '&filter%5BpreReleaseVersion.platform%5D=IOS&limit=1'
  read_builds = lambda do |suffix|
    code, body = get("/v1/builds?#{query}&#{suffix}")
    stop = '::error title=ASC::Cannot verify iOS 1.0 build numbers'
    abort "#{stop} (HTTP #{code})" unless code == 200
    result = JSON.parse(body)
    abort stop unless result.is_a?(Hash) && result['data'].is_a?(Array)
    result['data']
  rescue JSON::ParserError
    abort stop
  end
  previous = read_builds.call('sort=-uploadedDate')
  attrs = previous.first['attributes'] if previous.size == 1 && previous.first.is_a?(Hash)
  unless attrs.is_a?(Hash) && attrs['version'] == predecessor && attrs['processingState'] == 'VALID'
    abort "::error title=ASC::Expected #{predecessor} to be the latest valid iOS 1.0 build"
  end
  # 10106 stopped before submission. For its replacement, require the last
  # confirmed predecessor and an explicitly empty reserved slot as well as
  # an empty target. Recheck both under the signing lock before upload.
  # 10108 through 10110 must not find a late 10106 either.
  if %w[10107 10108 10109 10110].include?(target) && !read_builds.call("filter%5Bversion%5D=10106").empty?
    abort '::error title=ASC::Reserved 1.0 (10106) is already present. Stop and reconcile before submission.'
  end
  unless read_builds.call("filter%5Bversion%5D=#{target}").empty?
    abort "::error title=ASC::Build 1.0 (#{target}) is already present"
  end
  puts "[ASC] Latest iOS 1.0 build is #{predecessor} and no #{target} is visible"

when 'wait'
  build = ARGV[1].to_s
  version = ARGV[2].to_s
  if build.empty? || version.empty?
    puts '::error title=ASC::usage: wait <build number> <marketing version>'
    exit 1
  end
  query = "filter%5Bapp%5D=#{APP_ID}&filter%5Bversion%5D=#{build}" \
          "&filter%5BpreReleaseVersion.version%5D=#{URI.encode_www_form_component(version)}&limit=1"
  verified_internal = %w[10103 10104 10105 10106 10107 10108 10109 10110].include?(build)
  query += '&filter%5BpreReleaseVersion.platform%5D=IOS' if verified_internal
  last_state = nil
  40.times do |i|
    code, body = get("/v1/builds?#{query}")
    if code == 200
      data = (JSON.parse(body)['data'] || []) rescue []
      unless data.empty?
        attrs = data[0]['attributes'] || {}
        if %w[10105 10106 10107 10108 10109 10110].include?(build) && (data.size != 1 || attrs['version'] != build)
          abort '::error title=ASC::Unconfirmed internal build number'
        end
        state = attrs['processingState'] || 'UNKNOWN'
        if state != last_state
          puts "[ASC] build #{build} (#{version}) id=#{data[0]['id']} state=#{state} " \
               "uploaded=#{attrs['uploadedDate']} nonExemptEncryption=#{attrs['usesNonExemptEncryption'].inspect}"
          last_state = state
        end
        case state
        when 'VALID'
          summary(["## App Store Connect: build #{build} (#{version}) is VALID",
                   "- uploaded: `#{attrs['uploadedDate']}`",
                   "- usesNonExemptEncryption: `#{attrs['usesNonExemptEncryption'].inspect}`"])
          exit 0
        when 'INVALID', 'FAILED'
          puts "::error title=ASC processing::build #{build} (#{version}) is #{state}; Apple's e-mail names the reason"
          summary(["## App Store Connect: build #{build} (#{version}) is #{state}"])
          exit 1
        end
      end
    elsif code == 401 || code == 403
      puts "::error title=ASC::HTTP #{code} while polling — the key stopped working mid-run"
      exit 1
    end
    puts "[attempt #{i + 1}/40] build #{build} #{last_state ? "still #{last_state}" : 'not visible yet'} (HTTP #{code}); next look in 45 s"
    sleep 45
  end
  abort "::error title=ASC::#{build} was submitted but remains unconfirmed. Check Apple before another attempt." if verified_internal
  puts "::warning title=ASC slow::build #{build} was uploaded but is #{last_state || 'not visible'} after 30 min — check TestFlight"
  summary(["## App Store Connect: build #{build} uploaded, #{last_state || 'not visible'} after 30 min (non-fatal)"])
  exit 0

else
  puts '::error title=ASC::usage: asc-build-state.rb auth | preflight-internal <build> | wait <build> <version>'
  exit 1
end
