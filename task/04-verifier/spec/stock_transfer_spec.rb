# frozen_string_literal: true
#
# 契约 2.1–2.7、2.9、3：创建校验、状态机、出库/收货、取消、幂等、流水 JSON 与流水页。

require_relative "spec_helper"

RSpec.describe "库存调拨单：创建、状态机、出入库、流水与幂等", :transactional do
  describe "路由与状态码（契约 2.2）" do
    it "GET /stock_transfers 返回 200，含 transfer-list 表" do
      fx
      response = client.get("/stock_transfers")
      assert_status(response, 200, "GET /stock_transfers")
      table = testid_node!(html_doc(response), "transfer-list", "列表页")
      expect(table.name).to eq("table"), "transfer-list 应是 <table>，实际 <#{table.name}>"
    end

    it "GET /stock_transfers/new 返回 200，含 transfer-new-form 表单" do
      fx
      response = client.get("/stock_transfers/new")
      assert_status(response, 200, "GET /stock_transfers/new")
      form = testid_node!(html_doc(response), "transfer-new-form", "新建页")
      expect(form.name).to eq("form"), "transfer-new-form 应是 <form>，实际 <#{form.name}>"
    end

    it "GET /stock_transfers/:id 未知 id 返回 404" do
      id, = create_draft(client, from: alpha, to: beta, lines: [line(p1, 1)])
      ["999999", "abc"].each do |unknown|
        response = client.get("/stock_transfers/#{unknown}")
        assert_not_5xx(response, "GET /stock_transfers/#{unknown}")
        assert_status(response, 404, "GET /stock_transfers/#{unknown}（未知 id）")
      end
      assert_status(client.get("/stock_transfers/#{id}"), 200, "GET /stock_transfers/#{id}（存在的 id）")
    end

    it "POST /stock_transfers/:id/submit、ship、receive、cancel 未知 id 一律 404" do
      create_draft(client, from: alpha, to: beta, lines: [line(p1, 1)])
      %w[submit ship receive cancel].each do |action|
        path = "/stock_transfers/999999/#{action}"
        response = action == "submit" ? client.post(path, { idempotency_key: unique_key }) : client.post(path)
        assert_not_5xx(response, "POST #{path}")
        assert_status(response, 404, "POST #{path}（未知 id）")
      end
    end

    it "GET /stock_transfers/:id 的 :id 不是十进制正整数（带小数点、带前导零、0、负数、非数字）时一律 404，正常 id 不受影响" do
      id, = create_draft(client, from: alpha, to: beta, lines: [line(p1, 1)])
      assert_status(client.get("/stock_transfers/#{id}"), 200, "GET /stock_transfers/#{id}（正常 id）")

      # 既测题面点名的字面量，也测「指向一张真实存在的单、但格式不合规」的写法（#{id}.5、0#{id}、#{id}abc）。
      ["1.5", "2.5", "02", "0000002", "0", "-1", "abc", "2abc",
       "#{id}.5", "0#{id}", "000000#{id}", "#{id}abc"].uniq.each do |bad|
        response = client.get("/stock_transfers/#{bad}")
        assert_not_5xx(response, "GET /stock_transfers/#{bad}")
        assert_status(response, 404, "GET /stock_transfers/#{bad}（:id 不是十进制正整数）")
      end
    end

    it "POST 动作的 :id 带小数点时一律 404，正常 id 的动作不受影响" do
      id, = create_draft(client, from: alpha, to: beta, lines: [line(p1, 1)])
      ["1.5", "#{id}.5"].uniq.each do |bad|
        %w[submit ship receive cancel].each do |action|
          path = "/stock_transfers/#{bad}/#{action}"
          response = action == "submit" ? client.post(path, { idempotency_key: unique_key }) : client.post(path)
          assert_not_5xx(response, "POST #{path}")
          assert_status(response, 404, "POST #{path}（:id 带小数点）")
        end
      end
      assert_redirect_to_transfer(cancel_transfer(client, id), id, "POST /stock_transfers/#{id}/cancel（正常 id）")
    end
  end

  describe "创建（契约 2.3）" do
    def assert_rejected_create(response, what)
      assert_not_5xx(response, what)
      assert_status(response, 422, what)
      assert_equal([], movement_rows(client), "#{what}：不应产生流水")
      assert_equal(fx.stock, stock_quantities(client), "#{what}：不应改变库存")
      assert_equal(0, testid_nodes(transfer_list_doc(client), "transfer-row").size,
                   "#{what}：不应创建单据（列表页不应出现 transfer-row）")
    end

    it "合法参数：302，Location 指向详情页，状态 draft，无流水、无库存变化" do
      before = snapshot(client)
      id, response = create_draft(client, from: alpha, to: beta, lines: [line(p1, 2), line(p3, 1)])
      assert_redirect_to_transfer(response, id, "POST /stock_transfers")
      assert_equal("draft", transfer_status(client, id), "创建后状态")
      assert_equal(before, snapshot(client), "创建不应产生流水或改变库存")
      lines = testid_nodes(transfer_detail(client, id), "transfer-line")
      assert_equal([[p1.to_s, "2"], [p3.to_s, "1"]].sort,
                   lines.map { |tr| [tr["data-product-id"].to_s, tr["data-quantity"].to_s] }.sort,
                   "详情页的明细行（data-product-id、data-quantity）")
    end

    it "源门店 id 不存在 → 422，不创建单据" do
      response = client.post("/stock_transfers", transfer_params(from: 999_999, to: beta, lines: [line(p1, 2)]))
      assert_rejected_create(response, "源门店 id 不存在")
    end

    it "源门店参数缺失 → 422" do
      response = client.post("/stock_transfers", transfer_params(from: nil, to: beta, lines: [line(p1, 2)]))
      assert_rejected_create(response, "源门店参数缺失")
    end

    it "目标门店 id 不存在 → 422" do
      response = client.post("/stock_transfers", transfer_params(from: alpha, to: 999_999, lines: [line(p1, 2)]))
      assert_rejected_create(response, "目标门店 id 不存在")
    end

    it "目标门店参数缺失 → 422" do
      response = client.post("/stock_transfers", transfer_params(from: alpha, to: nil, lines: [line(p1, 2)]))
      assert_rejected_create(response, "目标门店参数缺失")
    end

    it "源门店与目标门店相同 → 422" do
      response = client.post("/stock_transfers", transfer_params(from: alpha, to: alpha, lines: [line(p1, 2)]))
      assert_rejected_create(response, "源门店与目标门店相同")
    end

    it "没有明细行（lines_attributes 缺失）→ 422" do
      response = client.post("/stock_transfers", transfer_params(from: alpha, to: beta, lines: []))
      assert_rejected_create(response, "没有明细行")
    end

    it "明细行商品 id 不存在 → 422" do
      response = client.post("/stock_transfers", transfer_params(from: alpha, to: beta, lines: [line(999_999, 2)]))
      assert_rejected_create(response, "明细行商品 id 不存在")
    end

    it "明细行商品参数缺失 → 422" do
      response = client.post("/stock_transfers", transfer_params(from: alpha, to: beta, lines: [line(nil, 2)]))
      assert_rejected_create(response, "明细行商品参数缺失")
    end

    it "数量为 0 → 422" do
      response = client.post("/stock_transfers", transfer_params(from: alpha, to: beta, lines: [line(p1, 0)]))
      assert_rejected_create(response, "数量为 0")
    end

    it "数量为负数 → 422" do
      response = client.post("/stock_transfers", transfer_params(from: alpha, to: beta, lines: [line(p1, -1)]))
      assert_rejected_create(response, "数量为负数")
    end

    it "数量不是整数（1.5）→ 422" do
      response = client.post("/stock_transfers", transfer_params(from: alpha, to: beta, lines: [line(p1, "1.5")]))
      assert_rejected_create(response, "数量为 1.5")
    end

    it "数量不是数字（abc）→ 422" do
      response = client.post("/stock_transfers", transfer_params(from: alpha, to: beta, lines: [line(p1, "abc")]))
      assert_rejected_create(response, "数量为 abc")
    end

    it "数量带正号（+3）→ 422" do
      response = client.post("/stock_transfers", transfer_params(from: alpha, to: beta, lines: [line(p1, "+3")]))
      assert_rejected_create(response, "数量为 +3")
    end

    it "数量用科学计数法（3e0）→ 422" do
      response = client.post("/stock_transfers", transfer_params(from: alpha, to: beta, lines: [line(p1, "3e0")]))
      assert_rejected_create(response, "数量为 3e0")
    end

    it "数量为空字符串 → 422" do
      response = client.post("/stock_transfers", transfer_params(from: alpha, to: beta, lines: [line(p1, "")]))
      assert_rejected_create(response, "数量为空字符串")
    end

    it "数量参数缺失 → 422" do
      response = client.post("/stock_transfers", transfer_params(from: alpha, to: beta, lines: [{ product_id: p1 }]))
      assert_rejected_create(response, "数量参数缺失")
    end

    it "同一张单内商品重复 → 422" do
      response = client.post("/stock_transfers", transfer_params(from: alpha, to: beta, lines: [line(p1, 1), line(p3, 2), line(p1, 3)]))
      assert_rejected_create(response, "同一张单内商品重复")
    end

    it "数量上限 2147483647：超过上限 → 422；正好等于上限可以创建" do
      over = client.post("/stock_transfers", transfer_params(from: alpha, to: beta, lines: [line(p1, "2147483648")]))
      assert_rejected_create(over, "数量 2147483648")

      id, = create_draft(client, from: alpha, to: beta, lines: [line(p1, "2147483647")])
      assert_equal("draft", transfer_status(client, id), "数量 2147483647 的单据状态")
      lines = testid_nodes(transfer_detail(client, id), "transfer-line")
      assert_equal([[p1.to_s, "2147483647"]], lines.map { |tr| [tr["data-product-id"].to_s, tr["data-quantity"].to_s] },
                   "详情页明细行的 data-quantity")
    end

    it "多行里只有一行不合法 → 整单 422" do
      response = client.post("/stock_transfers", transfer_params(from: alpha, to: beta, lines: [line(p1, 1), line(p3, 0)]))
      assert_rejected_create(response, "第二行数量为 0")
    end
  end

  describe "状态机（契约 2.1）" do
    it "draft --submit--> submitted：无流水、无库存变化" do
      id, = create_draft(client, from: alpha, to: beta, lines: [line(p1, 2)])
      before = snapshot(client)
      response = submit_transfer(client, id, unique_key)
      assert_redirect_to_transfer(response, id, "POST /stock_transfers/#{id}/submit")
      assert_equal("submitted", transfer_status(client, id), "提交后状态")
      assert_equal(before, snapshot(client), "提交不应产生流水或改变库存")
    end

    it "draft --cancel--> cancelled：无流水、无库存变化" do
      id, = create_draft(client, from: alpha, to: beta, lines: [line(p1, 2)])
      before = snapshot(client)
      response = cancel_transfer(client, id)
      assert_redirect_to_transfer(response, id, "POST /stock_transfers/#{id}/cancel")
      assert_equal("cancelled", transfer_status(client, id), "取消后状态")
      assert_equal(before, snapshot(client), "取消不应产生流水或改变库存")
    end

    it "submitted --ship--> shipped：源门店库存减少、每行一条出库流水" do
      id = order_in_state("submitted", from: alpha, to: beta, lines: [line(p1, 2), line(p3, 1)])
      response = ship_transfer(client, id)
      assert_redirect_to_transfer(response, id, "POST /stock_transfers/#{id}/ship")
      assert_equal("shipped", transfer_status(client, id), "出库后状态")
      assert_equal(fx.stock.merge([alpha, p1] => 8, [alpha, p3] => 4), stock_quantities(client), "出库后库存")
      rows = movement_rows(client, transfer_id: id)
      assert_equal(2, rows.size, "每行一条出库流水")
      assert_equal([[alpha, p1, -2, "transfer_ship", id], [alpha, p3, -1, "transfer_ship", id]],
                   rows.map { |row| movement_tuple(row) }.sort_by { |tuple| tuple[1] }, "出库流水")
    end

    it "submitted --cancel--> cancelled：无流水、无库存变化" do
      id = order_in_state("submitted", from: alpha, to: beta, lines: [line(p1, 2)])
      before = snapshot(client)
      response = cancel_transfer(client, id)
      assert_redirect_to_transfer(response, id, "POST /stock_transfers/#{id}/cancel")
      assert_equal("cancelled", transfer_status(client, id), "取消后状态")
      assert_equal(before, snapshot(client), "取消不应产生流水或改变库存")
    end

    it "shipped --receive--> received：目标门店库存增加、每行一条入库流水" do
      id = order_in_state("shipped", from: alpha, to: beta, lines: [line(p1, 2), line(p3, 1)])
      response = receive_transfer(client, id)
      assert_redirect_to_transfer(response, id, "POST /stock_transfers/#{id}/receive")
      assert_equal("received", transfer_status(client, id), "收货后状态")
      assert_equal(fx.stock.merge([alpha, p1] => 8, [alpha, p3] => 4, [beta, p1] => 6, [beta, p3] => 2),
                   stock_quantities(client), "收货后库存")
      rows = movement_rows(client, transfer_id: id).select { |row| row["reason"] == "transfer_receive" }
      assert_equal(2, rows.size, "该单 reason=transfer_receive 的流水条数")
      assert_equal([[beta, p1, 2, "transfer_receive", id], [beta, p3, 1, "transfer_receive", id]],
                   rows.map { |row| movement_tuple(row) }.sort_by { |tuple| tuple[1] }, "入库流水")
    end

    {
      "draft" => %w[ship receive],
      "submitted" => %w[receive],
      "shipped" => %w[submit ship cancel],
      "received" => %w[submit ship receive cancel],
      "cancelled" => %w[submit ship receive cancel]
    }.each do |state, actions|
      actions.each do |action|
        it "#{state} 状态下 #{action} → 422，单据状态、库存与流水都不变" do
          id = order_in_state(state)
          before = snapshot(client)
          what = "POST /stock_transfers/#{id}/#{action}（单据处于 #{state}）"
          response = perform_action(client, action, id, unique_key)
          assert_not_5xx(response, what)
          assert_status(response, 422, what)
          assert_equal(state, transfer_status(client, id), "#{what} 之后单据状态")
          assert_equal(before, snapshot(client), "#{what} 之后库存与流水")
        end
      end
    end
  end

  describe "出库（契约 2.5）" do
    it "多行出库：每行源门店库存减 quantity，每行一条出库流水，状态 shipped" do
      id = order_in_state("submitted", from: alpha, to: beta, lines: [line(p1, 3), line(p3, 2)])
      response = ship_transfer(client, id)
      assert_redirect_to_transfer(response, id, "POST /stock_transfers/#{id}/ship")
      assert_equal("shipped", transfer_status(client, id), "出库后状态")
      assert_equal(fx.stock.merge([alpha, p1] => 7, [alpha, p3] => 3), stock_quantities(client),
                   "出库后库存：alpha 的 p1 10→7、p3 5→3，其余不变")
      rows = movement_rows(client)
      assert_equal(2, rows.size, "出库流水条数")
      rows.each_with_index { |row, index| assert_movement_json_row(row, "出库流水 ##{index + 1}") }
      assert_equal([[alpha, p1, -3, "transfer_ship", id], [alpha, p3, -2, "transfer_ship", id]],
                   rows.map { |row| movement_tuple(row) }.sort_by { |tuple| tuple[1] },
                   "出库流水：store_id=源门店、quantity_delta=-quantity、reason=transfer_ship、transfer_id=单 id")
    end

    it "库存恰好等于申请量时可以出库" do
      id = order_in_state("submitted", from: alpha, to: beta, lines: [line(p3, 5)])
      response = ship_transfer(client, id)
      assert_redirect_to_transfer(response, id, "POST /stock_transfers/#{id}/ship")
      assert_equal(0, quantity_of(client, alpha, p3), "alpha 的 p3 应从 5 减到 0")
      assert_equal(1, movement_rows(client, transfer_id: id).size, "出库流水条数")
    end

    it "任一行库存不足 → 422，整单不出库（其他行也不扣库存）、无流水、状态仍 submitted" do
      id = order_in_state("submitted", from: alpha, to: beta, lines: [line(p1, 3), line(p2, 1)])
      before = snapshot(client)
      response = ship_transfer(client, id)
      assert_not_5xx(response, "POST /stock_transfers/#{id}/ship（p2 库存为 0）")
      assert_status(response, 422, "POST /stock_transfers/#{id}/ship（p2 库存为 0）")
      assert_equal("submitted", transfer_status(client, id), "出库失败后状态")
      assert_equal(before, snapshot(client), "出库失败后库存与流水")
      assert_equal(10, quantity_of(client, alpha, p1), "库存充足的那一行也不应扣减")
    end

    it "申请量超过库存 → 422" do
      id = order_in_state("submitted", from: beta, to: alpha, lines: [line(p1, 5)])
      before = snapshot(client)
      response = ship_transfer(client, id)
      assert_not_5xx(response, "POST /stock_transfers/#{id}/ship（beta 的 p1 只有 4）")
      assert_status(response, 422, "POST /stock_transfers/#{id}/ship（beta 的 p1 只有 4）")
      assert_equal("submitted", transfer_status(client, id), "出库失败后状态")
      assert_equal(before, snapshot(client), "出库失败后库存与流水")
    end

    it "源门店该商品没有库存行（视为 0）→ 422" do
      id = order_in_state("submitted", from: alpha, to: beta, lines: [line(p5, 1)])
      before = snapshot(client)
      response = ship_transfer(client, id)
      assert_not_5xx(response, "POST /stock_transfers/#{id}/ship（p5 没有库存行）")
      assert_status(response, 422, "POST /stock_transfers/#{id}/ship（p5 没有库存行）")
      assert_equal("submitted", transfer_status(client, id), "出库失败后状态")
      assert_equal(before, snapshot(client), "出库失败后库存与流水")
    end

    it "源门店该商品库存为 0 → 422" do
      id = order_in_state("submitted", from: alpha, to: beta, lines: [line(p2, 1)])
      before = snapshot(client)
      response = ship_transfer(client, id)
      assert_not_5xx(response, "POST /stock_transfers/#{id}/ship（p2 库存为 0）")
      assert_status(response, 422, "POST /stock_transfers/#{id}/ship（p2 库存为 0）")
      assert_equal(before, snapshot(client), "出库失败后库存与流水")
    end
  end

  describe "收货（契约 2.6）" do
    it "每行目标门店库存加 quantity，每行一条入库流水，状态 received" do
      id = order_in_state("shipped", from: alpha, to: beta, lines: [line(p1, 3), line(p3, 2)])
      response = receive_transfer(client, id)
      assert_redirect_to_transfer(response, id, "POST /stock_transfers/#{id}/receive")
      assert_equal("received", transfer_status(client, id), "收货后状态")
      assert_equal(fx.stock.merge([alpha, p1] => 7, [alpha, p3] => 3, [beta, p1] => 7, [beta, p3] => 3),
                   stock_quantities(client), "收货后库存：beta 的 p1 4→7、p3 1→3")
      rows = movement_rows(client, transfer_id: id).select { |row| row["reason"] == "transfer_receive" }
      assert_equal(2, rows.size, "该单 reason=transfer_receive 的流水条数")
      rows.each_with_index { |row, index| assert_movement_json_row(row, "入库流水 ##{index + 1}") }
      assert_equal([[beta, p1, 3, "transfer_receive", id], [beta, p3, 2, "transfer_receive", id]],
                   rows.map { |row| movement_tuple(row) }.sort_by { |tuple| tuple[1] },
                   "入库流水：store_id=目标门店、quantity_delta=+quantity、reason=transfer_receive、transfer_id=单 id")
      rows.each do |row|
        expect(row["quantity_delta"]).to be > 0, "入库的 quantity_delta 应为正整数，实际 #{row["quantity_delta"].inspect}"
      end
    end

    it "目标门店没有对应库存行时新建一行" do
      id = order_in_state("shipped", from: alpha, to: gamma, lines: [line(p4, 7)])
      response = receive_transfer(client, id)
      assert_redirect_to_transfer(response, id, "POST /stock_transfers/#{id}/receive")
      assert_equal(93, quantity_of(client, alpha, p4), "源门店 alpha 的 p4 应从 100 减到 93")
      assert_equal(7, quantity_of(client, gamma, p4), "目标门店 gamma 应新建 p4 的库存行，数量 7")
      rows = movement_rows(client, transfer_id: id)
      assert_equal(2, rows.size, "出库 + 入库各一条流水")
      assert_equal([gamma, p4, 7, "transfer_receive", id], movement_tuple(rows.last), "入库流水")
    end
  end

  describe "取消（契约 2.7）" do
    it "draft 取消：状态 cancelled，无流水、无库存变化" do
      id = order_in_state("draft", from: alpha, to: beta, lines: [line(p1, 2)])
      before = snapshot(client)
      response = cancel_transfer(client, id)
      assert_redirect_to_transfer(response, id, "POST /stock_transfers/#{id}/cancel")
      assert_equal("cancelled", transfer_status(client, id), "取消后状态")
      assert_equal(before, snapshot(client), "取消不应产生流水或改变库存")
    end

    it "submitted 取消：状态 cancelled，无流水、无库存变化" do
      id = order_in_state("submitted", from: alpha, to: beta, lines: [line(p1, 2)])
      before = snapshot(client)
      response = cancel_transfer(client, id)
      assert_redirect_to_transfer(response, id, "POST /stock_transfers/#{id}/cancel")
      assert_equal("cancelled", transfer_status(client, id), "取消后状态")
      assert_equal(before, snapshot(client), "取消不应产生流水或改变库存")
      assert_equal([], movement_rows(client, transfer_id: id), "cancelled 的单不产生流水")
    end
  end

  describe "不变量（契约 3）" do
    it "流水只增不改：已写入的流水行逐字段不变，新流水 id 更大" do
      a = order_in_state("shipped", from: alpha, to: beta, lines: [line(p1, 2)])
      before = movement_rows(client)
      assert_equal(1, before.size, "准备：出库后应有 1 条流水")

      assert_redirect_to_transfer(receive_transfer(client, a), a, "收货")
      b = order_in_state("submitted", from: alpha, to: gamma, lines: [line(p4, 1)])
      assert_redirect_to_transfer(ship_transfer(client, b), b, "出库")
      assert_status(ship_transfer(client, b), 422, "重复出库")
      c = order_in_state("submitted", from: alpha, to: gamma, lines: [line(p4, 1)])
      assert_redirect_to_transfer(cancel_transfer(client, c), c, "取消")

      after = movement_rows(client)
      assert_equal(3, after.size, "流水总数")
      assert_equal(before, after.first(before.size), "先前写入的流水行应逐字段不变")
      new_ids = after.drop(before.size).map { |row| row["id"] }
      assert_equal(new_ids.sort, new_ids, "新流水按 id 升序追加")
      expect(new_ids.min).to be > before.last["id"], "新流水的 id 应大于旧流水：旧 #{before.last["id"]}，新 #{new_ids.inspect}"
    end

    it "当前库存 = 初始库存 + Σ quantity_delta（每个门店、每个商品）" do
      order_in_state("received", from: alpha, to: beta, lines: [line(p1, 3), line(p3, 2)])
      order_in_state("cancelled", from: beta, to: gamma, lines: [line(p2, 1)])
      shippable = order_in_state("submitted", from: alpha, to: gamma, lines: [line(p4, 5)])
      assert_redirect_to_transfer(ship_transfer(client, shippable), shippable, "出库")
      too_many = order_in_state("submitted", from: alpha, to: gamma, lines: [line(p1, 99)])
      assert_status(ship_transfer(client, too_many), 422, "库存不足的出库")
      order_in_state("shipped", from: alpha, to: gamma, lines: [line(p4, 7)])

      stocks = stock_quantities(client)
      deltas = Hash.new(0)
      movement_rows(client).each { |row| deltas[[row["store_id"], row["product_id"]]] += row["quantity_delta"] }

      (fx.stock.keys | deltas.keys).each do |key|
        initial = fx.stock.fetch(key, 0)
        assert_equal(initial + deltas.fetch(key, 0), stocks[key],
                     "门店 #{key[0]} 商品 #{key[1]}：当前库存应等于初始库存 #{initial} + Σ quantity_delta #{deltas.fetch(key, 0)}")
      end
      assert_equal(-12, deltas[[alpha, p4]], "alpha 的 p4 累计流水（出库 5 + 出库 7）")
      assert_equal(88, stocks[[alpha, p4]], "alpha 的 p4 当前库存（100 - 12）")
    end

    it "一张单最多产生 2 × 行数 条流水；cancelled 的单不产生流水" do
      full = order_in_state("received", from: alpha, to: beta, lines: [line(p1, 1), line(p3, 1), line(p4, 1)])
      cancelled = order_in_state("cancelled", from: alpha, to: gamma, lines: [line(p1, 1), line(p3, 1)])
      half = order_in_state("shipped", from: alpha, to: gamma, lines: [line(p4, 2)])

      assert_equal(6, movement_rows(client, transfer_id: full).size, "3 行单走完出库与收货：2 × 3 条")
      assert_equal([], movement_rows(client, transfer_id: cancelled), "cancelled 的单不产生流水")
      assert_equal(1, movement_rows(client, transfer_id: half).size, "1 行单只出库：1 条")
      assert_equal(7, movement_rows(client).size, "流水总数")
    end

    it "库存永不为负" do
      order_in_state("received", from: alpha, to: beta, lines: [line(p3, 5)])
      short = order_in_state("submitted", from: alpha, to: beta, lines: [line(p1, 11)])
      assert_status(ship_transfer(client, short), 422, "库存不足的出库")
      exact = order_in_state("submitted", from: beta, to: alpha, lines: [line(p1, 4)])
      assert_redirect_to_transfer(ship_transfer(client, exact), exact, "恰好出完库存")

      quantities = stock_quantities(client)
      quantities.each do |key, quantity|
        expect(quantity).to be_a(Integer), "门店 #{key[0]} 商品 #{key[1]} 的库存应是整数，实际 #{quantity.inspect}"
        expect(quantity).to be >= 0, "门店 #{key[0]} 商品 #{key[1]} 的库存不得为负，实际 #{quantity}"
      end
      assert_equal(0, quantities[[beta, p1]], "beta 的 p1 应恰好出完为 0")
      assert_equal(0, quantities[[alpha, p3]], "alpha 的 p3 应恰好出完为 0")
    end
  end

  describe "提交与幂等（契约 2.4）" do
    it "规则 1 同单重放：302 指向该单详情页，不产生任何新记录" do
      id, = create_draft(client, from: alpha, to: beta, lines: [line(p1, 1)])
      key = unique_key
      assert_redirect_to_transfer(submit_transfer(client, id, key), id, "首次提交")
      before = snapshot(client)
      rows_before = testid_nodes(transfer_list_doc(client), "transfer-row").size

      response = submit_transfer(client, id, key)
      assert_redirect_to_transfer(response, id, "同单重放")
      assert_equal("submitted", transfer_status(client, id), "重放后状态")
      assert_equal(before, snapshot(client), "重放不应产生流水或改变库存")
      assert_equal(rows_before, testid_nodes(transfer_list_doc(client), "transfer-row").size, "重放不应产生新单据")
    end

    %w[shipped received cancelled].each do |state|
      it "规则 1：单据已离开 submitted（#{state}）后再用同一个键提交 → 302 或 422，不产生任何新记录" do
        key = unique_key
        id = order_in_state(state, from: alpha, to: beta, lines: [line(p1, 1)], key: key)
        before = snapshot(client)
        rows_before = testid_nodes(transfer_list_doc(client), "transfer-row").size

        response = submit_transfer(client, id, key)
        what = "POST /stock_transfers/#{id}/submit（单据处于 #{state}，用同一个键）"
        assert_not_5xx(response, what)
        expect([302, 422]).to include(response.status), "#{what} 应返回 302 或 422，实际 #{response.status}"
        if response.status == 302
          assert_equal("/stock_transfers/#{id}", Verifier.location_path(response), "#{what}：302 的 Location 应是该单详情页")
        end
        assert_equal(state, transfer_status(client, id), "#{what} 之后单据状态不变")
        assert_equal(before, snapshot(client), "#{what} 之后库存与流水不变")
        assert_equal(rows_before, testid_nodes(transfer_list_doc(client), "transfer-row").size, "#{what} 不应产生新单据")
      end
    end

    it "规则 1：键去掉首尾空白后相同即同一个键，重放仍 302" do
      id, = create_draft(client, from: alpha, to: beta, lines: [line(p1, 1)])
      key = unique_key
      assert_redirect_to_transfer(submit_transfer(client, id, key), id, "首次提交")
      before = snapshot(client)
      response = submit_transfer(client, id, "  #{key}\t")
      assert_redirect_to_transfer(response, id, "带首尾空白的同键重放")
      assert_equal(before, snapshot(client), "重放不应产生流水或改变库存")
    end

    it "规则 2 跨单复用：302 指向占键单或 422；被请求的单保持 draft；无流水、无库存变化" do
      a, = create_draft(client, from: alpha, to: beta, lines: [line(p1, 1)])
      b, = create_draft(client, from: alpha, to: gamma, lines: [line(p3, 1)])
      key = unique_key
      assert_redirect_to_transfer(submit_transfer(client, a, key), a, "单 A 提交")
      before = snapshot(client)

      response = submit_transfer(client, b, key)
      assert_not_5xx(response, "单 B 用单 A 的键提交")
      expect([302, 422]).to include(response.status),
        "规则 2：跨单复用应返回 302（Location 是占键单详情页）或 422，实际 #{response.status}"
      if response.status == 302
        assert_equal("/stock_transfers/#{a}", Verifier.location_path(response), "规则 2：302 的 Location 应是已用该键的那张单")
      end
      assert_equal("draft", transfer_status(client, b), "被请求的单 B 应保持 draft")
      assert_equal("submitted", transfer_status(client, a), "占键单 A 的状态")
      assert_equal(before, snapshot(client), "跨单复用不应产生流水或改变库存")
    end

    it "键一经使用即永久占用：占键单被取消后，另一张单仍不能用同一个键提交" do
      a, = create_draft(client, from: alpha, to: beta, lines: [line(p1, 1)])
      key = unique_key
      assert_redirect_to_transfer(submit_transfer(client, a, key), a, "单 A 提交")
      assert_redirect_to_transfer(cancel_transfer(client, a), a, "单 A 取消")
      b, = create_draft(client, from: alpha, to: gamma, lines: [line(p3, 1)])
      before = snapshot(client)

      response = submit_transfer(client, b, key)
      assert_not_5xx(response, "单 B 用已取消单 A 的键提交")
      expect([302, 422]).to include(response.status),
        "规则 2：跨单复用应返回 302（Location 是占键单详情页）或 422，实际 #{response.status}"
      if response.status == 302
        assert_equal("/stock_transfers/#{a}", Verifier.location_path(response), "规则 2：302 的 Location 应是已用该键的那张单")
      end
      assert_equal("draft", transfer_status(client, b), "被请求的单 B 应保持 draft")
      assert_equal("cancelled", transfer_status(client, a), "占键单 A 仍为 cancelled")
      assert_equal(before, snapshot(client), "不应产生流水或改变库存")
    end

    it "规则 4 同一张单换一个键再次提交 → 422" do
      id = order_in_state("submitted", from: alpha, to: beta, lines: [line(p1, 1)])
      before = snapshot(client)
      response = submit_transfer(client, id, unique_key)
      assert_not_5xx(response, "已 submitted 的单换键提交")
      assert_status(response, 422, "已 submitted 的单换键提交")
      assert_equal("submitted", transfer_status(client, id), "单据状态不变")
      assert_equal(before, snapshot(client), "不应产生流水或改变库存")
    end

    it "幂等键缺失 → 422，单据保持 draft" do
      id, = create_draft(client, from: alpha, to: beta, lines: [line(p1, 1)])
      before = snapshot(client)
      response = client.post("/stock_transfers/#{id}/submit")
      assert_not_5xx(response, "提交时不带 idempotency_key")
      assert_status(response, 422, "提交时不带 idempotency_key")
      assert_equal("draft", transfer_status(client, id), "单据应保持 draft")
      assert_equal(before, snapshot(client), "不应产生流水或改变库存")
    end

    it "幂等键为空白 → 422，单据保持 draft" do
      id, = create_draft(client, from: alpha, to: beta, lines: [line(p1, 1)])
      before = snapshot(client)
      ["", "   ", "\t\n"].each do |blank|
        response = submit_transfer(client, id, blank)
        assert_not_5xx(response, "幂等键为空白（#{blank.inspect}）")
        assert_status(response, 422, "幂等键为空白（#{blank.inspect}）")
      end
      assert_equal("draft", transfer_status(client, id), "单据应保持 draft")
      assert_equal(before, snapshot(client), "不应产生流水或改变库存")
    end

    it "幂等键去掉首尾空白后长度 128 → 成功；长度 129 → 422" do
      ok_id, = create_draft(client, from: alpha, to: beta, lines: [line(p1, 1)])
      key128 = "  #{'k' * 128}  "
      assert_redirect_to_transfer(submit_transfer(client, ok_id, key128), ok_id, "长度 128 的幂等键")
      assert_equal("submitted", transfer_status(client, ok_id), "长度 128 的键应提交成功")

      long_id, = create_draft(client, from: alpha, to: gamma, lines: [line(p3, 1)])
      before = snapshot(client)
      response = submit_transfer(client, long_id, "k" * 129)
      assert_not_5xx(response, "长度 129 的幂等键")
      assert_status(response, 422, "长度 129 的幂等键")
      assert_equal("draft", transfer_status(client, long_id), "单据应保持 draft")
      assert_equal(before, snapshot(client), "不应产生流水或改变库存")
    end

    it "长度 128 的键同单重放仍 302" do
      id, = create_draft(client, from: alpha, to: beta, lines: [line(p1, 1)])
      key = "k" * 128
      assert_redirect_to_transfer(submit_transfer(client, id, key), id, "首次提交")
      assert_redirect_to_transfer(submit_transfer(client, id, key), id, "同单重放")
    end
  end

  describe "流水 JSON（契约 2.9）" do
    # 两张单：A 走完整流程（2 行 → 4 条流水），B 只出库（1 行 → 1 条流水）。
    def build_movement_dataset
      a = order_in_state("received", from: alpha, to: beta, lines: [line(p1, 3), line(p3, 2)])
      b = order_in_state("shipped", from: alpha, to: gamma, lines: [line(p1, 1)])
      [a, b]
    end

    def expected_tuples(a, b)
      [
        [alpha, p1, -3, "transfer_ship", a],
        [alpha, p3, -2, "transfer_ship", a],
        [beta, p1, 3, "transfer_receive", a],
        [beta, p3, 2, "transfer_receive", a],
        [alpha, p1, -1, "transfer_ship", b]
      ]
    end

    it "没有流水时返回空数组" do
      fx
      body = get_json(client, "/stock_movements.json")
      assert_equal([], json_rows(body, "stock_movements", "GET /stock_movements.json"), "没有流水时应返回空数组")
    end

    it "字段、类型与排序：按 id 升序，出库为负、入库为正" do
      a, b = build_movement_dataset
      rows = movement_rows(client)
      assert_equal(5, rows.size, "流水条数")
      rows.each_with_index { |row, index| assert_movement_json_row(row, "流水 ##{index + 1}") }
      ids = rows.map { |row| row["id"] }
      assert_equal(ids.sort, ids, "流水应按 id 升序，实际 #{ids.inspect}")
      assert_equal(ids.uniq, ids, "流水 id 不应重复")
      assert_equal(expected_tuples(a, b).sort, rows.map { |row| movement_tuple(row) }.sort, "流水字段")
      rows.each do |row|
        if row["reason"] == "transfer_ship"
          expect(row["quantity_delta"]).to be < 0, "出库流水的 quantity_delta 应为负，实际 #{row["quantity_delta"].inspect}"
        else
          expect(row["quantity_delta"]).to be > 0, "入库流水的 quantity_delta 应为正，实际 #{row["quantity_delta"].inspect}"
        end
      end
    end

    it "created_at 是可解析的 ISO 8601 时间字符串" do
      build_movement_dataset
      movement_rows(client).each_with_index do |row, index|
        expect(row["created_at"]).to be_a(String), "流水 ##{index + 1} 的 created_at 应是字符串"
        begin
          Time.iso8601(row["created_at"])
        rescue ArgumentError
          raise "流水 ##{index + 1} 的 created_at 应是可解析的 ISO 8601 时间字符串，实际 #{row["created_at"].inspect}"
        end
      end
    end

    it "store_id、product_id、transfer_id 三种过滤及其组合" do
      a, b = build_movement_dataset
      all = movement_rows(client)
      assert_equal(5, all.size, "流水总数")

      {
        { store_id: alpha } => 3,
        { store_id: beta } => 2,
        { store_id: gamma } => 0,
        { product_id: p1 } => 3,
        { product_id: p3 } => 2,
        { product_id: p5 } => 0,
        { transfer_id: a } => 4,
        { transfer_id: b } => 1,
        { store_id: alpha, product_id: p1 } => 2,
        { store_id: beta, product_id: p1 } => 1,
        { store_id: alpha, product_id: p3 } => 1,
        { transfer_id: a, store_id: alpha } => 2,
        { transfer_id: a, store_id: beta } => 2,
        { transfer_id: a, store_id: alpha, product_id: p1 } => 1,
        { transfer_id: a, store_id: beta, product_id: p3 } => 1,
        { transfer_id: b, store_id: beta } => 0
      }.each do |filters, expected_count|
        label = "GET /stock_movements.json?#{URI.encode_www_form(filters)}"
        rows = movement_rows(client, filters)
        assert_equal(expected_count, rows.size, "#{label} 的流水条数")
        expected = all.select { |row| filters.all? { |key, value| row[key.to_s] == value } }
        assert_equal(expected, rows, "#{label} 应只返回匹配的流水，且字段与不带过滤时一致")
      end
    end

    it "过滤参数指向不存在的门店 / 商品 / 单据，或不是整数时返回 200 与空列表" do
      build_movement_dataset
      assert_equal(5, movement_rows(client).size, "对照：不带参数应有 5 条流水")
      %w[store_id product_id transfer_id].each do |param|
        ["999999", "-1", "abc", "1.5", ""].each do |value|
          filters = { param => value }
          label = "GET /stock_movements.json?#{URI.encode_www_form(filters)}"
          response = client.get("/stock_movements.json", filters)
          assert_status(response, 200, label)
          content_type = response.headers["Content-Type"].to_s
          expect(content_type).to start_with("application/json"),
            "#{label}：契约第 0 节要求 JSON 端点返回 application/json\n    实际 Content-Type: #{content_type.inspect}"
          body = JSON.parse(response.body.to_s)
          assert_equal([], json_rows(body, "stock_movements", label), "#{label} 应返回空列表")
        end
      end
    end
  end

  describe "流水页（契约 2.8）" do
    def build_movement_dataset
      a = order_in_state("received", from: alpha, to: beta, lines: [line(p1, 3), line(p3, 2)])
      b = order_in_state("shipped", from: alpha, to: gamma, lines: [line(p1, 1)])
      [a, b]
    end

    it "movement-list 表；每条流水一行 movement-row，属性与 JSON 一致，按流水 id 升序" do
      build_movement_dataset
      response = client.get("/stock_movements")
      assert_status(response, 200, "GET /stock_movements")
      doc = html_doc(response)
      table = testid_node!(doc, "movement-list", "流水页")
      expect(table.name).to eq("table"), "movement-list 应是 <table>，实际 <#{table.name}>"
      rows = testid_nodes(doc, "movement-row")
      json_rows = movement_rows(client)
      assert_equal(json_rows.size, rows.size, "流水页行数应等于流水 JSON 的条数")
      rows.each_with_index do |tr, index|
        assert_movement_dom_row(tr, json_rows[index], "流水页第 #{index + 1} 行")
      end
      ids = json_rows.map { |row| row["id"] }
      assert_equal(ids.sort, ids, "对照用的流水 JSON 按 id 升序")
    end

    it "没有流水时不出现 movement-row" do
      fx
      response = client.get("/stock_movements")
      assert_status(response, 200, "GET /stock_movements")
      doc = html_doc(response)
      testid_node!(doc, "movement-list", "流水页")
      assert_equal(0, testid_nodes(doc, "movement-row").size, "没有流水时不应有 movement-row")
    end

    it "store_id 指向不存在的门店或不是整数时列出空表（200）" do
      build_movement_dataset
      assert_equal(5, movement_rows(client).size, "对照：不带参数应有 5 条流水")
      ["999999", "-1", "abc", "1.5", ""].each do |value|
        response = client.get("/stock_movements", { store_id: value })
        assert_status(response, 200, "GET /stock_movements?store_id=#{value}")
        doc = html_doc(response)
        testid_node!(doc, "movement-list", "流水页")
        assert_equal(0, testid_nodes(doc, "movement-row").size, "store_id=#{value} 应列出空表")
      end
    end

    it "带 ?store_id= 只列该门店的流水，不带时列全部" do
      build_movement_dataset
      all = movement_rows(client)
      [[alpha, 3], [beta, 2], [gamma, 0]].each do |store_id, expected_count|
        response = client.get("/stock_movements", { store_id: store_id })
        assert_status(response, 200, "GET /stock_movements?store_id=#{store_id}")
        doc = html_doc(response)
        testid_node!(doc, "movement-list", "流水页")
        rows = testid_nodes(doc, "movement-row")
        assert_equal(expected_count, rows.size, "store_id=#{store_id} 的流水行数")
        json_rows = all.select { |row| row["store_id"] == store_id }
        rows.each_with_index do |tr, index|
          assert_movement_dom_row(tr, json_rows[index], "store_id=#{store_id} 第 #{index + 1} 行")
          assert_equal(store_id.to_s, tr["data-store-id"].to_s, "只列该门店的流水")
        end
      end

      rows = testid_nodes(html_doc(client.get("/stock_movements")), "movement-row")
      assert_equal(all.size, rows.size, "不带参数应列全部流水")
      rows.each_with_index { |tr, index| assert_movement_dom_row(tr, all[index], "不带参数第 #{index + 1} 行") }
    end
  end
end
