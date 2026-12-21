source "https://rubygems.org"

ruby "3.4.9"

gem "rails", "~> 7.1.5"
gem "sprockets-rails"
gem "pg", "~> 1.1"
gem "puma", ">= 5.0"
gem "importmap-rails"
gem "turbo-rails"
gem "stimulus-rails"
gem "tailwindcss-rails"
gem "jbuilder"
gem "redis"
gem "bootsnap", require: false
gem "image_processing", "~> 1.2"

# Auth & Authorization
gem "devise"
gem "pundit"
gem "audited"
gem "diff-lcs", require: false # word-level changes in an activity's edit history

# Error Tracking
gem 'rollbar'

# APM 
gem 'scout_apm'

# Money & State
gem "money-rails"
gem "aasm"

# Payments
gem "stripe"

# Background Jobs
gem "sidekiq"

# Phone and desktop push notifications (Web Push, VAPID)
gem "web-push"
# web-push pulls in openssl; keep the version Ruby ships so nothing compiles.
gem "openssl", "~> 3.3"

# File Upload
gem "cloudinary"
gem "google-cloud-storage", require: false

# Email & SMS
gem "sendgrid-ruby"
gem "twilio-ruby"

# Forms & UI
gem "simple_form"
gem "cocoon"

# i18n
gem "rails-i18n", "~> 7.0"

# Utilities
gem "pagy"
gem "ransack"
gem "chartkick"
gem "groupdate"
gem "csv"
gem "matrix"
gem "prawn"
gem "prawn-table"
gem "httparty"
gem "oauth2"
gem "dotenv-rails", groups: [:development, :test]

gem "tzinfo-data", platforms: %i[windows jruby]

group :development, :test do
  gem "debug", platforms: %i[mri windows]
  gem "rspec-rails"
  gem "factory_bot_rails"
  gem "faker"
  gem "shoulda-matchers"
end

# QR codes on printed receipts (Printing::Escpos::QrRaster), pure Ruby.
gem "rqrcode_core", "~> 2.1"

group :development do
  gem "web-console"
end
