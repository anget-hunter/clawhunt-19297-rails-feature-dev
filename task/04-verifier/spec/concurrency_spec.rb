# frozen_string_literal: true
#
# 契约 2.4 规则 3、2.5 并发：屏障同步、每线程独立 rack-test 会话（独立连接）、不包事务的夹具。
# 线程数不超过 8；只断言并发下不超卖与只生效一次，不设吞吐指标。
#
# 每个场景连做多轮：并发是否真的重叠取决于调度，单轮可能碰巧「排成一串」而看不出问题。

require_relative "spec_helper"

RSpec.describe "并发出库与并发提交", :concurrent do
  def assert_no_5xx(responses, what)
    statuses = responses.map(&:status)
    expect(statuses).to all(be < 500),
      "#{what}：契约 2.5 要求任何并发场景都不得出现 5xx，实际状态码 #{statuses.inspect}"
  end

  it "同单并发 ship（每轮 8 个请求、3 行 × 1 件，连做 3 轮）：恰好生效一次，其余 422，无 5xx" do
    3.times do |round|
      label = "第 #{round + 1} 轮"
      id, = create_draft(client, from: alpha, to: beta, lines: [line(p1, 1), line(p3, 1), line(p4, 1)])
      assert_redirect_to_transfer(submit_transfer(client, id, unique_key), id, "#{label} 准备：提交")

      responses = Verifier::Concurrency.run(8) { |thread_client, _index| ship_transfer(thread_client, id) }
      statuses = responses.map(&:status)
      assert_no_5xx(responses, "#{label} 同单并发 ship")
      assert_equal(1, statuses.count(302), "#{label}：应恰好一个请求返回 302（生效一次），实际状态码分布 #{statuses.tally.inspect}")
      assert_equal(7, statuses.count(422), "#{label}：其余请求应返回 422，实际状态码分布 #{statuses.tally.inspect}")

      assert_equal("shipped", transfer_status(client, id), "#{label}：单据状态")
      rows = movement_rows(client, transfer_id: id)
      assert_equal(3, rows.size, "#{label}：应只有一组出库流水（每行一条）")
      assert_equal([[alpha, p1, -1, "transfer_ship", id], [alpha, p3, -1, "transfer_ship", id], [alpha, p4, -1, "transfer_ship", id]],
                   rows.map { |row| movement_tuple(row) }.sort_by { |tuple| tuple[1] }, "#{label}：出库流水")
    end

    assert_equal(fx.stock.merge([alpha, p1] => 7, [alpha, p3] => 2, [alpha, p4] => 97), stock_quantities(client),
                 "3 轮之后：每轮每行只扣一次（alpha 的 p1 10→7、p3 5→2、p4 100→97），其余不变")
  end

  it "多单抢同一门店同一商品（每轮 5 张单，请求总量超过可用库存）：成功单数量之和不超过出库前库存，最终库存不为负且与流水自洽，失败单 422 且仍 submitted、无流水" do
    # 每一轮换一个（门店, 商品），库存各自独立。
    rounds = [
      { from: alpha, to: beta, product: p1, per_order: 3 },  # 10 件
      { from: beta, to: gamma, product: p2, per_order: 3 },  # 7 件
      { from: gamma, to: alpha, product: p3, per_order: 3 }, # 9 件
      { from: beta, to: alpha, product: p1, per_order: 2 },  # 4 件
      { from: gamma, to: beta, product: p1, per_order: 2 },  # 3 件
      { from: alpha, to: gamma, product: p3, per_order: 3 }  # 5 件
    ]
    expected_stock = fx.stock.dup
    total_shipped = 0

    rounds.each_with_index do |round, index|
      label = "第 #{index + 1} 轮（门店 #{round[:from]} 商品 #{round[:product]}，每单 #{round[:per_order]} 件）"
      available = fx.stock.fetch([round[:from], round[:product]])
      per_order = round[:per_order]
      ids = Array.new(5) do
        id, = create_draft(client, from: round[:from], to: round[:to], lines: [line(round[:product], per_order)])
        assert_redirect_to_transfer(submit_transfer(client, id, unique_key), id, "#{label} 准备：提交单 #{id}")
        id
      end

      responses = Verifier::Concurrency.run(5) { |thread_client, i| ship_transfer(thread_client, ids[i]) }
      statuses = responses.map(&:status)
      assert_no_5xx(responses, "#{label} 多单抢库存")
      successes = statuses.count(302)
      failures = statuses.count(422)
      assert_equal(5, successes + failures, "#{label}：每个响应都应是 302 或 422，实际 #{statuses.inspect}")
      # 契约 2.5 只要求「成功单的数量之和不超过出库前的库存」；把锁争用转成 422 的实现也符合契约。
      expect(successes * per_order).to be <= available,
        "#{label}：契约 2.5 要求成功单的数量之和不超过出库前的库存（#{successes} × #{per_order} = #{successes * per_order}，出库前 #{available}），实际状态码分布 #{statuses.tally.inspect}"

      stocks = stock_quantities(client)
      assert_equal(available - successes * per_order, stocks.fetch([round[:from], round[:product]]),
                   "#{label}：最终库存 = 出库前库存 - 成功单数量之和")
      stocks.each do |key, quantity|
        expect(quantity).to be >= 0, "#{label}：门店 #{key[0]} 商品 #{key[1]} 的库存不得为负，实际 #{quantity}"
      end
      expected_stock[[round[:from], round[:product]]] -= successes * per_order
      total_shipped += successes * per_order

      shipped_ids = ids.select { |id| transfer_status(client, id) == "shipped" }
      submitted_ids = ids - shipped_ids
      assert_equal(successes, shipped_ids.size, "#{label}：状态为 shipped 的单数应等于 302 的个数")
      assert_equal(failures, submitted_ids.size, "#{label}：其余单应仍为 submitted")

      ids.each_with_index do |id, i|
        rows = movement_rows(client, transfer_id: id)
        if shipped_ids.include?(id)
          assert_equal(302, statuses[i], "#{label}：成功单 #{id} 的响应状态码")
          assert_equal(1, rows.size, "#{label}：成功单 #{id} 应有自己的流水")
          assert_equal([round[:from], round[:product], -per_order, "transfer_ship", id], movement_tuple(rows.first),
                       "#{label}：成功单 #{id} 的流水")
        else
          assert_equal(422, statuses[i], "#{label}：失败单 #{id} 的响应状态码")
          assert_equal([], rows, "#{label}：失败单 #{id} 不应有流水")
        end
      end
    end

    assert_equal(expected_stock, stock_quantities(client), "全部轮次之后：只有成功单扣了库存，其余门店与商品不变")
    assert_equal(total_shipped, movement_rows(client).sum { |row| -row["quantity_delta"] },
                 "全部轮次的出库流水合计应等于各轮成功单数量之和")
    expect(total_shipped).to be <= 33, "成功单数量之和的上限是各轮 floor(可用量 / 每单数量) × 每单数量 之和（9 + 6 + 9 + 4 + 2 + 3）"
  end

  it "两张 draft 单同时带同一个幂等键提交（连做 3 轮）：恰好一张 submitted，另一张仍 draft，无流水、无库存变化，响应各自是 302 或 422" do
    3.times do |round|
      label = "第 #{round + 1} 轮"
      a, = create_draft(client, from: alpha, to: beta, lines: [line(p1, 1)])
      b, = create_draft(client, from: alpha, to: gamma, lines: [line(p3, 1)])
      key = unique_key
      before = snapshot(client)

      responses = Verifier::Concurrency.run(2) { |thread_client, index| submit_transfer(thread_client, [a, b][index], key) }
      statuses = responses.map(&:status)
      assert_no_5xx(responses, "#{label} 并发同键提交")

      states = [transfer_status(client, a), transfer_status(client, b)]
      assert_equal(1, states.count("submitted"), "#{label}：应恰好一张单进入 submitted，实际 #{states.inspect}")
      assert_equal(1, states.count("draft"), "#{label}：另一张应保持 draft，实际 #{states.inspect}")

      [a, b].each_with_index do |id, index|
        if states[index] == "submitted"
          assert_equal(302, statuses[index], "#{label}：进入 submitted 的单 #{id} 应返回 302")
          assert_equal("/stock_transfers/#{id}", Verifier.location_path(responses[index]), "#{label}：302 的 Location 应是该单详情页")
        else
          expect([302, 422]).to include(statuses[index]), "#{label}：保持 draft 的单 #{id} 的响应应是 302 或 422，实际 #{statuses[index]}"
          if statuses[index] == 302
            other = [a, b][(index + 1) % 2]
            assert_equal("/stock_transfers/#{other}", Verifier.location_path(responses[index]),
                         "#{label} 规则 2：302 的 Location 应是已用该键的那张单")
          end
        end
      end

      assert_equal(before, snapshot(client), "#{label}：并发同键提交不应产生流水或改变库存")
    end
  end
end
