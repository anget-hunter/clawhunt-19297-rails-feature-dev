class Store < ApplicationRecord
  has_many :stock_levels, dependent: :restrict_with_error
  has_many :products, through: :stock_levels

  validates :code, presence: true, uniqueness: true
  validates :name, presence: true
end
