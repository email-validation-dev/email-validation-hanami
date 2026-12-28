# email-validation-hanami

A validation rule for [Hanami](https://hanamirb.org/) that checks the email field of an action's params with the
email-validation.org API, through the official Ruby SDK (`email-validation-sdk`). It is a dry-validation macro
(Hanami's validation library), so it works in a Hanami 2.2 or 3 action's `contract` and in any
`Dry::Validation::Contract`. Ruby 3.3 or later. Not yet tried in a real production app.

- Refuses only a definite `invalid` by default: the field fails with a sentence for the person. `stop_on` adds
  `disposable`, `catch_all` or `unknown`.
- Fails open: no key, a timeout, a network error, a rate limit or any error answer lets the address through (one
  warning line in your logger). `fail_open: false` fails the field with the "unavailable" sentence instead.
- One request per address: one attempt, never a retry (the person is waiting; a retried check may be charged twice).
  After a 429 or 503 (not `key_daily_cap`) no check is sent until its `Retry-After` (30 s without one, 300 s at most),
  for the whole process.
- The key goes only to our two hosts (`https://api.email-validation.org`, the EU one
  `https://api-eu.email-validation.org`); the SDK never follows a redirect. The address and the key are never logged.
- A missing, empty or clearly malformed address is never sent, nor is a field that already failed your schema or an
  earlier rule: your own validation answers those.

## Install

In your Gemfile:

```ruby
gem "email-validation-hanami"
```

and `bundle install` (Bundler installs dry-validation and the official Ruby SDK, `email-validation-sdk`, from
RubyGems). On Hanami 2.2 an action's contract also needs hanami-validations, which an
app made with `hanami new` already lists in its Gemfile (add it only if yours does not); Hanami 3 needs nothing more.
Set your API key in the environment as `EV_API_KEY` (never in code).

## Use

```ruby
# config/app.rb, at the top: Hanami does not require every gem of the Gemfile, so load the rule yourself
require "email_validation/hanami"
```

```ruby
# app/actions/signups/create.rb
module MyApp
  module Actions
    module Signups
      class Create < MyApp::Action
        contract do
          params do
            required(:email).filled(:string)
          end

          rule(:email).validate(:deliverable_email)
        end

        def handle(request, response)
          halt 422, request.params.errors.to_h.to_json unless request.params.valid?
          # request.params[:email] can receive email (or could not be checked: fail open)
        end
      end
    end
  end
end
```

The key comes from `EV_API_KEY` (on the server only). `request.params.errors[:email]` holds the sentence, such as
"This address cannot receive email. Please check it for typos." (Hanami's `error_messages` puts the field's name in
front of it.)

With options for one rule:

```ruby
rule(:email).validate(deliverable_email: { stop_on: %w[invalid disposable], fail_open: false })
rule(:invites).each(:deliverable_email) # every address of a list, one request each
```

Bound a list in the schema (`required(:invites).array(:string, max_size?: 5)`), so a long one is refused before any
check is sent; a list that failed an earlier rule sends nothing either.

Settings for the whole app, for example in `config/providers/email_validation.rb` or `config/app.rb`:

```ruby
EmailValidation::Hanami.configure do |config|
  config.region = "eu"                    # addresses validated in the EU, their results stored there (same key and credits)
  config.logger = Hanami.app["logger"]    # the one warning line when a check cannot finish
end
```

`EmailValidation::Hanami.check(email)` checks an address you already have and returns an `Outcome` (`stop?`,
`status`, `reason`, `did_you_mean`, `request_id`, `verdict`, `message`; never the address).

## Options

| Setting | Default | |
|---|---|---|
| `api_key` | `EV_API_KEY` | your API key, on the server only |
| `region` | `EV_REGION`, else `us` | `eu`: addresses validated in the EU, their results stored there (same key and credits); with any other `EV_REGION` than `us` and `eu`, a blank one too, nothing is checked |
| `stop_on` | `%w[invalid]` | statuses that refuse; `[]` refuses nothing; `valid` never refuses |
| `fail_open` | `true` | `false`: a check that cannot finish fails the field with the "unavailable" sentence |
| `timeout` | `5` | seconds our API may spend on the check (5 to 15) |
| `client_timeout` | `8.0` | seconds the request waits for the answer |
| `messages` | ours | your sentences by verdict: `invalid`, `disposable`, `catch_all`, `unknown`, `unavailable` |
| `logger` | none | anything with `warn(String)`, for the one warning line |
| `transport` | the SDK's Net::HTTP | an SDK transport (a proxy) |

`stop_on`, `fail_open` and `messages` can also be given to one rule. An `unknown` answer that means our side ran out
of time (`timeout`, `internal_error`) never refuses, even with `unknown` in `stop_on`. The sentences are those of our
other framework integrations; only our own `invalid` sentence gets the API's "Did you mean …?" suggestion.

## Licence

MIT (see `LICENSE`).

Copyright Email Validation LLC.
