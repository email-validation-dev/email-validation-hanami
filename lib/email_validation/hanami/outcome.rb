# frozen_string_literal: true

module EmailValidation
  module Hanami
    # What one check found and decided. It never holds the address or the API key; +did_you_mean+ is an address the
    # API suggests: show it, never log it.
    #
    # - +stop+: whether the address is refused (the rule then fails the field with +message+).
    # - +checked+: whether our API answered with a result (+status+ is then one of our five statuses).
    # - +unchecked+: why no result decided it, nil when one did: +no_email+ (missing, empty or not text) and
    #   +malformed+ (not an address, never sent) are your own validation's to answer; the others (UNAVAILABLE) mean
    #   the check could not finish, and refuse only with +fail_open: false+ (verdict +unavailable+).
    # - +error_code+, +http_status+: our API's error code and HTTP status for +unchecked: "api_error"+.
    # - +verdict+ (+invalid+, +disposable+, +catch_all+, +unknown+ or +unavailable+), +code+ (+email_<verdict>+) and
    #   +message+ (the sentence for the person): set only when refused.
    Outcome = Data.define(
      :stop, :checked, :status, :reason, :disposable, :did_you_mean, :request_id, :unchecked, :error_code,
      :http_status, :verdict, :code, :message
    ) do
      # rubocop:disable Metrics/ParameterLists
      def initialize(stop: false, checked: false, status: nil, reason: nil, disposable: false, did_you_mean: nil,
                     request_id: nil, unchecked: nil, error_code: nil, http_status: nil, verdict: nil, code: nil,
                     message: nil)
        super
      end
      # rubocop:enable Metrics/ParameterLists

      # The same outcome, refused for +verdict+ with +message+.
      def refused(verdict, message)
        with(stop: true, verdict: verdict, code: "email_#{verdict}", message: message)
      end

      def stop?
        stop
      end

      def checked?
        checked
      end
    end

    # Why a check could not finish: with +fail_open: false+ these refuse the address (verdict +unavailable+).
    # +bad_region+: EV_REGION is neither us nor eu; +paused+: our API asked to wait after a 429 or 503; +redirect+: never followed; +api_error+: +error_code+ and
    # +http_status+ say which.
    UNAVAILABLE = %w[
      no_key bad_region paused timeout network_error redirect api_error unexpected_response unexpected_error
    ].freeze
  end
end
