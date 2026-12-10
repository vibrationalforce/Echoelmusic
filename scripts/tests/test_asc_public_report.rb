# frozen_string_literal: true
require_relative '../asc_public_report'

# Raw ASC content is deliberately hostile: a public job must not echo any of it.
secret = "PRIVATE-GROUP\n::error::token-like-value"
rows = [['iPhone + iPad', :yes, [secret], secret],
        ['Mac (Apple silicon)', :open, [], secret],
        ['Apple Vision Pro', :no, [], ''],
        [secret, :yes, [], '']]
checks = { detail: [true, 200], linked: [false, 403], app: [true, nil] }
report = AscPublicReport.lines('10101', '1.0', rows, { 'processingState' => 'VALID' },
                               { 'internalBuildState' => 'IN_BETA_TESTING',
                                 'externalBuildState' => secret }, checks).join("\n")
raise 'private ASC content leaked' if report.include?('PRIVATE-GROUP') || report.include?('token-like-value')
raise 'lost iPhone evidence' unless report.include?('| iPhone + iPad | offered |')
raise 'lost unknown evidence' unless report.include?('| Mac (Apple silicon) | open |')
raise 'lost refusal evidence' unless report.include?('| Apple Vision Pro | not offered |')
raise 'lost HTTP error' unless report.include?('Explicit build groups: incomplete (HTTP 403)')
raise 'unknown external state promoted' unless report.include?('External testing: unknown')
raise 'lost build identity' unless report.include?('1.0 (10101)')
empty = AscPublicReport.lines(secret, secret, [], {}, nil, {}).join("\n")
raise 'unexpected value leaked' if empty.include?('PRIVATE-GROUP')
raise 'missing rows must stay unknown' unless empty.scan(/\| open \|/).length == 3
raise 'unknown build promoted' unless empty.include?('unknown (unknown)')
puts 'ASC public report: 10 assertions passed.'
