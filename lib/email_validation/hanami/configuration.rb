# frozen_string_literal: true

module EmailValidation
  module Hanami
    # Our API's two hosts: +eu+ has addresses validated in the EU and their results stored there (the same keys and credits).
    ORIGINS = {
      "us" => "https://api.email-validation.org",
      "eu" => "https://api-eu.email-validation.org"
    }.freeze

    # Our five public statuses.
    STATUSES = %w[valid invalid catch_all unknown disposable].freeze

    # The statuses an address can be refused for. +valid+ always passes.
    STOPPABLE = %w[invalid disposable catch_all unknown].freeze

    # Refused unless you choose otherwise: only a mailbox that cannot receive mail.
    DEFAULT_STOP_ON = %w[invalid].freeze

    # The sentence for the person, by verdict (the same words as our other framework integrations).
    MESSAGES = {
      "invalid" => "This address cannot receive email. Please check it for typos.",
      "disposable" => "Please use a permanent email address, not a disposable one.",
      "catch_all" => "We could not confirm that this address can receive email. Please use another address.",
      "unknown" => "We could not confirm that this address can receive email. Please try again or use another address.",
      "unavailable" => "We could not check this address right now. Please try again in a moment."
    }.freeze

    # The settings, checked as they are set (a wrong one raises ArgumentError: a programming error). The key and the
    # region come from EV_API_KEY and EV_REGION unless set.
    class Configuration
      # plain http to this machine only, for a local stand-in of our API
      LOOPBACK = %r{\Ahttp://(?:localhost|127\.0\.0\.1|\[::1\])(?::[0-9]{1,5})?/?\z}

      attr_reader :region, :base_url, :stop_on, :fail_open, :timeout, :client_timeout, :messages, :logger,
                  :transport, :clock

      def initialize
        @api_key = nil
        @region = nil
        @base_url = nil
        @stop_on = DEFAULT_STOP_ON
        @fail_open = true
        @timeout = 5
        @client_timeout = 8.0
        @messages = MESSAGES
        @logger = nil
        @transport = nil
        @clock = nil
      end

      # Your API key, on the server only (default: ENV["EV_API_KEY"]). Never shown by #inspect.
      def api_key=(key)
        @api_key = key.nil? ? nil : String(key)
      end

      # The key in use: the one set, else EV_API_KEY; nil when neither holds one.
      def api_key
        key = (@api_key || ENV.fetch("EV_API_KEY", nil)).to_s.strip
        key.empty? ? nil : key
      end

      # The region a setting names. Not set is "us"; "us" and "eu" count in any case, with spaces around. nil for any
      # other value, a blank one too: then nothing is checked.
      def self.ev_region(value)
        return "us" if value.nil?

        name = value.is_a?(String) ? value.scrub.strip.downcase : ""
        %w[us eu].include?(name) ? name : nil
      end

      # "us" (the default) or "eu": addresses validated in the EU, their results stored there, with the same key and credits. Default:
      # EV_REGION; nothing is checked while that is neither us nor eu, or blank.
      def region=(value)
        name = value.nil? ? nil : self.class.ev_region(value.is_a?(Symbol) ? value.to_s : value)
        raise ArgumentError, "email-validation: region must be \"us\" or \"eu\"." if name.nil? && !value.nil?

        @region = name
      end

      # For a local stand-in only: plain http to this machine, or one of our two hosts. The key never goes anywhere
      # else.
      def base_url=(value)
        unless value.nil? || LOOPBACK.match?(value.to_s) || ORIGINS.value?(value.to_s.sub(%r{/+\z}, ""))
          raise ArgumentError, "email-validation: base_url must be one of our two API hosts, or plain http to localhost."
        end

        @base_url = value&.to_s&.sub(%r{/+\z}, "")
      end

      # The URL the checks go to; nil when EV_REGION is neither us nor eu (then nothing is checked).
      def endpoint
        return @base_url if @base_url

        ORIGINS[@region || self.class.ev_region(ENV["EV_REGION"])]
      end

      # The statuses that refuse an address (default invalid only; [] refuses nothing).
      def stop_on=(list)
        @stop_on = self.class.statuses(list)
      end

      # true (the default): a check that cannot finish lets the address through with one warning line; false refuses
      # it with the "unavailable" message.
      def fail_open=(value)
        raise ArgumentError, "email-validation: fail_open must be true or false." unless [true, false].include?(value)

        @fail_open = value
      end

      # Seconds our API may spend on the check: a whole number from 5 to 15.
      def timeout=(value)
        unless value.is_a?(Integer) && value.between?(5, 15)
          raise ArgumentError, "email-validation: timeout must be a whole number of seconds from 5 to 15."
        end

        @timeout = value
      end

      # Seconds this app waits for the whole answer (keep it a few above +timeout+).
      def client_timeout=(value)
        unless value.is_a?(Numeric) && value.to_f.finite? && value.positive?
          raise ArgumentError, "email-validation: client_timeout must be a positive number of seconds."
        end

        @client_timeout = value.to_f
      end

      # Your own sentences by verdict (invalid, disposable, catch_all, unknown, unavailable); the others stay ours.
      def messages=(overrides)
        @messages = self.class.messages(MESSAGES, overrides)
      end

      # Gets the one warning line when a check cannot finish (anything with +warn(String)+: Hanami's
      # +Hanami.app["logger"]+, a Logger). Never the address or the key.
      def logger=(value)
        raise ArgumentError, "email-validation: logger must respond to warn." unless value.nil? || value.respond_to?(:warn)

        @logger = value
      end

      # Replaces the SDK's HTTP transport (a proxy, or a test's stub).
      def transport=(value)
        raise ArgumentError, "email-validation: transport must respond to call." unless value.nil? || value.respond_to?(:call)

        @transport = value
      end

      # The current time in seconds, for the pause after a 429 or 503 (tests). Default: the monotonic clock.
      def clock=(value)
        raise ArgumentError, "email-validation: clock must respond to call." unless value.nil? || value.respond_to?(:call)

        @clock = value
      end

      def inspect
        "#<#{self.class.name} api_key=#{api_key.nil? ? "nil" : "[hidden]"} endpoint=#{endpoint.inspect} " \
          "stop_on=#{stop_on.inspect} fail_open=#{fail_open} timeout=#{timeout} client_timeout=#{client_timeout}>"
      end
      alias to_s inspect

      def pretty_print(pp)
        pp.text(inspect)
      end

      # @api private
      def self.statuses(list)
        picked = Array(list).map(&:to_s).uniq
        wrong = picked - STOPPABLE
        unless wrong.empty?
          raise ArgumentError, "email-validation: stop_on takes only #{STOPPABLE.join(", ")}; got #{wrong.inspect}."
        end

        picked.freeze
      end

      # @api private
      def self.messages(base, overrides)
        raise ArgumentError, "email-validation: messages must be a Hash of verdict => sentence." unless overrides.is_a?(Hash)

        merged = base.dup
        overrides.each do |verdict, text|
          name = verdict.to_s
          unless MESSAGES.key?(name)
            raise ArgumentError, "email-validation: messages takes only #{MESSAGES.keys.join(", ")}; got #{verdict.inspect}."
          end
          unless text.is_a?(String) && !text.strip.empty? && text.valid_encoding?
            raise ArgumentError, "email-validation: messages[#{name}] must be a non-empty string."
          end

          merged[name] = text
        end
        merged.freeze
      end
    end
  end
end
