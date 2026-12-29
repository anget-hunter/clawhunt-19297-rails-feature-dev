class CreateStockLevels < ActiveRecord::Migration[7.2]
  def change
    create_table :stock_levels do |t|
      t.references :store, null: false, foreign_key: true
      t.references :product, null: false, foreign_key: true
      t.integer :quantity, null: false, default: 0

      t.timestamps
    end

    add_index :stock_levels, [:store_id, :product_id], unique: true
    add_check_constraint :stock_levels, "quantity >= 0", name: "stock_levels_quantity_non_negative"
  end
end
