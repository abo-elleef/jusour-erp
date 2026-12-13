require "rails_helper"

RSpec.describe ApplicationCable::Connection, type: :channel do
  let(:user) { instance_double(User) }

  before { allow(user).to receive(:is_a?).with(User).and_return(true) }

  it "connects a signed-in user" do
    warden = double(user: user)
    connect "/cable", env: { "warden" => warden }

    expect(connection.current_user).to eq(user)
  end

  it "rejects when there is no signed-in user" do
    expect { connect "/cable", env: { "warden" => double(user: nil) } }
      .to have_rejected_connection
  end

  it "rejects instead of raising when Devise throws :warden (deactivated user)" do
    warden = double
    allow(warden).to receive(:user) { throw :warden, scope: :user, message: :deactivated }

    expect { connect "/cable", env: { "warden" => warden } }
      .to have_rejected_connection
  end
end
