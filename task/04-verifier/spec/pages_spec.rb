# frozen_string_literal: true
#
# 契约 2.8：新建页、列表页、详情页的锚点，动作表单的出现条件，以及页面之间的联动。

require_relative "spec_helper"

RSpec.describe "页面锚点与页面联动", :transactional do
  # 表单里 stock_transfer[lines_attributes][<i>][<field>] 的下标集合。
  def line_field_indices(form, field)
    form.css("input, select, textarea").map { |node| node["name"] }.compact.filter_map do |name|
      match = /\Astock_transfer\[lines_attributes\]\[(\d+)\]\[#{field}\]\z/.match(name)
      match && match[1].to_i
    end.sort
  end

  def form_field_names(form)
    form.css("input, select, textarea").map { |node| node["name"] }.compact
  end

  # 列表页与详情页对同一张单显示的状态（data-status 与状态文本）都等于 expected。
  def assert_status_consistent(id, expected)
    list_row = transfer_row_for(client, id)
    detail_doc = transfer_detail(client, id)

    assert_equal(expected, list_row["data-status"].to_s, "列表页单 #{id} 的 data-status")
    assert_equal(expected, testid_text(list_row, "transfer-status", "单 #{id} 的列表行"), "列表页单 #{id} 的状态文本")
    assert_equal(expected, testid_attr(detail_doc, "transfer-detail", "data-status", "详情页"), "详情页单 #{id} 的 data-status")
    assert_equal(expected, testid_text(detail_doc, "transfer-status", "详情页"), "详情页单 #{id} 的状态文本")
    assert_equal(id.to_s, list_row["data-transfer-id"].to_s, "列表页单号")
    assert_equal(id.to_s, testid_attr(detail_doc, "transfer-detail", "data-transfer-id", "详情页"), "详情页单号")
  end

  describe "新建页 /stock_transfers/new" do
    it "含 transfer-new-form，字段名同契约 2.3，明细行下标从 0 开始且连续" do
      fx
      response = client.get("/stock_transfers/new")
      assert_status(response, 200, "GET /stock_transfers/new")
      form = testid_node!(html_doc(response), "transfer-new-form", "新建页")
      expect(form.name).to eq("form"), "transfer-new-form 应是 <form>，实际 <#{form.name}>"
      assert_equal("post", form["method"].to_s.downcase, "新建表单应以 POST 提交")
      assert_equal("/stock_transfers", Verifier.href_path(form["action"]), "新建表单应提交到 POST /stock_transfers")

      names = form_field_names(form)
      %w[stock_transfer[from_store_id] stock_transfer[to_store_id]].each do |name|
        expect(names).to include(name), "新建表单缺少字段 #{name}，实际字段：#{names.inspect}"
      end
      product_indices = line_field_indices(form, "product_id")
      quantity_indices = line_field_indices(form, "quantity")
      assert_equal(product_indices, quantity_indices, "每个明细行应同时有 product_id 与 quantity 字段")
      expect(product_indices).not_to be_empty, "新建表单至少应有一行明细字段，实际字段：#{names.inspect}"
      assert_equal((0...product_indices.size).to_a, product_indices, "明细行下标应从 0 开始且连续")
    end

    it "新建页表单 → POST 创建 → 跟随重定向到详情页" do
      fx
      response = client.get("/stock_transfers/new")
      assert_status(response, 200, "GET /stock_transfers/new")
      form = testid_node!(html_doc(response), "transfer-new-form", "新建页")
      action = Verifier.href_path(form["action"])
      index = line_field_indices(form, "product_id").first
      params = {
        "stock_transfer[from_store_id]" => alpha.to_s,
        "stock_transfer[to_store_id]" => beta.to_s,
        "stock_transfer[lines_attributes][#{index}][product_id]" => p1.to_s,
        "stock_transfer[lines_attributes][#{index}][quantity]" => "2"
      }

      created = client.post(action, params)
      assert_not_5xx(created, "按新建页表单 POST #{action}")
      assert_status(created, 302, "按新建页表单 POST #{action}")
      id = transfer_id_from_location(created, "按新建页表单创建")
      assert_equal("/stock_transfers/#{id}", Verifier.location_path(created), "Location 应指向详情页")

      followed = client.follow_redirect!
      assert_status(followed, 200, "跟随创建后的重定向")
      followed_doc = html_doc(followed)
      assert_equal(id.to_s, testid_attr(followed_doc, "transfer-detail", "data-transfer-id", "详情页"), "重定向后应到达该单的详情页")
      assert_equal("draft", testid_attr(followed_doc, "transfer-detail", "data-status", "详情页"), "新建的单据状态应为 draft")
      lines = testid_nodes(followed_doc, "transfer-line")
      assert_equal([[p1.to_s, "2"]], lines.map { |tr| [tr["data-product-id"].to_s, tr["data-quantity"].to_s] },
                   "详情页的明细行")
    end
  end

  describe "列表页 /stock_transfers" do
    it "transfer-list 表；每张单一行 transfer-row，行内含 transfer-link、transfer-status、transfer-from-store、transfer-to-store" do
      a = order_in_state("draft", from: alpha, to: beta, lines: [line(p1, 2)])
      b = order_in_state("submitted", from: beta, to: gamma, lines: [line(p2, 1)])
      c = order_in_state("cancelled", from: gamma, to: alpha, lines: [line(p3, 1)])

      doc = transfer_list_doc(client)
      table = testid_node!(doc, "transfer-list", "列表页")
      expect(table.name).to eq("table"), "transfer-list 应是 <table>，实际 <#{table.name}>"
      rows = testid_nodes(doc, "transfer-row")
      assert_equal(3, rows.size, "列表页行数")
      rows.each { |tr| expect(tr.name).to eq("tr"), "transfer-row 应是 <tr>，实际 <#{tr.name}>" }
      assert_equal([a, b, c].sort.map(&:to_s), rows.map { |tr| tr["data-transfer-id"].to_s }, "行按 data-transfer-id 升序")

      { a => ["draft", alpha, beta], b => ["submitted", beta, gamma], c => ["cancelled", gamma, alpha] }.each do |id, (status, from, to)|
        row = rows.find { |tr| tr["data-transfer-id"].to_s == id.to_s }
        expect(row).not_to be_nil, "列表页应有单 #{id} 的行"
        assert_equal(status, row["data-status"].to_s, "单 #{id} 的 data-status")

        testid_nodes(row, "transfer-link").each do |link|
          expect(link.name).to eq("a"), "transfer-link 应是 <a>，实际 <#{link.name}>"
        end
        assert_equal("/stock_transfers/#{id}", testid_href(row, "transfer-link", "单 #{id} 的列表行"), "单 #{id} 的 transfer-link href")

        assert_equal(status, testid_text(row, "transfer-status", "单 #{id} 的列表行"), "单 #{id} 的状态文本")

        assert_equal(from.to_s, testid_attr(row, "transfer-from-store", "data-store-id", "单 #{id} 的列表行"), "单 #{id} 的源门店 data-store-id")
        assert_equal(fx.store_name.fetch(from), testid_text(row, "transfer-from-store", "单 #{id} 的列表行"), "单 #{id} 的源门店名")

        assert_equal(to.to_s, testid_attr(row, "transfer-to-store", "data-store-id", "单 #{id} 的列表行"), "单 #{id} 的目标门店 data-store-id")
        assert_equal(fx.store_name.fetch(to), testid_text(row, "transfer-to-store", "单 #{id} 的列表行"), "单 #{id} 的目标门店名")
      end
    end

    it "没有单据时没有 transfer-row" do
      fx
      doc = transfer_list_doc(client)
      testid_node!(doc, "transfer-list", "列表页")
      assert_equal(0, testid_nodes(doc, "transfer-row").size, "没有单据时不应有 transfer-row")
    end
  end

  describe "详情页 /stock_transfers/:id" do
    it "transfer-detail 容器带 data-transfer-id 与 data-status；状态、门店、列表链接、明细行齐全" do
      id = order_in_state("submitted", from: alpha, to: beta, lines: [line(p1, 2), line(p3, 1)])
      doc = transfer_detail(client, id)

      assert_equal(id.to_s, testid_attr(doc, "transfer-detail", "data-transfer-id", "详情页"), "transfer-detail 的 data-transfer-id")
      assert_equal("submitted", testid_attr(doc, "transfer-detail", "data-status", "详情页"), "transfer-detail 的 data-status")
      assert_equal("submitted", testid_text(doc, "transfer-status", "详情页"), "状态文本")

      assert_equal(alpha.to_s, testid_attr(doc, "transfer-from-store", "data-store-id", "详情页"), "源门店 data-store-id")
      assert_equal(fx.store_name.fetch(alpha), testid_text(doc, "transfer-from-store", "详情页"), "源门店名")
      assert_equal(beta.to_s, testid_attr(doc, "transfer-to-store", "data-store-id", "详情页"), "目标门店 data-store-id")
      assert_equal(fx.store_name.fetch(beta), testid_text(doc, "transfer-to-store", "详情页"), "目标门店名")

      testid_nodes(doc, "transfer-list-link").each do |list_link|
        expect(list_link.name).to eq("a"), "transfer-list-link 应是 <a>，实际 <#{list_link.name}>"
      end
      assert_equal("/stock_transfers", testid_href(doc, "transfer-list-link", "详情页"), "transfer-list-link 的 href")

      lines = testid_nodes(doc, "transfer-line")
      assert_equal(2, lines.size, "明细行数")
      lines.each { |tr| expect(tr.name).to eq("tr"), "transfer-line 应是 <tr>，实际 <#{tr.name}>" }
      assert_equal([[p1.to_s, "2"], [p3.to_s, "1"]].sort,
                   lines.map { |tr| [tr["data-product-id"].to_s, tr["data-quantity"].to_s] }.sort,
                   "明细行的 data-product-id 与 data-quantity")
    end
  end

  describe "列表页与详情页联动" do
    it "列表页的行链接跳到详情页，详情页的列表链接跳回列表页" do
      id = order_in_state("submitted", from: alpha, to: beta, lines: [line(p1, 2)])

      row = transfer_row_for(client, id)
      href = testid_href(row, "transfer-link", "列表行")
      detail_response = client.get(href)
      assert_status(detail_response, 200, "跟随列表行链接 GET #{href}")
      detail_doc = html_doc(detail_response)
      detail_status = testid_attr(detail_doc, "transfer-detail", "data-status", "详情页")
      assert_equal(id.to_s, testid_attr(detail_doc, "transfer-detail", "data-transfer-id", "详情页"), "列表行链接应到达该单详情页")
      assert_equal(row["data-status"].to_s, detail_status, "列表页与详情页的状态一致")

      back_href = testid_href(detail_doc, "transfer-list-link", "详情页")
      list_response = client.get(back_href)
      assert_status(list_response, 200, "跟随详情页的列表链接 GET #{back_href}")
      back_row = testid_nodes(html_doc(list_response), "transfer-row").find { |tr| tr["data-transfer-id"].to_s == id.to_s }
      expect(back_row).not_to be_nil, "跳回列表页后应仍能看到该单的行"
      assert_equal(detail_status, back_row["data-status"].to_s, "详情页与列表页的状态一致")
    end

    it "每个动作之后两页显示的状态一致" do
      id, = create_draft(client, from: alpha, to: beta, lines: [line(p1, 2)])
      assert_status_consistent(id, "draft")

      assert_redirect_to_transfer(submit_transfer(client, id, unique_key), id, "提交")
      assert_status_consistent(id, "submitted")

      assert_redirect_to_transfer(ship_transfer(client, id), id, "出库")
      assert_status_consistent(id, "shipped")

      assert_redirect_to_transfer(receive_transfer(client, id), id, "收货")
      assert_status_consistent(id, "received")

      other, = create_draft(client, from: beta, to: gamma, lines: [line(p2, 1)])
      assert_redirect_to_transfer(cancel_transfer(client, other), other, "取消")
      assert_status_consistent(other, "cancelled")
    end
  end

  describe "动作表单只在允许时出现" do
    {
      "draft" => %w[transfer-submit-form transfer-cancel-form],
      "submitted" => %w[transfer-ship-form transfer-cancel-form],
      "shipped" => %w[transfer-receive-form],
      "received" => [],
      "cancelled" => []
    }.each do |state, expected_forms|
      expected_text = expected_forms.empty? ? "不出现任何动作表单" : "只出现 #{expected_forms.join('、')}"

      it "#{state} 状态：#{expected_text}" do
        id = order_in_state(state, from: alpha, to: beta, lines: [line(p1, 2)])
        doc = transfer_detail(client, id)
        present = Verifier::ACTION_FORMS.select { |testid| testid_nodes(doc, testid).any? }
        assert_equal(expected_forms.sort, present.sort, "#{state} 状态下出现的动作表单")
        present.each do |testid|
          testid_nodes(doc, testid).each do |form|
            expect(form.name).to eq("form"), "#{testid} 应是 <form>，实际 <#{form.name}>"
            assert_equal("post", form["method"].to_s.downcase, "#{testid} 应以 POST 提交")
          end
        end

        next unless expected_forms.include?("transfer-submit-form")

        form = testid_node!(doc, "transfer-submit-form", "详情页")
        inputs = form.css(%(input[name="idempotency_key"]))
        expect(inputs.size).to be >= 1,
          "transfer-submit-form 应含 input[name=\"idempotency_key\"]，实际字段：#{form_field_names(form).inspect}"
      end
    end
  end

  describe "详情页的流水行" do
    it "与流水页、流水 JSON 一致，按流水 id 升序；别的单的流水不出现在这里" do
      a = order_in_state("received", from: alpha, to: beta, lines: [line(p1, 3), line(p3, 2)])
      b = order_in_state("shipped", from: alpha, to: gamma, lines: [line(p1, 1)])
      assert_equal(1, movement_rows(client, transfer_id: b).size, "对照：单 B 有 1 条流水")

      detail_doc = transfer_detail(client, a)
      rows = testid_nodes(detail_doc, "transfer-movement")
      json_rows = movement_rows(client, transfer_id: a)
      assert_equal(4, json_rows.size, "单 A 的流水条数")
      assert_equal(json_rows.size, rows.size, "详情页的 transfer-movement 行数")
      rows.each_with_index do |tr, index|
        assert_movement_dom_row(tr, json_rows[index], "详情页第 #{index + 1} 行")
        assert_equal(a.to_s, tr["data-transfer-id"].to_s, "详情页只列该单的流水")
      end
      ids = json_rows.map { |row| row["id"] }
      assert_equal(ids.sort, ids, "对照用的流水 JSON 按 id 升序")

      page_response = client.get("/stock_movements")
      assert_status(page_response, 200, "GET /stock_movements")
      page_rows = testid_nodes(html_doc(page_response), "movement-row").select { |tr| tr["data-transfer-id"].to_s == a.to_s }
      assert_equal(rows.map { |tr| movement_dom_tuple(tr) }, page_rows.map { |tr| movement_dom_tuple(tr) },
                   "详情页的流水行应与流水页上该单的流水一致")
    end

    it "没有流水时不出现 transfer-movement 行" do
      draft = order_in_state("draft", from: alpha, to: beta, lines: [line(p1, 2)])
      assert_equal(0, testid_nodes(transfer_detail(client, draft), "transfer-movement").size, "draft 单没有流水")
      submitted = order_in_state("submitted", from: alpha, to: beta, lines: [line(p3, 1)])
      assert_equal(0, testid_nodes(transfer_detail(client, submitted), "transfer-movement").size, "submitted 单没有流水")
      cancelled = order_in_state("cancelled", from: alpha, to: gamma, lines: [line(p1, 2)])
      assert_equal(0, testid_nodes(transfer_detail(client, cancelled), "transfer-movement").size, "cancelled 单没有流水")
    end
  end
end
