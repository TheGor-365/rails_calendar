source "https://rubygems.org"
git_source(:github) { |repo| "https://github.com/#{repo}.git" }

# RC-003: supported runtime and patched Rails security release (2026-11-04).
ruby "3.4.13"
gem "rails", "= 8.1.4.1"
# GHSA-58mf-c3jj-277p: minimum patched Rack 3.2 release reported by CI.
gem "rack", "~> 3.2.9"
gem "bcrypt", "~> 3.1.22"

gem "sprockets-rails"
gem "pg", "~> 1.5"
# Minimum patched 8.0-series release for GHSA-7q89-p6pc-544r and companion Puma advisories.
gem "puma", "~> 8.0", ">= 8.0.5"
gem "jsbundling-rails"
gem "turbo-rails"
gem "stimulus-rails"
gem "cssbundling-rails"
gem "jbuilder"
gem "tzinfo-data", platforms: %i[ mingw mswin x64_mingw jruby ]
gem "bootsnap", require: false
gem "simple_calendar", "~> 2.4"

group :development, :test do
  gem "debug", platforms: %i[ mri mingw x64_mingw ]
end

group :development do
  gem "web-console"
end

group :test do
  gem "capybara"
  gem "selenium-webdriver"
  # Removed the obsolete webdrivers gem. CI installs matching ChromeDriver.
end

gem "minitest-mock", "~> 5.27", group: :test
