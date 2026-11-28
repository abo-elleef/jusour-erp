# frozen_string_literal: true

require "rails_helper"

RSpec.describe Staff::Retirement do
  let(:company) { create(:company, business_type: "distribution") }
  before { Current.company = company }

  let(:owner) { create(:user, :owner, company: company, name: "Owner") }
  let(:rep_role) do
    Role.create!(company: company, name: "Sales rep", key: "rep",
                 permissions: %w[customers:manage leads:view leads:manage tickets:manage])
  end
  let(:rep) { create(:user, company: company, role: "custom", role_id: rep_role.id, name: "Old Rep") }
  let(:successor) { create(:user, company: company, role: "custom", role_id: rep_role.id, name: "New Rep") }
  let(:treasury) do
    Treasury.create!(name: "Wallet", treasury_type: "bank", balance_cents: 0, opening_balance_cents: 0, company: company)
  end
  let(:payment_method) { create(:sales_payment_method, company: company, treasury: treasury, name: "Vodafone Cash") }

  def retire(**opts)
    described_class.new(user: rep, successor: successor, by: owner, **opts).call
  end

  it "moves customers, open leads, active tickets and approvals, then deactivates" do
    customer = create(:customer, company: company, name: "Alpha Clinic", assigned_user: rep)
    open_lead = create(:lead, company: company, created_by: rep, assigned_user: rep, stage: "contacted")
    lost_lead = create(:lead, company: company, created_by: rep, assigned_user: rep, stage: "lost", lost_reason: "price", lost_at: Time.current)
    active_ticket = Ticket.create!(customer: customer, opened_by: rep, subject: "Broken", assigned_user: rep)
    closed_ticket = Ticket.create!(customer: customer, opened_by: rep, subject: "Old", assigned_user: rep)
    closed_ticket.update_columns(status: "closed")
    payment_method.approvers << rep
    category = TicketCategory.create!(company: company, name: "Returns", default_handler: rep)

    retirement = retire(retired_on: Date.current, note: "Moved abroad")

    expect(customer.reload.assigned_user).to eq(successor)
    expect(customer.customer_activities.last).to have_attributes(activity_type: "assignment_change", user_id: owner.id)
    expect(open_lead.reload.assigned_user).to eq(successor)
    expect(open_lead.lead_activities.last.activity_type).to eq("assignment_change")
    expect(lost_lead.reload.assigned_user).to eq(rep)
    expect(active_ticket.reload.assigned_user).to eq(successor)
    expect(active_ticket.comments.last.kind).to eq("assignment_change")
    expect(closed_ticket.reload.assigned_user).to eq(rep)
    expect(payment_method.reload.approvers).to contain_exactly(successor)
    expect(category.reload.default_handler).to eq(successor)

    expect(rep.reload).not_to be_active
    expect(rep.employment_end_on).to eq(Date.current)
    expect(rep).to be_retired
    expect(retirement).to have_attributes(successor: successor, retired_by: owner, note: "Moved abroad")
    expect(retirement.handed_over).to eq(
      "customers" => 1, "open_leads" => 1, "active_tickets" => 1, "payment_approvals" => 1, "ticket_categories" => 1
    )
  end

  it "sends the successor one notification, not one per ticket" do
    customer = create(:customer, company: company, assigned_user: rep)
    3.times { |i| Ticket.create!(customer: customer, opened_by: owner, subject: "T#{i}", assigned_user: rep) }

    expect { retire }.to change { Notification.where(recipient: successor).count }.by(1)
    note = Notification.where(recipient: successor).last
    expect(note.params["message_key"]).to eq("staff_handover_to_you")
    expect(note.params.dig("message_params", "handed_over")).to include("customers" => 1, "active_tickets" => 3)
  end

  it "drops the retiree's approval where the successor already approves that method" do
    payment_method.approvers << rep
    payment_method.approvers << successor

    retire

    expect(payment_method.reload.approvers).to contain_exactly(successor)
  end

  it "still moves a record that fails a newer validation" do
    lead = create(:lead, company: company, created_by: rep, assigned_user: rep)
    lead.update_columns(phone: "123")

    retire

    expect(lead.reload.assigned_user).to eq(successor)
  end

  it "changes nothing when a step fails" do
    customer = create(:customer, company: company, assigned_user: rep)
    allow_any_instance_of(Staff::Handovers::OpenLeads).to receive(:transfer!).and_raise(ActiveRecord::RecordInvalid)

    expect { retire }.to raise_error(ActiveRecord::RecordInvalid)
    expect(customer.reload.assigned_user).to eq(rep)
    expect(rep.reload).to be_active
    expect(StaffRetirement.count).to eq(0)
  end

  it "refuses a restaurant company" do
    company.update!(business_type: "restaurant")

    expect { retire }.to raise_error(described_class::Error)
    expect(rep.reload).to be_active
  end

  it "refuses an inactive successor or the person themselves" do
    successor.update!(active: false)
    expect { retire }.to raise_error(described_class::Error)
    expect { described_class.new(user: rep, successor: rep, by: owner).call }.to raise_error(described_class::Error)
  end

  it "reports pending handover only in distribution" do
    create(:customer, company: company, assigned_user: rep)
    expect(described_class.pending_handover?(rep)).to be(true)

    company.update!(business_type: "restaurant")
    expect(described_class.pending_handover?(rep.reload)).to be(false)
  end
end
