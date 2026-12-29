class Product < ApplicationRecord
  has_many :stock_levels, dependent: :restrict_with_error
  has_many :stores, through: :stock_levels

  validates :sku, presence: true, uniqueness: true
  validates :name, presence: true
  validates :unit, presence: true
end
