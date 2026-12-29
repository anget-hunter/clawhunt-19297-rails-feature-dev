class CreateStores < ActiveRecord::Migration[7.2]
  def change
    create_table :stores do |t|
      t.string :code, null: false
      t.string :name, null: false

      t.timestamps
    end

    add_index :stores, :code, unique: true
  end
end
