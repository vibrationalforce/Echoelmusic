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
  def self.access(group, linked_ids, links_complete)
    attrs = group['attributes'] || {}
    return true if linked_ids.include?(group['id'])
    return true if attrs['isInternalGroup'] == true && attrs['hasAccessToAllBuilds'] == true
    return nil unless links_complete
    return nil if attrs['isInternalGroup'].nil?
    return false unless attrs['isInternalGroup']

    false if attrs['hasAccessToAllBuilds'] == false
  end

  # true, false or nil for one group and one platform row.
  def self.offered(group, linked_ids, links_complete, switch)
    reach = access(group, linked_ids, links_complete)
    return reach if switch.nil? || reach == false

    value = (group['attributes'] || {})[switch]
    return false if value == false

    reach if value == true
  end

  # Whether the build itself can be installed at all: processed, valid, not expired.
  # Answers [state, reason]: :yes, :no or :open.
  def self.build_state(build_attrs)
    state = build_attrs['processingState']
    return [:no, 'expired'] if build_attrs['expired'] == true
    return [:no, state] if %w[INVALID FAILED].include?(state)
    return [:open, 'expiry not answered'] unless build_attrs['expired'] == false
    return [:yes, 'VALID'] if state == 'VALID'

    [:open, state || 'not visible']
  end

  BLOCKED = %w[PROCESSING PROCESSING_EXCEPTION MISSING_EXPORT_COMPLIANCE EXPIRED
               IN_EXPORT_COMPLIANCE_REVIEW READY_FOR_BETA_SUBMISSION WAITING_FOR_BETA_REVIEW
               IN_BETA_REVIEW BETA_REJECTED NOT_APPLICABLE].freeze

  # Ready/approved can precede invitations or manual notification. Unknown Apple states
  # likewise give no evidence that testing has started.
  def self.active(state)
    return true if state == 'IN_BETA_TESTING'
    return false if BLOCKED.include?(state)

    nil
  end

  # One row per platform: [platform, :yes | :no | :open, groups that offer it, detail].
  # A group counts only once Apple let the build into its kind of testing (internal or
  # external). detail_attrs nil = Apple did not answer the beta detail: every row is open.
  def self.rows(build_attrs, detail_attrs, groups, linked_ids, groups_complete: true, links_complete: true)
    linked_ids = linked_ids.compact # a record without an id links nothing
    built, why = build_state(build_attrs)
    built, why = [:open, 'beta detail not answered'] if built == :yes && detail_attrs.nil?
    internal = active(detail_attrs&.fetch('internalBuildState', nil))
    external = active(detail_attrs&.fetch('externalBuildState', nil))
    # An unseen group can receive all builds automatically if internal, or be explicitly
    # linked if the build-filtered group list also has missing pages.
    unseen = !groups_complete && (internal != false || (!links_complete && external != false))
    PLATFORMS.map do |platform, switch|
      if built != :yes
        next [platform, built, [], "build #{why}"]
      end

      offering = []
      unknown = []
      groups.each do |group|
        verdict = offered(group, linked_ids, links_complete, switch)
        name = group.dig('attributes', 'name').to_s
        ready = case group.dig('attributes', 'isInternalGroup')
                when true then internal
                when false then external
                else internal if internal == external
                end
        if verdict == true && ready == true
          offering << name
        elsif verdict != false && ready != false
          unknown << name
        end
      end
      verdict = if offering.any? then :yes
                elsif unknown.any? || unseen then :open
                else :no
                end
      notes = []
      notes << "unconfirmed for: #{unknown.join(', ')}" unless unknown.empty?
      notes << 'group list incomplete' if unseen
      [platform, verdict, offering, notes.join('. ')]
    end
  end

  # 0 = every platform offered · 1 = one is not · 2 = one is still open (and none is "not").
  # asc-beta.rb exits 3 on an error, so an error never reads as an answer.
  def self.exit_code(rows)
    verdicts = rows.map { |r| r[1] }
    return 1 if verdicts.include?(:no)
    return 2 if verdicts.include?(:open)

    0
  end

  def self.table(build, rows)
    word = { yes: 'offered', no: 'not offered', open: 'open' }
    ["## TestFlight build #{build}: group availability by device", '',
     '| Device | Offered through a group | Groups | Note |', '|---|---|---|---|'] +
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
    ready = { 'internalBuildState' => 'IN_BETA_TESTING' }
    rows = rows(valid, ready, [inside], [])
    check.call('internal, all builds: iPhone', rows[0][1], :yes)
    check.call('internal, all builds: Mac switch on', rows[1][1], :yes)
    check.call('internal, all builds: Vision switch off', rows[2][1], :no)
    check.call('a platform off is exit 1', exit_code(rows), 1)

    silent = { 'id' => 'g2', 'attributes' => { 'name' => 'Team', 'isInternalGroup' => true } }
    rows = rows(valid, ready, [silent], [])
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
    testing = { 'internalBuildState' => 'IN_BETA_TESTING', 'externalBuildState' => 'IN_BETA_TESTING' }
    check.call('denied links leave explicit access open',
               rows(valid, testing, [outside], [], links_complete: false)[0][1], :open)
    check.call('automatic access survives denied links',
               rows(valid, testing, [inside], [], links_complete: false).map { |r| r[1] }, %i[yes yes no])
    check.call('unread group pages could contain another group with Vision enabled',
               rows(valid, testing, [inside], [], groups_complete: false).map { |r| r[1] }, %i[yes yes open])
    check.call('links already observed on a partial page count',
               rows(valid, testing, [outside], ['g3'], groups_complete: false, links_complete: false)[0][1], :yes)
    check.call('no pages readable leaves all platforms open',
               rows(valid, testing, [], [], groups_complete: false, links_complete: false).map { |r| r[1] },
               %i[open open open])
    blocked = { 'internalBuildState' => 'MISSING_EXPORT_COMPLIANCE', 'externalBuildState' => 'BETA_REJECTED' }
    check.call('neither kind can test even if group pages are missing',
               rows(valid, blocked, [], [], groups_complete: false, links_complete: false)[0][1], :no)
    %w[READY_FOR_BETA_TESTING BETA_APPROVED NEW_APPLE_STATE].each do |state|
      check.call("external #{state} leaves active testing open",
                 rows(valid, { 'externalBuildState' => state }, [outside], ['g3'])[0][1], :open)
    end
    check.call('internal ready does not confirm active testing',
               rows(valid, { 'internalBuildState' => 'READY_FOR_BETA_TESTING' }, [inside], [])[0][1], :open)

    check.call('expired build', rows({ 'processingState' => 'VALID', 'expired' => true }, ready, [inside], [])[0][1], :no)
    check.call('failed processing blocks an offer even if expiry was omitted',
               rows({ 'processingState' => 'FAILED' }, nil, [], [], groups_complete: false)[0][1], :no)
    check.call('processing build', rows({ 'processingState' => 'PROCESSING', 'expired' => false }, ready, [inside], [])[0][1], :open)
    check.call('no groups', rows(valid, ready, [], [])[0][1], :no)
    check.call('table has a row per device', table(1, rows(valid, ready, [inside], [])).length, 4 + PLATFORMS.length)
    check.call('beta detail not answered: all open', rows(valid, nil, [inside], []).map { |r| r[1] }, %i[open open open])
    check.call('internal state not answered: open', rows(valid, {}, [inside], [])[0][1], :open)
    check.call('internal state blocks testing: not offered',
               rows(valid, { 'internalBuildState' => 'MISSING_EXPORT_COMPLIANCE' }, [inside], [])[0][1], :no)
    unsure = { 'id' => 'g4', 'attributes' => { 'name' => 'Linked' } }
    check.call('linked group, kind not answered, only external ready: open',
               rows(valid, { 'externalBuildState' => 'IN_BETA_TESTING' }, [unsure], ['g4'])[0][1], :open)
    check.call('linked group, kind not answered, both ready: offered',
               rows(valid, { 'externalBuildState' => 'IN_BETA_TESTING', 'internalBuildState' => 'IN_BETA_TESTING' },
                    [unsure], ['g4'])[0][1], :yes)
    nameless = { 'attributes' => { 'name' => 'NoId', 'isInternalGroup' => false } }
    check.call('group without id, link without id: not offered',
               rows(valid, { 'externalBuildState' => 'IN_BETA_TESTING' }, [nameless], [nil])[0][1], :no)
    check.call('expiry not answered: open', rows({ 'processingState' => 'VALID' }, ready, [inside], [])[0][1], :open)

    if failures.empty?
      puts "asc_platforms selftest: all checks pass"
      return true
    end
    failures.each { |f| puts "FAIL #{f}" }
    false
  end
end

exit(AscPlatforms.selftest ? 0 : 1) if $PROGRAM_NAME == __FILE__ && ARGV[0] == '--selftest'
