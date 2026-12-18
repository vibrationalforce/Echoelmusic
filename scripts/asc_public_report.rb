# frozen_string_literal: true

# Safe, deliberately lossy projection of TestFlight evidence for public CI logs.
# Group names, IDs, response messages, and tester identities must never reach this table.
module AscPublicReport
  DEVICES = ['iPhone + iPad', 'Mac (Apple silicon)', 'Apple Vision Pro'].freeze
  VERDICTS = { yes: 'offered', no: 'not offered', open: 'open' }.freeze
  PROCESSING = %w[PROCESSING VALID INVALID FAILED].freeze
  TESTING = %w[PROCESSING PROCESSING_EXCEPTION MISSING_EXPORT_COMPLIANCE EXPIRED
               IN_EXPORT_COMPLIANCE_REVIEW READY_FOR_BETA_SUBMISSION WAITING_FOR_BETA_REVIEW
               IN_BETA_REVIEW BETA_REJECTED NOT_APPLICABLE READY_FOR_BETA_TESTING
               BETA_APPROVED IN_BETA_TESTING].freeze
  CHECKS = { detail: 'Beta detail', linked: 'Explicit build groups', app: 'App-wide groups' }.freeze

  def self.state(value, allowed)
    allowed.include?(value) ? value : 'unknown'
  end

  def self.lines(build, version, rows, build_attrs, detail_attrs, checks)
    safe_build = build.to_s.match?(/\A[0-9]{1,12}\z/) ? build : 'unknown'
    safe_version = version.to_s.match?(/\A[0-9]{1,6}(?:\.[0-9]{1,6}){0,2}\z/) ? version : 'unknown'
    by_device = rows.to_h { |device, verdict, *_| [device, verdict] }
    result = ["## TestFlight #{safe_version} (#{safe_build}): group availability", '',
              '| Device | Offered through a group |', '|---|---|']
    DEVICES.each do |device|
      result << "| #{device} | #{VERDICTS.fetch(by_device[device], 'open')} |"
    end
    result += ['', "- Apple processing: #{state(build_attrs['processingState'], PROCESSING)}",
               "- Internal testing: #{state(detail_attrs&.dig('internalBuildState'), TESTING)}",
               "- External testing: #{state(detail_attrs&.dig('externalBuildState'), TESTING)}"]
    CHECKS.each do |key, label|
      complete, http = checks.fetch(key, [false, nil])
      code = http.is_a?(Integer) && (100..599).cover?(http) ? " (HTTP #{http})" : ''
      result << "- #{label}: #{complete == true ? 'complete' : 'incomplete'}#{code}"
    end
    result << '- Group-level evidence only; individual tester access and installation are not confirmed.'
    result
  end
end
