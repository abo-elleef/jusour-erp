# frozen_string_literal: true

# Diagnoses "Integration ID does not exist" for a company's saved Paymob keys.
# Changes nothing in our database and prints no keys. With a TEST secret key it
# also opens (never pays) a 10 EGP test payment session per ID to see which
# IDs that secret key accepts.
#
#   rails runner script/paymob_check_integrations.rb bazzar [other_integration_id]
$stdout.sync = true
company = Company.find_by!(slug: ARGV.fetch(0))
extra_id = ARGV[1]

Current.set(company: company) do
  account = PaymentGatewayAccount.paymob or abort("No Paymob settings saved for #{company.slug}")
  kind = ->(key) { key.to_s[/\Aegy_[sp]k_(test|live)_/, 1] || "unknown" }
  spaces = %i[secret_key public_key api_key hmac_secret].select { |k| account[k].to_s.match?(/\s/) }
  puts "1. Our page: mode=#{account.mode} secret=#{kind[account.secret_key]} public=#{kind[account.public_key]} integration=#{account.card_integration_id.inspect} saved=#{account.updated_at}"
  puts "   Keys containing a space or line break: #{spaces.presence&.join(', ') || 'none'}"

  begin
    token = Paymob::Client.new(account).auth_token
    [{}, { is_live: false }, { is_plugin: true, is_next: "yes", page_size: 500 }].each do |query|
      response = HTTParty.get("#{Paymob::Client::BASE_URL}/api/ecommerce/integrations",
                              query: query, headers: { "Authorization" => "Bearer #{token}" }, timeout: 15)
      rows = response.parsed_response
      rows = rows["results"] if rows.is_a?(Hash)
      list = Array(rows).grep(Hash).map { |r| "#{r['id']}(#{r['is_live'] ? 'live' : 'test'})" }
      puts "2. API key list #{query}: HTTP #{response.code} #{list.join(' ')}"
    end
  rescue StandardError => e
    puts "2. API key list failed: #{e.class} #{e.message.first(200)}"
  end

  if kind[account.secret_key] == "test"
    [account.card_integration_id, extra_id].compact_blank.uniq.each do |id|
      body = { amount: 1000, currency: "EGP", payment_methods: [id.to_i],
               items: [{ name: "Check", amount: 1000, quantity: 1 }],
               billing_data: { first_name: "Test", last_name: "Check", email: "test@example.com", phone_number: "+201000000000" } }
      response = HTTParty.post("#{Paymob::Client::BASE_URL}/v1/intention/", body: body.to_json, timeout: 15,
                               headers: { "Content-Type" => "application/json", "Authorization" => "Token #{account.secret_key}" })
      detail = response.success? ? "ACCEPTED" : response.body.to_s.first(200)
      puts "3. Secret key with #{id}: HTTP #{response.code} #{detail}"
    end
  else
    puts "3. Skipped: the secret key isn't a test key."
  end
end
