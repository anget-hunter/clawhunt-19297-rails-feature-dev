class CreateProducts < ActiveRecord::Migration[7.2]
  def change
    create_table :products do |t|
      t.string :sku, null: false
      t.string :name, null: false
      t.string :unit, null: false

      t.timestamps
    end

    add_index :products, :sku, unique: true
  end
end
