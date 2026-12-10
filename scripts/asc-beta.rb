#!/usr/bin/env ruby
# =============================================================================
# APP STORE CONNECT — HAND A VALID BUILD TO THE TESTERS, AND READ WHAT THEY SENT BACK
# =============================================================================
# The Studio upload confirms Apple's processing state (scripts/asc-build-state.rb).
# The platforms command checks tester-group access separately. The founder requested the
# distribution and feedback commands on 2026-11-09.
#
#   ruby scripts/asc-beta.rb distribute <build> <version> <group name> <release file>
#       1. "What to Test" (en-US) from the release file: the part above "Bump this file" plus the
#          device questions; Apple's limit is 4000 characters.
#       2. Testers are told when the build is available (buildBetaDetail.autoNotifyEnabled).
#       3. The build joins the named tester group — the group behind the public link.
#       4. An external group needs Beta App Review: the build is submitted; "already submitted"
#          or "not needed" is reported, not failed.
#   ruby scripts/asc-beta.rb feedback [days]
#       The screenshot and crash feedback testers sent from TestFlight in the last N days
#       (default 7), as Markdown on stdout, crash logs included. Tester names and e-mail
#       addresses are never printed: feedback is read for the product, not for the person.
#   ruby scripts/asc-beta.rb platforms <build> <version>
#       Reads only, changes nothing: on which devices the build is offered to testers — iPhone
#       and iPad, Mac with Apple silicon, Apple Vision Pro — one row each, in the step summary.
#       Exit 0 all offered, 1 one is not, 2 one is open (Apple did not answer), 3 an error.
#       The rules live in scripts/asc_platforms.rb (`--selftest`, no network).
#
# Environment: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_CONTENT (the .p8 text), APP_ID — the same as
# asc-build-state.rb, whose sign-in this repeats. The key is never printed.
#
# ⚠️ Written 2026-11-09 against Apple's documented resources (betaBuildLocalizations,
# buildBetaDetails, betaGroups, betaAppReviewSubmissions, betaFeedbackScreenshotSubmissions,
# betaFeedbackCrashSubmissions). Studio run 101 confirmed the upload and exposed an unsupported
# group lookup in the device report. Group reads below use the documented betaGroups collection.
# `platforms` runs after every upload since 2026-12-03 (studio-testflight.yml, founder: "Plattform-Schritt
# ja"), as a report that never fails the upload; the other subcommands are still wired nowhere.
# =============================================================================

# `platforms` uses 1 for "a device is not offered", so its errors exit 3 instead. Ruby ends
# an uncaught exception with 1, so for `platforms` a crash is turned into 3 here, before any
# require can fail; the other subcommands keep Ruby's own behaviour.
ERROR_EXIT = ARGV[0] == 'platforms' ? 3 : 1
if ERROR_EXIT == 3
  at_exit do
    crash = $!
    if crash && !crash.is_a?(SystemExit)
      puts "::error title=ASC::platforms stopped on #{crash.class}"
      exit ERROR_EXIT
    end
  end
end

require 'jwt'
require 'openssl'
require 'net/http'
require 'uri'
require 'json'
require 'time'

def env!(name)
  value = ENV[name].to_s
  if value.empty?
    puts "::error title=ASC::#{name} is empty"
    exit ERROR_EXIT
  end
  value
end

KEY_ID = env!('ASC_KEY_ID')
ISSUER = env!('ASC_ISSUER_ID')
KEY = env!('ASC_KEY_CONTENT')
APP_ID = env!('APP_ID')
WHATS_NEW_LIMIT = 4000
ASC_ORIGIN = 'https://api.appstoreconnect.apple.com'

def token
  key = OpenSSL::PKey.read(KEY)
  JWT.encode({ iss: ISSUER, exp: Time.now.to_i + 15 * 60, aud: 'appstoreconnect-v1' },
             key, 'ES256', { kid: KEY_ID })
rescue StandardError => e
  puts "::error title=ASC::the private key does not sign an ES256 token (#{e.class})"
  exit ERROR_EXIT
end

# One request; answers [HTTP status, parsed body or {}]. A transport error is status 0.
def call(method, path, body = nil)
  uri = URI.join(ASC_ORIGIN, path)
  return [0, {}] unless uri.is_a?(URI::HTTPS) && uri.origin == ASC_ORIGIN && uri.userinfo.nil?
  http = Net::HTTP.new(uri.host, uri.port)
  http.use_ssl = true
  http.open_timeout = 15
  http.read_timeout = 60
  request = { get: Net::HTTP::Get, post: Net::HTTP::Post, patch: Net::HTTP::Patch }.fetch(method).new(uri)
  request['Authorization'] = "Bearer #{token}"
  if body
    request['Content-Type'] = 'application/json'
    request.body = JSON.generate(body)
  end
  response = http.request(request)
  parsed = response.body.to_s.empty? ? {} : (JSON.parse(response.body) rescue {})
  [response.code.to_i, parsed]
