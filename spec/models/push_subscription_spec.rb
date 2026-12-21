# frozen_string_literal: true

require "rails_helper"

RSpec.describe PushSubscription, type: :model do
  let(:company) { create(:company) }
  let(:owner) { create(:user, :owner, company: company) }

  before { Current.company = company }

  def register(user, endpoint: "https://fcm.googleapis.com/fcm/send/abc")
    described_class.register!(user: user, endpoint: endpoint, p256dh: "p-key", auth: "a-key",
                              locale: "ar", user_agent: "Phone")
  end

  describe "endpoint" do
    it "accepts the browser vendors' push services" do
      %w[
        https://fcm.googleapis.com/fcm/send/abc
        https://web.push.apple.com/QH1
        https://updates.push.services.mozilla.com/wpush/v2/x
        https://wns2-par02p.notify.windows.com/w/?token=x
      ].each do |endpoint|
        expect(register(owner, endpoint: endpoint)).to be_persisted
      end
    end

    it "refuses any other address, so the worker cannot be pointed elsewhere" do
      %w[
        http://fcm.googleapis.com/fcm/send/abc
        https://fcm.googleapis.com.evil.test/x
        https://evil.test/push.apple.com
        https://169.254.169.254/latest
        not-a-url
      ].each do |endpoint|
        expect { register(owner, endpoint: endpoint) }.to raise_error(ActiveRecord::RecordInvalid)
      end
    end
  end

  describe ".register!" do
    it "saves the device with its keys and language" do
      subscription = register(owner)
      expect(subscription).to have_attributes(user: owner, company: company, p256dh_key: "p-key",
                                              auth_key: "a-key", locale: "ar", user_agent: "Phone")
    end

    it "moves a device to whoever signs in on it next, even in another company" do
      register(owner)
      other_company = create(:company)
      other = create(:user, :owner, company: other_company)

      register(other)

      rows = described_class.unscoped_by_company.where(endpoint: "https://fcm.googleapis.com/fcm/send/abc")
      expect(rows.count).to eq(1)
      expect(rows.first).to have_attributes(user_id: other.id, company_id: other_company.id)
    end

    it "keeps only a known language" do
      subscription = described_class.register!(user: owner, endpoint: "https://fcm.googleapis.com/fcm/send/x",
                                               p256dh: "p", auth: "a", locale: "xx")
      expect(subscription.locale).to be_nil
    end
  end
end
