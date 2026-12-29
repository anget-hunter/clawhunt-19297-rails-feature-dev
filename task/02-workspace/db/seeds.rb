# 虚构种子数据：4 家门店、6 种商品、24 条门店库存。
# 不含真实品牌、真实生产数据、凭证或个人信息。题面的一部分，不要改。

stores = [
  ["S001", "北岸一店"],
  ["S002", "河湾二店"],
  ["S003", "西陵三店"],
  ["S004", "南塘四店"]
].map { |code, name| Store.create!(code: code, name: name) }

products = [
  ["P001", "苏打气泡水 330ml", "瓶"],
  ["P002", "燕麦饼干 120g", "盒"],
  ["P003", "冷萃咖啡 250ml", "瓶"],
  ["P004", "竹纤维纸巾 3层", "包"],
  ["P005", "陶瓷马克杯 350ml", "只"],
  ["P006", "折叠雨伞", "把"]
].map { |sku, name, unit| Product.create!(sku: sku, name: name, unit: unit) }

quantities = {
  "S001" => [12, 40, 0, 25, 8, 15],
  "S002" => [30, 10, 18, 5, 0, 22],
  "S003" => [7, 0, 12, 30, 14, 9],
  "S004" => [20, 25, 6, 12, 3, 0]
}

stores.each do |store|
  products.each_with_index do |product, index|
    StockLevel.create!(store: store, product: product, quantity: quantities.fetch(store.code)[index])
  end
end