rescue StandardError => e
  [0, { 'transport' => e.class.to_s }]
end

# Apple's error codes and titles distinguish permission errors from other refusals.
def reason(parsed)
  errors = parsed['errors'] if parsed.is_a?(Hash)
  return '' unless errors.is_a?(Array)

  errors.grep(Hash).map { |e| [e['code'], e['title']].compact.join(': ') }.join('; ')
end

def summary(lines)
  path = ENV['GITHUB_STEP_SUMMARY'].to_s
  return if path.empty?
  File.open(path, 'a') { |f| f.puts(lines) }
end

# The release file without the instructions for whoever uploads: everything above
# "Bump this file", then the device questions from "Five things" on.
def whats_new(path)
  text = File.read(path, encoding: "UTF-8")
  lines = text.lines
  cut = lines.index { |l| l.start_with?('Bump this file') }
  questions = lines.index { |l| l.start_with?('Five things') }
  kept = cut ? lines[0...cut] : lines
  kept += ["\n"] + lines[questions..] if cut && questions && questions > cut
  out = kept.join.strip
  out.length > WHATS_NEW_LIMIT ? out[0, WHATS_NEW_LIMIT - 1] + '…' : out
end

def public_platform_report?
  ARGV[0] == 'platforms' && (ENV['GITHUB_ACTIONS'] == 'true' || ENV['ASC_PUBLIC_REPORT'] == '1')
end

def find_build(build, version, platform: nil)
  filters = { 'filter[app]' => APP_ID, 'filter[version]' => build,
              'filter[preReleaseVersion.version]' => version, 'limit' => 1 }
  filters['filter[preReleaseVersion.platform]'] = platform if platform
  query = URI.encode_www_form(filters)
  code, parsed = call(:get, "/v1/builds?#{query}")
  data = parsed['data'] if parsed.is_a?(Hash)
  id = data.first['id'] if data.is_a?(Array) && data.first.is_a?(Hash)
  unless code == 200 && id.is_a?(String) && !id.empty?
    if public_platform_report?
      message = "Build lookup unavailable (HTTP #{code})."
      puts "::error title=ASC::#{message}"
      summary(['## TestFlight access unverified', message])
    else
      puts "::error title=ASC::build #{build} (#{version}) not found (HTTP #{code}) #{reason(parsed)}"
    end
    exit ERROR_EXIT
  end
  id
end

