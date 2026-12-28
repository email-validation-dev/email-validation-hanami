# frozen_string_literal: true

require "email_validation_sdk"
require "dry/validation"
require "monitor"

require_relative "hanami/version"
require_relative "hanami/outcome"
require_relative "hanami/configuration"
require_relative "hanami/checker"

module EmailValidation
  # A validation rule for Hanami (2.2 and 3, in an action's contract; any dry-validation contract too) that checks an
  # email field with the email-validation.org API:
  #
  #   class Signup < MyApp::Action
  #     contract do
  #       params { required(:email).filled(:string) }
  #       rule(:email).validate(:deliverable_email)
  #     end
  #   end
  #
  # Refuses only a definite +invalid+ by default and fails open: no key, a timeout, a network error, a rate limit or
  # any error answer lets the address through. One request per address, never retried. The key goes only to our two
  # API hosts.
  module Hanami
    # The macro's name in dry-validation (Hanami's validation library).
    MACRO = :deliverable_email

    # reentrant: a configure block may call check or checker
    @mutex = Monitor.new
    @config = Configuration.new
    @checker = nil

    class << self
      # The settings (see Configuration).
      attr_reader :config

      #   EmailValidation::Hanami.configure do |config|
      #     config.region = "eu"
      #     config.logger = Hanami.app["logger"]
      #   end
      def configure
        @mutex.synchronize do
          yield @config
          @checker = nil # the next check builds its client from the new settings
        end
        self
      end

      # The shared Checker (one SDK client and one pause for the whole app).
      def checker
        @mutex.synchronize { @checker ||= Checker.new(@config) }
      end

      # Checks an address you already have and returns an Outcome (+stop_on:+, +fail_open:+, +messages:+ for this
      # check only). Never raises for what the API or the network does.
      def check(email, **options)
        checker.check(email, **options)
      end

      # Back to the defaults (tests).
      def reset!
        @mutex.synchronize do
          @config = Configuration.new
          @checker = nil
        end
        self
      end

      # The rule's options from the macro's arguments: +validate(:deliverable_email)+ takes none,
      # +validate(deliverable_email: { stop_on: %w[invalid disposable], fail_open: false, messages: { … } })+ a Hash.
      #
      # @api private
      def macro_options(args)
        return {} if args.nil? || args.empty?

        options = args.first
        unless args.size == 1 && options.is_a?(Hash)
          raise ArgumentError, "email-validation: deliverable_email takes one Hash of options " \
                               "(stop_on:, fail_open:, messages:)."
        end
        wrong = options.keys.map(&:to_sym) - %i[stop_on fail_open messages]
        raise ArgumentError, "email-validation: deliverable_email has no option #{wrong.first.inspect}." unless wrong.empty?

        options.transform_keys(&:to_sym)
      end
    end

    # rule(:email).validate(:deliverable_email), or with options (see macro_options). A rule whose field already
    # failed another rule sends nothing; so does a missing, empty or clearly malformed address (your schema answers
    # those). rule(:emails).each(:deliverable_email) checks every address of a list, one request each.
    unless Dry::Validation::Macros.container.key?(MACRO)
      Dry::Validation.register_macro(MACRO) do |macro:|
        options = EmailValidation::Hanami.macro_options(macro.args)
        # nothing is sent for a field that already failed: in this rule (a block or an earlier macro), in an earlier
        # rule, or, inside each(), the whole list (each() clears the rule's keys, so dry-validation does not skip it)
        segments = path.to_a
        parents = (1...segments.size).map { |n| segments.first(n) }
        next if rule_error? || rule_error?(path) || result.errors.any? { |error| parents.include?(error.path) }

        outcome = EmailValidation::Hanami.check(value, **options)
        key.failure(outcome.message) if outcome.stop
      end
    end
  end
end
