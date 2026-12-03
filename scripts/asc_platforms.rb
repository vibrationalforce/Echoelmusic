#!/usr/bin/env ruby
# frozen_string_literal: true
# =============================================================================
# TESTFLIGHT — ON WHICH DEVICES IS A BUILD OFFERED? (pure, no network)
# =============================================================================
# The iPhone and iPad build of Echoelmusic can also be offered to testers on Macs with Apple
# silicon and on Apple Vision Pro. Apple decides that per tester group, with two switches on
# the group. The upload pipeline checks only that Apple processed the build (VALID,
# scripts/asc-build-state.rb), not whether any group can install it, nor on which devices.
# This file turns what App Store Connect answers into one row per device class.
# `scripts/asc-beta.rb platforms` does the reading and is the only caller.
#
#   ruby scripts/asc_platforms.rb --selftest
#
# Every value Apple does not answer stays "unknown", never "yes": a missing attribute is a
# finding to read, not a pass. ⚠️ The group attribute names
# (iosBuildsAvailableForAppleSiliconMac, iosBuildsAvailableForAppleVision, hasAccessToAllBuilds)
# are taken from Apple's App Store Connect API documentation and have NOT been read against a
# live answer yet; if Apple names them differently, the rows say "unknown".
# =============================================================================

module AscPlatforms
  PLATFORMS = [
    ['iPhone + iPad', nil],
    ['Mac (Apple silicon)', 'iosBuildsAvailableForAppleSiliconMac'],
    ['Apple Vision Pro', 'iosBuildsAvailableForAppleVision']
  ].freeze

  # Does a group give its testers this build? An internal group with access to all builds
  # does without being linked to it; any other group only when the build is in it.
  # true, false, or nil (unknown).
  def self.access(group, linked_ids)
    attrs = group['attributes'] || {}
    return true if linked_ids.include?(group['id'])
    return nil if attrs['isInternalGroup'].nil?
    return false unless attrs['isInternalGroup']
    return nil if attrs['hasAccessToAllBuilds'].nil?

    attrs['hasAccessToAllBuilds'] == true
  end

  # true, false or nil for one group and one platform row.
  def self.offered(group, linked_ids, switch)
    reach = access(group, linked_ids)
    return reach if switch.nil? || reach != true

    value = (group['attributes'] || {})[switch]
    value.nil? ? nil : value == true
  end

  # Whether the build itself can be installed at all: processed, valid, not expired.
  # Answers [state, reason]: :yes, :no or :open.
  def self.build_state(build_attrs)
    state = build_attrs['processingState']
    return [:no, 'expired'] if build_attrs['expired'] == true
    return [:yes, 'VALID'] if state == 'VALID'
    return [:no, state] if %w[INVALID FAILED].include?(state)

    [:open, state || 'not visible']
  end

  # One row per platform: [platform, :yes | :no | :open, groups that offer it, detail].
  # External groups count only once Apple let the build into external testing.
  def self.rows(build_attrs, detail_attrs, groups, linked_ids)
    built, why = build_state(build_attrs)
    external_state = (detail_attrs || {})['externalBuildState']
    external_ok = %w[IN_BETA_TESTING BETA_APPROVED].include?(external_state)
    PLATFORMS.map do |platform, switch|
      if built != :yes
        next [platform, built, [], "build #{why}"]
      end

      offering = []
      unknown = []
      groups.each do |group|
        verdict = offered(group, linked_ids, switch)
        internal = (group['attributes'] || {})['isInternalGroup'] == true
        name = (group['attributes'] || {})['name'].to_s
        if verdict == true && (internal || external_ok)
          offering << name
        elsif verdict.nil? || (verdict == true && !internal && external_state.nil?)
          unknown << name
        end
      end
      verdict = if offering.any? then :yes
                elsif unknown.any? then :open
                else :no
                end
      detail = unknown.empty? ? '' : "unknown for: #{unknown.join(', ')}"
      [platform, verdict, offering, detail]
    end
  end

  # 0 = every platform offered · 1 = one is not · 2 = one is still open (and none is "not").
  def self.exit_code(rows)
    verdicts = rows.map { |r| r[1] }
    return 1 if verdicts.include?(:no)
    return 2 if verdicts.include?(:open)

    0
  end

  def self.table(build, rows)
    word = { yes: 'offered', no: 'not offered', open: 'open' }
    ["## TestFlight build #{build}: devices", '',
     '| Device | Offered | Groups | Note |', '|---|---|---|---|'] +
      rows.map { |p, v, g, d| "| #{p} | #{word.fetch(v)} | #{g.join(', ')} | #{d} |" }
  end

  def self.selftest
    failures = []
    check = ->(label, got, want) { failures << "#{label}: got #{got.inspect}, want #{want.inspect}" unless got == want }
    valid = { 'processingState' => 'VALID', 'expired' => false }
    inside = { 'id' => 'g1', 'attributes' => { 'name' => 'Team', 'isInternalGroup' => true,
                                               'hasAccessToAllBuilds' => true,
                                               'iosBuildsAvailableForAppleSiliconMac' => true,
                                               'iosBuildsAvailableForAppleVision' => false } }
    rows = rows(valid, {}, [inside], [])
    check.call('internal, all builds: iPhone', rows[0][1], :yes)
    check.call('internal, all builds: Mac switch on', rows[1][1], :yes)
    check.call('internal, all builds: Vision switch off', rows[2][1], :no)
    check.call('a platform off is exit 1', exit_code(rows), 1)

    silent = { 'id' => 'g2', 'attributes' => { 'name' => 'Team', 'isInternalGroup' => true } }
    rows = rows(valid, {}, [silent], [])
    check.call('no attributes answered: open, never yes', rows.map { |r| r[1] }, %i[open open open])
    check.call('open is exit 2', exit_code(rows), 2)

    outside = { 'id' => 'g3', 'attributes' => { 'name' => 'Public', 'isInternalGroup' => false,
                                                'iosBuildsAvailableForAppleSiliconMac' => true,
                                                'iosBuildsAvailableForAppleVision' => true } }
    rows = rows(valid, { 'externalBuildState' => 'WAITING_FOR_BETA_REVIEW' }, [outside], ['g3'])
    check.call('external group before review: not offered', rows[0][1], :no)
    rows = rows(valid, { 'externalBuildState' => 'IN_BETA_TESTING' }, [outside], ['g3'])
    check.call('external group in testing: all offered', rows.map { |r| r[1] }, %i[yes yes yes])
    check.call('all offered is exit 0', exit_code(rows), 0)
    rows = rows(valid, { 'externalBuildState' => 'IN_BETA_TESTING' }, [outside], [])
    check.call('external group without the build: not offered', rows[0][1], :no)

    check.call('expired build', rows({ 'processingState' => 'VALID', 'expired' => true }, {}, [inside], [])[0][1], :no)
    check.call('processing build', rows({ 'processingState' => 'PROCESSING' }, {}, [inside], [])[0][1], :open)
    check.call('no groups', rows(valid, {}, [], [])[0][1], :no)
    check.call('table has a row per device', table(1, rows(valid, {}, [inside], [])).length, 4 + PLATFORMS.length)

    if failures.empty?
      puts "asc_platforms selftest: all checks pass"
      return true
    end
    failures.each { |f| puts "FAIL #{f}" }
    false
  end
end

exit(AscPlatforms.selftest ? 0 : 1) if $PROGRAM_NAME == __FILE__ && ARGV[0] == '--selftest'
