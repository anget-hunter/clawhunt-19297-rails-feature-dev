class StocksController < ApplicationController
  def index
    @stock_levels = StockLevel.includes(:store, :product).order(:store_id, :product_id)

    respond_to do |format|
      format.html
      format.json do
        render json: {
          stock_levels: @stock_levels.map { |level|
            {
              store_id: level.store_id,
              store_code: level.store.code,
              product_id: level.product_id,
              product_sku: level.product.sku,
              quantity: level.quantity
            }
          }
        }
      end
    end
  end
end
