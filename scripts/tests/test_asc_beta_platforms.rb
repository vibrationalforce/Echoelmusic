# frozen_string_literal: true

# Run with: ruby scripts/tests/test_asc_beta_platforms.rb
require 'stringio'
require 'tmpdir'
require 'uri'

module PlatformsCliTest
  extend self

  CLI = File.expand_path('../asc-beta.rb', __dir__)
  APP = '1234567890'
  BUILD = '6d573894-16af-464e-b986-65c29ffb8b25'
  API = 'https://api.appstoreconnect.apple.com'
  LINKED = '/v1/betaGroups'
  APP_GROUPS = "/v1/apps/#{APP}/betaGroups"

  def group(id, automatic: false, vision: true)
    { 'type' => 'betaGroups', 'id' => id, 'attributes' => {
      'name' => id, 'isInternalGroup' => automatic, 'hasAccessToAllBuilds' => automatic,
      'iosBuildsAvailableForAppleSiliconMac' => true, 'iosBuildsAvailableForAppleVision' => vision
    } }
  end

  def check(condition, message)
    raise message unless condition
  end

  def run(linked_pages, app_groups, expected_exit)
    Dir.mktmpdir('test-asc-platforms') do |dir|
      summary = File.join(dir, 'summary')
      calls = []
      response = lambda do |method, path, body = nil|
        uri = URI.join(API, path)
        query = URI.decode_www_form(uri.query.to_s).to_h
        calls << [method, uri.host, uri.path, query, body]
        case uri.path
        when '/v1/builds'
          [200, { 'data' => [{ 'type' => 'builds', 'id' => BUILD }] }]
        when "/v1/builds/#{BUILD}"
          [200, { 'data' => { 'type' => 'builds', 'id' => BUILD,
                              'attributes' => { 'processingState' => 'VALID', 'expired' => false } } }]
        when "/v1/builds/#{BUILD}/buildBetaDetail"
          [200, { 'data' => { 'type' => 'buildBetaDetails', 'id' => 'detail', 'attributes' => {
            'internalBuildState' => 'IN_BETA_TESTING', 'externalBuildState' => 'IN_BETA_TESTING'
          } } }]
        when LINKED
          linked_pages.fetch(query.fetch('cursor', 'first'))
        when APP_GROUPS
          [200, { 'data' => app_groups }]
        else
          raise "Unexpected API path #{uri.path}"
        end
      end

      # A fresh module owns the real CLI's methods and constants for each invocation.
      # Its only replacement is the HTTP boundary, which records every request.
      cli = Module.new
      cli.extend(cli)
      cli.define_singleton_method(:call, &response)
      cli.define_singleton_method(:require) do |library|
        Kernel.require(library) unless %w[jwt openssl net/http].include?(library)
      end
      ENV.update('APP_ID' => APP, 'ASC_KEY_ID' => 'unused', 'ASC_ISSUER_ID' => 'unused',
                 'ASC_KEY_CONTENT' => 'unused', 'GITHUB_STEP_SUMMARY' => summary)
      ARGV.replace(%w[platforms 10101 1.0])
      original_stdout, $stdout = $stdout, StringIO.new
      begin
        cli.module_eval(File.read(CLI), CLI, 1)
        raise 'Platform CLI did not return an exit code'
      rescue SystemExit => e
        check(e.status == expected_exit, "Expected exit #{expected_exit}, got #{e.status}: #{$stdout.string}")
      ensure
        $stdout = original_stdout
      end
      check(calls.all? { |method, host, _, _, body| method == :get && host == URI(API).host && body.nil? },
            "Unexpected API request: #{calls.inspect}")
      paths = calls.map { |call| call[2] }
      expected = ['/v1/builds', "/v1/builds/#{BUILD}", "/v1/builds/#{BUILD}/buildBetaDetail",
                  APP_GROUPS] + [LINKED] * linked_pages.size
      check(paths.sort == expected.sort, "Unexpected endpoints: #{paths.inspect}")
      lookup = calls.find { |call| call[2] == '/v1/builds' }[3]
      check(lookup.values_at('filter[app]', 'filter[version]', 'filter[preReleaseVersion.version]',
                             'filter[preReleaseVersion.platform]') == [APP, '10101', '1.0', 'IOS'],
            "Build lookup lost its scope: #{lookup.inspect}")
      linked = calls.find { |call| call[2] == LINKED }[3]
      check(linked.values_at('filter[app]', 'filter[builds]') == [APP, BUILD],
            "Linked groups query lost its scope: #{linked.inspect}")
      File.read(summary)
    end
  end

  def check_rows(report, states)
    ['iPhone + iPad', 'Mac (Apple silicon)', 'Apple Vision Pro'].zip(states).each do |platform, state|
      check(report.include?("| #{platform} | #{state} |"), "Missing #{platform} #{state} row:\n#{report}")
    end
  end

  def test
    external = group('External')
    next_page = "#{API}#{LINKED}?cursor=next"
    linked = { 'first' => [200, { 'data' => [], 'links' => { 'next' => next_page } }],
               'next' => [200, { 'data' => [external] }] }
    report = run(linked, [external], 0)
    check_rows(report, %w[offered offered offered])

    forbidden = { 'first' => [403, { 'errors' => [{ 'code' => 'FORBIDDEN_ERROR' }] }] }
    report = run(forbidden, [external], 2)
    check_rows(report, %w[open open open])
    check(report.include?('403'), "Missing HTTP 403 diagnostic in the job summary:\n#{report}")

    report = run(forbidden, [external, group('Internal', automatic: true, vision: false)], 2)
    check_rows(report, %w[offered offered open])

    report = run({ 'first' => [200, { 'data' => {} }] }, [external], 2)
    check_rows(report, %w[open open open])

    mobile = group('Mobile', vision: false)
    partial = { 'first' => [200, { 'data' => [mobile], 'links' => { 'next' => next_page } }],
                'next' => [200, nil] }
    report = run(partial, [mobile, external], 2)
    check_rows(report, %w[offered offered open])
    check(report.include?('HTTP 200'), "Missing incomplete-page diagnostic:\n#{report}")

    report = run({ 'first' => [200, { 'data' => [] }] }, [external], 1)
    check_rows(report, ['not offered'] * 3)
    puts 'TestFlight platforms CLI: 6 offline scenarios passed.'
  end
end

PlatformsCliTest.test
