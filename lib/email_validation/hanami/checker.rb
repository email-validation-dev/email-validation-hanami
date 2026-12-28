# frozen_string_literal: true

module EmailValidation
  module Hanami
    # One check per address with POST /v1/validate through the Ruby SDK, and the decision. Safe to share between
    # threads (Puma): one SDK client, built on the first check, and one pause after a 429 or 503.
    #
    # One attempt, never a retry: the person is waiting, and a retried check may be charged twice. After a 429 or 503
    # (not +key_daily_cap+) no check is sent until its Retry-After (30 s without one, 300 s at most). Nothing is logged
    # but one warning line when a check cannot finish (why, our error code, the HTTP status and the request id): never
    # the address or the key.
    class Checker
      # Clearly not an address: nothing is sent (the API would answer invalid for free; the person waits less).
      ADDRESS_SHAPE = /\A[^@\s]+@[^@\s]+\z/
      MAX_ADDRESS_BYTES = 254
      # unknown answers that mean our side ran out of time or failed: they never refuse, even with unknown stopped
      NEVER_STOP_REASONS = %w[timeout internal_error].freeze
      # after a 429 or 503 without Retry-After no check is sent for this long; a longer Retry-After is cut to MAX
      DEFAULT_PAUSE_S = 30
      MAX_PAUSE_S = 300
      USER_AGENT = "email-validation-hanami/#{VERSION}".freeze

      def initialize(config)
        @config = config
        @mutex = Mutex.new
        @client = nil
        @client_for = nil
        @paused_until = 0.0
        @warned_no_key = false
        @warned_bad_region = false
      end

      # Checks one value (anything but an address is not sent) and decides. +stop_on+, +fail_open+ and +messages+
      # replace the configured ones for this check. Never raises for what the API or the network does; a wrong option
      # raises ArgumentError (a programming error).
      def check(value, stop_on: nil, fail_open: nil, messages: nil)
        settings = settings(stop_on, fail_open, messages)
        begin
          decide_value(value, settings)
        rescue StandardError
          unfinished("unexpected_error", settings)
        end
      end

      def inspect
        "#<#{self.class.name} endpoint=#{@config.endpoint.inspect}>"
      end
      alias to_s inspect

      private

      Settings = Struct.new(:stop_on, :fail_open, :messages)
      private_constant :Settings

      def settings(stop_on, fail_open, messages)
        unless fail_open.nil? || [true, false].include?(fail_open)
          raise ArgumentError, "email-validation: fail_open must be true or false."
        end

        Settings.new(
          stop_on.nil? ? @config.stop_on : Configuration.statuses(stop_on),
          fail_open.nil? ? @config.fail_open : fail_open,
          messages.nil? ? @config.messages : Configuration.messages(@config.messages, messages)
        )
      end

      def decide_value(value, settings)
        return skipped("no_email", settings) unless value.is_a?(String)
        # raw bytes that are not text in their encoding (a form post can send them) are not an address
        return skipped("malformed", settings) unless value.valid_encoding?

        email = value.strip
        return skipped("no_email", settings) if email.empty?
        return skipped("malformed", settings) if email.bytesize > MAX_ADDRESS_BYTES || !ADDRESS_SHAPE.match?(email)

        key = @config.api_key
        if key.nil?
          warn_no_key
          return skipped("no_key", settings)
        end
        if @config.endpoint.nil?
          warn_bad_region
          return skipped("bad_region", settings)
        end
        return skipped("paused", settings) if now < @mutex.synchronize { @paused_until }

        call(email, key, settings)
      end

      def call(email, key, settings)
        begin
          client = client_for(key)
        rescue ArgumentError
          # the SDK refuses a key with whitespace in it; its message never holds the key, and neither does ours
          return unfinished("no_key", settings)
        end
        begin
          result = client.validate(email, timeout: @config.timeout)
        rescue EmailValidation::ConnectionError => e
          return unfinished(e.code == "timeout" ? "timeout" : "network_error", settings)
        rescue EmailValidation::Error => e
          return api_error(failure_of(e, key), settings)
        end
        return unfinished("unexpected_response", settings) unless STATUSES.include?(result.status)

        decide(outcome_for(result, key), settings)
      end

      # What our API answered with is passed on only in our own shape (our error codes, request ids and reasons) and
      # never with 12 characters of the key in a row (a broken or hostile proxy in front of our API that quotes the
      # Authorization header back).
      Failure = Struct.new(:status, :code, :request_id, :retry_after)
      private_constant :Failure

      def failure_of(error, key)
        Failure.new(error.status, code_of(error.code, key), request_id_of(error.request_id, key), error.retry_after)
      end

      def shares_key?(text, key)
        return key != "" && text.include?(key) if key.length < 12

        (0..(key.length - 12)).any? { |i| text.include?(key[i, 12]) }
      end

      def code_of(value, key)
        value.is_a?(String) && /\A[a-z][a-z0-9_]{0,63}\z/.match?(value) && !shares_key?(value, key) ? value : nil
      end

      def request_id_of(value, key)
        value.is_a?(String) && /\Areq_[A-Za-z0-9]{1,60}\z/.match?(value) && !shares_key?(value, key) ? value : nil
      end

      def reason_of(value, key)
        value.is_a?(String) && /\A[a-z_]{1,64}\z/.match?(value) && !shares_key?(value, key) ? value : nil
      end

      def api_error(error, settings)
        pause(error.retry_after) if [429, 503].include?(error.status) && error.code != "key_daily_cap"
        why = if (300..399).cover?(error.status) then "redirect"
              elsif (200..299).cover?(error.status) then "unexpected_response"
              else "api_error"
              end
        unfinished(why, settings, error)
      end

      def outcome_for(result, key)
        suggestion = result.did_you_mean.is_a?(String) ? result.did_you_mean.strip : nil
        suggestion = nil unless suggestion && ADDRESS_SHAPE.match?(suggestion) && !shares_key?(suggestion, key)
        Outcome.new(
          checked: true, status: result.status, reason: reason_of(result.reason, key),
          disposable: result.disposable == true, did_you_mean: suggestion,
          request_id: request_id_of(result.request_id, key)
        )
      end

      def decide(outcome, settings)
        status = outcome.status
        return outcome if status == "unknown" && NEVER_STOP_REASONS.include?(outcome.reason)
        return stopped(outcome, status, settings) if status != "valid" && settings.stop_on.include?(status)
        # a valid (or other) answer flagged disposable is refused too while disposable is stopped
        return stopped(outcome, "disposable", settings) if outcome.disposable && settings.stop_on.include?("disposable")

        outcome
      end

      def stopped(outcome, verdict, settings)
        message = settings.messages.fetch(verdict)
        # only our own sentence gets the suggestion; yours is shown as you wrote it
        if verdict == "invalid" && outcome.did_you_mean && message == MESSAGES["invalid"]
          message = "#{message} Did you mean #{outcome.did_you_mean}?"
        end
        outcome.refused(verdict, message)
      end

      # Applies fail_open to an address that was not checked.
      def skipped(why, settings, error = nil)
        outcome = Outcome.new(
          unchecked: why, request_id: error&.request_id, error_code: error&.code, http_status: error&.status
        )
        return outcome if settings.fail_open || !UNAVAILABLE.include?(why)

        outcome.refused("unavailable", settings.messages.fetch("unavailable"))
      end

      def unfinished(why, settings, error = nil)
        warn(
          "email-validation: the address could not be checked (why=#{why} code=#{error&.code.inspect} " \
          "http_status=#{error&.status.inspect} request_id=#{error&.request_id.inspect}); it was " \
          "#{settings.fail_open ? "accepted (fail open)" : "refused (fail closed)"}."
        )
        skipped(why, settings, error)
      end

      def warn_no_key
        first = @mutex.synchronize do
          next false if @warned_no_key

          @warned_no_key = true
        end
        return unless first

        warn("email-validation: no API key is set (EV_API_KEY or config.api_key), so addresses are not checked.")
      end

      # Said once, on standard error when there is no logger.
      def warn_bad_region
        first = @mutex.synchronize do
          next false if @warned_bad_region

          @warned_bad_region = true
        end
        return unless first

        line = "email-validation: EV_REGION is neither us nor eu, so addresses are not checked."
        @config.logger ? warn(line) : Kernel.warn(line)
      end

      # A logger that raises (a log file it cannot write) never changes what happens to the address.
      def warn(line)
        @config.logger&.warn(line)
      rescue StandardError
        nil
      end

      def pause(retry_after)
        wait = retry_after.is_a?(Integer) ? retry_after.clamp(0, MAX_PAUSE_S) : DEFAULT_PAUSE_S
        until_at = now + wait
        @mutex.synchronize { @paused_until = [@paused_until, until_at].max }
      end

      def now
        clock = @config.clock
        clock ? Float(clock.call) : Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end

      def client_for(key)
        wanted = [key, @config.endpoint, @config.client_timeout, @config.transport]
        @mutex.synchronize do
          unless @client_for == wanted
            # a visitor is waiting: one attempt, never a retry; the SDK never follows a redirect. The wrapper makes
            # the SDK run each attempt under its TransportGuard (a short-lived thread), which also bounds it. A
            # replaced client is not closed: another thread may still be using it; its idle connections time out.
            @client = EmailValidation::Client.new(
              api_key: key, base_url: @config.endpoint, timeout: @config.client_timeout, max_retries: 0,
              transport: UserAgent.new(@config.transport || EmailValidation::NetHttpTransport.new)
            )
            @client_for = wanted
          end
          @client
        end
      end

      # Puts this integration's User-Agent on every request, and refuses (as a network failure) any URL off our two
      # hosts, so the key can never leave them whatever the SDK is given.
      class UserAgent
        def initialize(inner)
          @inner = inner
        end

        def call(request, &)
          url = request.url.to_s
          unless ORIGINS.values.any? { |origin| url.start_with?("#{origin}/") } ||
                 Configuration::LOOPBACK.match?(url[%r{\Ahttp://[^/]+}].to_s)
            raise EmailValidation::TransportError, "email-validation: refused a request off our API hosts."
          end

          headers = request.headers.merge("user-agent" => "#{USER_AGENT} #{request.headers["user-agent"]}".strip)
          @inner.call(
            EmailValidation::HttpRequest.new(
              method: request.method, url: request.url, headers: headers, body: request.body,
              timeout: request.timeout, transfer: request.transfer?
            ), &
          )
        end

        def close
          @inner.close if @inner.respond_to?(:close)
        end
      end
      private_constant :UserAgent
    end
  end
end