def distribute(build, version, group_name, release_file)
  build_id = find_build(build, version)
  notes = whats_new(release_file)
  failures = []

  # 1. What to Test
  code, parsed = call(:get, "/v1/builds/#{build_id}/betaBuildLocalizations")
  existing = (parsed['data'] || []).find { |l| l.dig('attributes', 'locale') == 'en-US' }
  code, parsed = if existing
                   call(:patch, "/v1/betaBuildLocalizations/#{existing['id']}",
                        { data: { type: 'betaBuildLocalizations', id: existing['id'], attributes: { whatsNew: notes } } })
                 else
                   call(:post, '/v1/betaBuildLocalizations',
                        { data: { type: 'betaBuildLocalizations', attributes: { locale: 'en-US', whatsNew: notes },
                                  relationships: { build: { data: { type: 'builds', id: build_id } } } } })
                 end
  if [200, 201].include?(code)
    puts "[ASC] What to Test set (#{notes.length} characters)"
  else
    failures << "What to Test: HTTP #{code} #{reason(parsed)}"
  end

  # 2. Tell the testers when it is available
  code, parsed = call(:get, "/v1/builds/#{build_id}/buildBetaDetail")
  detail_id = parsed.dig('data', 'id')
  if detail_id
    code, parsed = call(:patch, "/v1/buildBetaDetails/#{detail_id}",
                        { data: { type: 'buildBetaDetails', id: detail_id, attributes: { autoNotifyEnabled: true } } })
    code == 200 ? puts('[ASC] testers are notified when the build is available') : failures << "notify: HTTP #{code} #{reason(parsed)}"
  else
    failures << "notify: no buildBetaDetail (HTTP #{code}) #{reason(parsed)}"
  end

  # 3. Into the group
  code, parsed = call(:get, "/v1/betaGroups?filter%5Bapp%5D=#{APP_ID}&filter%5Bname%5D=#{URI.encode_www_form_component(group_name)}&limit=1")
  group = (parsed['data'] || [])[0]
  if group.nil?
    puts "::error title=ASC::no tester group named \"#{group_name}\" (HTTP #{code}) — create it in App Store Connect first"
    exit ERROR_EXIT
  end
  external = !group.dig('attributes', 'isInternalGroup')
  code, parsed = call(:post, "/v1/betaGroups/#{group['id']}/relationships/builds",
                      { data: [{ type: 'builds', id: build_id }] })
  code == 204 ? puts("[ASC] build #{build} added to \"#{group_name}\"") : failures << "group: HTTP #{code} #{reason(parsed)}"

  # 4. Beta App Review for an external group
  if external
    code, parsed = call(:post, '/v1/betaAppReviewSubmissions',
                        { data: { type: 'betaAppReviewSubmissions',
                                  relationships: { build: { data: { type: 'builds', id: build_id } } } } })
    case code
    when 201 then puts('[ASC] submitted for Beta App Review')
    when 409, 422 then puts("[ASC] Beta App Review: #{reason(parsed)} (not an error)")
    else failures << "review: HTTP #{code} #{reason(parsed)}"
    end
  end

  if failures.empty?
    summary(["## TestFlight: build #{build} handed to \"#{group_name}\"", '- What to Test set, testers notified on availability'])
    exit 0
  end
  failures.each { |f| puts "::warning title=TestFlight distribution::#{f}" }
  summary(["## TestFlight: build #{build} uploaded, distribution incomplete"] + failures.map { |f| "- #{f}" })
  exit 0 # the upload itself succeeded; a partial hand-over is a warning to act on, not a red run
end

PRIVATE = /email|name|tester/i

def beta_group?(record)
  return false unless record.is_a?(Hash) && record['type'] == 'betaGroups'
  return false unless record['id'].is_a?(String) && !record['id'].empty?

  record['attributes'].nil? || record['attributes'].is_a?(Hash)
end

# With a block, preserve already-read pages and report why the list is incomplete.
def listed(path, groups: false)
  items = []
  seen = {}
  url = path
  while url
    code, parsed = call(:get, url)
    records = parsed.is_a?(Hash) ? parsed['data'] : nil
    why = if code != 200
            reason(parsed)
          elsif !records.is_a?(Array)
            'answer is not a list'
          elsif groups && !records.all? { |record| beta_group?(record) }
            'invalid beta group record'
          end
    if why.nil?
      items.concat(records)
      seen[url] = true
      links = parsed.fetch('links', {})
      if links.is_a?(Hash)
        url = links['next']
        break if url.nil?
        next if url.is_a?(String) && !url.empty? && !seen[url]
      end
      why = 'invalid pagination link'
    end
    message = "#{path.split('?').first} HTTP #{code} #{why}".strip
    if block_given?
      yield message, code
      break
    end
    puts "::error title=ASC::#{message}"
    exit ERROR_EXIT
  end
  items
end

def feedback(days)
  since = Time.now - days * 86_400
  puts "# TestFlight feedback, last #{days} days (#{Time.now.utc.strftime('%F %R')} UTC)"
  { 'Screenshot feedback' => 'betaFeedbackScreenshotSubmissions',
    'Crash feedback' => 'betaFeedbackCrashSubmissions' }.each do |title, kind|
    items = listed("/v1/apps/#{APP_ID}/#{kind}?limit=50").select do |item|
      created = item.dig('attributes', 'createdDate')
      created.nil? || Time.parse(created) >= since
    end
    puts "\n## #{title}: #{items.size}"
    items.each do |item|
      attrs = (item['attributes'] || {}).reject { |k, _| k.match?(PRIVATE) }
      puts "\n### #{attrs.delete('createdDate')} · #{item['id']}"
      comment = attrs.delete('comment')
      puts "> #{comment.to_s.gsub("\n", "\n> ")}" unless comment.to_s.empty?
      attrs.each { |k, v| puts "- #{k}: #{v}" unless v.nil? || v.is_a?(Hash) || v.is_a?(Array) }
      next unless kind == 'betaFeedbackCrashSubmissions'
      code, parsed = call(:get, "/v1/betaFeedbackCrashSubmissions/#{item['id']}/crashLog")
      log = parsed.dig('data', 'attributes', 'logText')
      puts(log ? "\n```\n#{log}\n```" : "- crash log: HTTP #{code} #{reason(parsed)}")
    end
  end
