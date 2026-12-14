# frozen_string_literal: true

require "rails_helper"

RSpec.describe Customers::FollowUpNotifier do
  let(:company) { create(:company, feature_overrides: { "ar_credit_sales" => true }) }
  let(:rep) { create(:user, company: company) }
  let(:other_rep) { create(:user, company: company) }

  before { Current.company = company }

  def customer(rep, on)
    @n = (@n || 1_000_000) + 1
    create(:customer, company: company, assigned_user: rep, email: nil, phone: "0102#{@n}", next_follow_up_at: on)
  end

  def reminders
    Notification.unscoped_by_company.where("params->>'message_key' = ?", described_class::MESSAGE_KEY)
  end

  it "sends one summary per rep with customers due today or overdue" do
    customer(rep, Date.current)
    customer(rep, Date.current - 2)
    customer(rep, Date.current + 1)
    customer(other_rep, Date.current + 3)

    expect(described_class.call(company)).to eq(1)
    note = reminders.sole
    expect(note.recipient_id).to eq(rep.id)
    expect(note.params["message_params"]).to eq("count" => 2, "overdue_count" => 1)
    expect(note.target_path).to start_with(Rails.application.routes.url_helpers.admin_customers_path)
    expect(note.target_path).to include("due_today=1").and include("due_overdue=1")
  end

  it "does not send twice on the same day" do
    customer(rep, Date.current)
    described_class.call(company)
    expect(described_class.call(company)).to eq(0)
  end

  it "skips inactive reps" do
    rep.update_columns(active: false)
    customer(rep, Date.current)
    expect(described_class.call(company)).to eq(0)
  end

  it "sends nothing for a restaurant" do
    restaurant = create(:company, business_type: "restaurant")
    expect(described_class.call(restaurant)).to eq(0)
  end

  it "reads as a sentence that mentions the overdue ones" do
    customer(rep, Date.current - 1)
    described_class.call(company)
    I18n.with_locale(:en) do
      expect(ApplicationController.helpers.notification_message(reminders.sole))
        .to eq("You have 1 customer to follow up with — it is overdue.")
    end
  end
end
