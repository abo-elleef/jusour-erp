# frozen_string_literal: true

module Admin
  # Menu > Cheapest item offers: "take 3 sandwiches, the cheapest is free" offers,
  # or a percentage off the cheapest.
  class CheapestFreeOffersController < BaseController
    before_action :set_offer, only: %i[edit update destroy]

    STATUS_FILTERS = %w[all running off].freeze

    def index
      authorize CheapestFreeOffer
      scope = policy_scope(CheapestFreeOffer)
      @status = STATUS_FILTERS.include?(params[:status]) ? params[:status] : "all"
      running = scope.active_at
      @counts = { "all" => scope.count, "running" => running.count }
      @counts["off"] = @counts["all"] - @counts["running"]
      @offers =
        case @status
        when "running" then running
        when "off" then scope.where.not(id: running.select(:id))
        else scope
        end.includes(:location).ordered
      @category_names = Category.ordered.pluck(:id, :name).to_h
      @excluded_items = MenuItem.where(id: @offers.flat_map(&:excluded_menu_item_ids)).pluck(:id, :name, :category_id)
                                .to_h { |id, name, category_id| [id, { name: name, category_id: category_id }] }
    end

    def new
      @offer = CheapestFreeOffer.new(active: true, set_size: 3, starts_at: Time.current.beginning_of_hour,
                                     ends_at: 7.days.from_now.end_of_day)
      authorize @offer
      load_form_data
    end

    def create
      @offer = CheapestFreeOffer.new(offer_params)
      authorize @offer
      if @offer.save
        redirect_to admin_cheapest_free_offers_path, notice: t("flash.cheapest_free_offer.created")
      else
        load_form_data
        render :new, status: :unprocessable_entity
      end
    end

    def edit
      authorize @offer
      load_form_data
    end

    def update
      authorize @offer
      if @offer.update(offer_params)
        redirect_to admin_cheapest_free_offers_path, notice: t("flash.cheapest_free_offer.updated")
      else
        load_form_data
        render :edit, status: :unprocessable_entity
      end
    end

    def destroy
      authorize @offer
      if @offer.destroy
        redirect_to admin_cheapest_free_offers_path, notice: t("flash.cheapest_free_offer.removed"), status: :see_other
      else
        redirect_to admin_cheapest_free_offers_path, alert: t("flash.cheapest_free_offer.used"), status: :see_other
      end
    end

    private

    def set_offer
      @offer = CheapestFreeOffer.find(params[:id])
    end

    def load_form_data
      @categories = Category.ordered
      @items_by_category = MenuItem.ordered.select(:id, :name, :category_id).group_by(&:category_id)
      @locations = Location.active.branches.ordered
    end

    def offer_params
      params.require(:cheapest_free_offer).permit(:name, :set_size, :discount_percent, :location_id, :starts_at, :ends_at, :active,
                                                  category_ids: [], excluded_menu_item_ids: [])
    end
  end
end