end

# Reads only. The two group switches are Michael's setting in App Store Connect; this never
# writes them.
def platforms(build, version)
  require_relative 'asc_platforms'
  build_id = find_build(build, version, platform: 'IOS')
  code, parsed = call(:get, "/v1/builds/#{build_id}")
  resource = parsed['data'] if parsed.is_a?(Hash)
  unless code == 200 && resource.is_a?(Hash) && resource['attributes'].is_a?(Hash)
    message = if public_platform_report?
                "Build information unavailable (HTTP #{code})."
              else
                "build #{build} information unavailable (HTTP #{code}) #{reason(parsed)}".strip
              end
    puts "::error title=ASC::#{message}"
    summary(["## TestFlight group availability", message])
    exit ERROR_EXIT
  end
  build_attrs = resource['attributes']
  code, parsed = call(:get, "/v1/builds/#{build_id}/buildBetaDetail")
  detail_code = code
  detail = parsed['data'] if code == 200 && parsed.is_a?(Hash)
  detail_attrs = detail['attributes'] if detail.is_a?(Hash) && detail['attributes'].is_a?(Hash)
  notes = []
  notes << "buildBetaDetail HTTP #{code}: beta states unavailable" unless detail_attrs

  # Explicit links and automatic access for internal groups are independent evidence.
  fields = 'name,isInternalGroup,hasAccessToAllBuilds,iosBuildsAvailableForAppleSiliconMac,iosBuildsAvailableForAppleVision'
  options = { 'fields[betaGroups]' => fields, 'limit' => 200 }
  filter = options.merge('filter[app]' => APP_ID, 'filter[builds]' => build_id)
  link_error = app_error = link_code = app_code = nil
  linked = listed("/v1/betaGroups?#{URI.encode_www_form(filter)}", groups: true) do |error, status|
    link_error, link_code = error, status
  end
  groups = listed("/v1/apps/#{APP_ID}/betaGroups?#{URI.encode_www_form(options)}", groups: true) do |error, status|
    app_error, app_code = error, status
  end
  notes.concat([link_error, app_error].compact)
  known = (groups + linked).uniq { |g| g['id'] }
  rows = AscPlatforms.rows(build_attrs, detail_attrs, known, linked.map { |g| g['id'] },
                           groups_complete: app_error.nil?, links_complete: link_error.nil?)
  if public_platform_report?
    require_relative 'asc_public_report'
    table = AscPublicReport.lines(build, version, rows, build_attrs, detail_attrs,
                                 detail: [!detail_attrs.nil?, detail_code],
                                 linked: [link_error.nil?, link_code],
                                 app: [app_error.nil?, app_code])
  else
    table = AscPlatforms.table(build, rows)
    table << ''
    table << "- Apple processing: #{build_attrs['processingState'] || 'unknown'}"
    table << "- Internal testing: #{detail_attrs&.dig('internalBuildState') || 'unknown'}"
    table << "- External testing: #{detail_attrs&.dig('externalBuildState') || 'unknown'}"
    notes.each { |note| table << "- Incomplete Apple response: #{note}" }
  end
  puts table
  summary(table)
  verdict = AscPlatforms.exit_code(rows)
  if verdict != 0
    puts '::warning title=TestFlight groups::See group availability by device.'
  end
  exit verdict
rescue StandardError
  raise unless public_platform_report?

  message = 'TestFlight access unverified: the read-only diagnostic failed.'
  puts "::error title=ASC::#{message}"
  summary(['## TestFlight access unverified', message])
  exit ERROR_EXIT
end

case ARGV[0]
when 'distribute'
  build, version, group_name, release_file = ARGV[1..4]
  if [build, version, group_name, release_file].any? { |a| a.to_s.empty? } || !File.file?(release_file.to_s)
    puts '::error title=ASC::usage: asc-beta.rb distribute <build> <version> <group name> <release file>'
    exit ERROR_EXIT
  end
  distribute(build, version, group_name, release_file)
when 'feedback'
  feedback((ARGV[1] || '7').to_i.clamp(1, 90))
when 'platforms'
  build, version = ARGV[1..2]
  if [build, version].any? { |a| a.to_s.empty? }
    puts '::error title=ASC::usage: asc-beta.rb platforms <build> <version>'
    exit ERROR_EXIT
  end
  platforms(build, version)
else
  puts '::error title=ASC::usage: asc-beta.rb distribute <build> <version> <group> <release file> | feedback [days] | platforms <build> <version>'
  exit ERROR_EXIT
end
