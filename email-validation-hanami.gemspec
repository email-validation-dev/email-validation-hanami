# frozen_string_literal: true

require_relative "lib/email_validation/hanami/version"

Gem::Specification.new do |spec|
  spec.name = "email-validation-hanami"
  spec.version = EmailValidation::Hanami::VERSION
  spec.authors = ["email-validation.org"]
  spec.email = ["support@email-validation.org"]
  spec.summary = "Hanami validation rule for email-validation.org: refuses addresses that cannot receive email."
  spec.description = "rule(:email).validate(:deliverable_email) checks the address with the email-validation.org " \
                     "API in a Hanami action contract (or any dry-validation contract) and fails open when the API " \
                     "cannot answer."
  spec.homepage = "https://email-validation.org/integrations/hanami/"
  spec.required_ruby_version = ">= 3.3"
  spec.license = "MIT"

  spec.metadata = {
    "homepage_uri" => spec.homepage,
    "documentation_uri" => "https://email-validation.org/docs/guides/hanami/",
    "source_code_uri" => "https://github.com/email-validation-dev/email-validation-hanami",
    "rubygems_mfa_required" => "true"
  }

  spec.files = Dir["lib/**/*.rb"] + %w[README.md CHANGELOG.md LICENSE]
  spec.require_paths = ["lib"]

  spec.add_dependency "dry-validation", ">= 1.10", "< 2"
  spec.add_dependency "email-validation-sdk", "~> 1.2"
end
