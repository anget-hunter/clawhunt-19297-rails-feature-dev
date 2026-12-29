# frozen_string_literal: true
#
# 契约 1：/、/stocks、/stocks.json 在完整调拨流程前后都保持锚点、排序与字段。

require_relative "spec_helper"

RSpec.describe "既有功能回归（/、/stocks、/stocks.json）", :transactional do
  def expected_stock_rows(expected)
    expected.sort_by { |(store_id, product_id), _| [store_id, product_id] }.map do |(store_id, product_id), quantity|
      {
        "store_id" => store_id,
        "store_code" => fx.store_code.fetch(store_id),
        "product_id" => product_id,
        "product_sku" => fx.product_sku.fetch(product_id),
        "quantity" => quantity
      }
    end
  end

  def assert_stock_json(expected)
    rows = stock_rows(client)
    assert_equal(expected_stock_rows(expected), rows, "/stocks.json 的字段与排序（按 store_id、product_id 升序）")
    rows.each do |row|
      expect(row["quantity"]).to be_a(Integer), "/stocks.json 的 quantity 应是整数，实际 #{row["quantity"].inspect}"
    end
  end

  def assert_stock_page(expected)
    response = client.get("/stocks")
    assert_status(response, 200, "GET /stocks")
    doc = html_doc(response)
    table = testid_node!(doc, "stock-levels", "/stocks")
    expect(table.name).to eq("table"), "stock-levels 应是 <table>，实际 <#{table.name}>"
    rows = testid_nodes(doc, "stock-level-row")
    assert_equal(expected.size, rows.size, "/stocks 的行数")

    tuples = rows.map do |tr|
      expect(tr.name).to eq("tr"), "stock-level-row 应是 <tr>，实际 <#{tr.name}>"
      cells = testid_nodes(tr, "stock-quantity")
      expect(cells).not_to be_empty, "/stocks 的库存行缺少 [data-testid=\"stock-quantity\"]"
      cells.each { |cell| expect(cell.name).to eq("td"), "stock-quantity 应是 <td>，实际 <#{cell.name}>" }
      text = testid_text(tr, "stock-quantity", "/stocks 的库存行")
      expect(text).to match(/\A\d+\z/), "数量文本应是十进制整数（不带千分位、不带单位），实际 #{text.inspect}"
      [tr["data-store-id"].to_s, tr["data-store-code"].to_s, tr["data-product-id"].to_s, tr["data-product-sku"].to_s, text]
    end

    expected_tuples = expected_stock_rows(expected).map { |row| row.values.map(&:to_s) }
    assert_equal(expected_tuples, tuples, "/stocks 的行应按 store_id、product_id 升序，且属性与数量文本正确")
  end

  it "GET / 返回 302 并重定向到 /stocks" do
    fx
    response = client.get("/")
    assert_not_5xx(response, "GET /")
    assert_status(response, 302, "GET /")
    assert_equal("/stocks", Verifier.location_path(response), "GET / 的 Location")
    followed = client.follow_redirect!
    assert_status(followed, 200, "跟随 / 的重定向")
    testid_node!(html_doc(followed), "stock-levels", "/stocks")
  end

  it "完整流程前：/stocks 的锚点、排序与数量文本" do
    assert_stock_page(fx.stock)
  end

  it "完整流程前：/stocks.json 的字段与排序" do
    assert_stock_json(fx.stock)
  end

  it "完整流程后：/stocks 与 /stocks.json 反映新的数量（含新建的库存行），锚点与排序不变" do
    # alpha 的 p1 10→7（出库 3）、beta 的 p1 4→7（收货 3）；alpha 的 p4 100→93、gamma 新建 p4 = 7。
    order_in_state("received", from: alpha, to: beta, lines: [line(p1, 3)])
    order_in_state("received", from: alpha, to: gamma, lines: [line(p4, 7)])
    expected = fx.stock.merge([alpha, p1] => 7, [beta, p1] => 7, [alpha, p4] => 93, [gamma, p4] => 7)

    assert_stock_json(expected)
    assert_stock_page(expected)
    assert_equal(expected, stock_quantities(client), "调拨后的库存")
  end

  it "取消与失败的出库不改变 /stocks 与 /stocks.json" do
    order_in_state("cancelled", from: alpha, to: beta, lines: [line(p1, 2)])
    short = order_in_state("submitted", from: alpha, to: beta, lines: [line(p1, 99)])
    assert_status(ship_transfer(client, short), 422, "库存不足的出库")

    assert_stock_json(fx.stock)
    assert_stock_page(fx.stock)
  end
end
