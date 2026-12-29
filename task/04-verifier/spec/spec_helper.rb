# frozen_string_literal: true
#
# verifier 自带的 spec_helper。
#
# - 只加载应用环境（/app/config/environment），不 require 应用 spec/ 下的 rails_helper / spec_helper；
# - 夹具用原生 SQL 写进契约第 1 节给定的三张既有表（stores / products / stock_levels），
#   不显式给 id，用 RETURNING id 取回，序列保持同步；
# - 普通 example（:transactional）把连接 pin 在当前线程并包在一个不可加入的事务里，跑完回滚；
# - 并发 example（:concurrent）不用事务，改为跑前跑后清库；
# - 只经 HTTP（rack-test）观察应用：路由、参数、状态码、页面锚点、JSON 字段。

ENV["RAILS_ENV"] = "test"

require "/app/config/environment"
require "rack/test"
require "rspec/rails"
require "nokogiri"
require "json"
require "time"
require "uri"
require "securerandom"

module Verifier
  APP_ROOT = "/app"
  STATUSES = %w[draft submitted shipped received cancelled].freeze
  ACTION_FORMS = %w[transfer-submit-form transfer-ship-form transfer-receive-form transfer-cancel-form].freeze

  # 不加引号、直接拼进 SQL 的片段（只用于夹具里的 now()）。
  class SqlLiteral
    attr_reader :sql

    def initialize(sql)
      @sql = sql
    end
  end

  NOW = SqlLiteral.new("now()")

  def self.location_path(response)
    location = response.headers["Location"] || response.headers["location"]
    return nil if location.nil? || location.to_s.empty?

    URI.parse(location.to_s).path
  rescue URI::InvalidURIError
    nil
  end

  def self.href_path(href)
    value = href.to_s
    return value if value.empty? || value.start_with?("/")

    URI.parse(value).path
  rescue URI::InvalidURIError
    value
  end

  module Database
    module_function

    def pool
      ActiveRecord::Base.connection_pool
    end

    def with_connection
      pool.with_connection do |conn|
        conn.clear_query_cache
        yield conn
      end
    end

    def insert_returning_id(conn, table, attrs)
      columns = attrs.keys.map { |column| conn.quote_column_name(column) }.join(", ")
      values = attrs.values.map { |value| value.is_a?(SqlLiteral) ? value.sql : conn.quote(value) }.join(", ")
      sql = "INSERT INTO #{conn.quote_table_name(table)} (#{columns}) VALUES (#{values}) RETURNING id"
      conn.exec_query(sql, "verifier fixture").first.fetch("id")
    end

    # public schema 下除 schema_migrations / ar_internal_metadata 外的所有表；
    # 表名从 information_schema 查，不写死实现新增的表名。
    def table_names(conn)
      conn.exec_query(<<~SQL, "verifier tables").map { |row| row.fetch("table_name") }
        SELECT table_name
        FROM information_schema.tables
        WHERE table_schema = 'public'
          AND table_type = 'BASE TABLE'
          AND table_name NOT IN ('schema_migrations', 'ar_internal_metadata')
        ORDER BY table_name
      SQL
    end

    def truncate_all!
      with_connection do |conn|
        tables = table_names(conn)
        next if tables.empty?

        list = tables.map { |table| conn.quote_table_name(table) }.join(", ")
        conn.execute("TRUNCATE TABLE #{list} RESTART IDENTITY CASCADE")
      end
    end

    def any_rows?
      with_connection do |conn|
        table_names(conn).any? do |table|
          conn.exec_query("SELECT 1 AS one FROM #{conn.quote_table_name(table)} LIMIT 1", "verifier probe").any?
        end
      end
    end
  end

  module Fixtures
    STORES = [
      [:alpha, "S001", "北岸一店"],
      [:beta, "S002", "河湾二店"],
      [:gamma, "S003", "西陵三店"]
    ].freeze

    PRODUCTS = [
      [:p1, "P001", "苏打气泡水 330ml", "瓶"],
      [:p2, "P002", "燕麦饼干 120g", "盒"],
      [:p3, "P003", "冷萃咖啡 250ml", "瓶"],
      [:p4, "P004", "竹纤维纸巾 3层", "包"],
      [:p5, "P005", "陶瓷马克杯 350ml", "只"]
    ].freeze

    # (门店, 商品) => 初始库存。gamma 没有 p4 的库存行，p5 在任何门店都没有库存行。
    STOCK = {
      [:alpha, :p1] => 10,
      [:alpha, :p2] => 0,
      [:alpha, :p3] => 5,
      [:alpha, :p4] => 100,
      [:beta, :p1] => 4,
      [:beta, :p2] => 7,
      [:beta, :p3] => 1,
      [:beta, :p4] => 0,
      [:gamma, :p1] => 3,
      [:gamma, :p2] => 0,
      [:gamma, :p3] => 9
    }.freeze

    FixtureSet = Struct.new(
      :stores, :products, :stock, :store_code, :store_name, :product_sku, :product_name,
      keyword_init: true
    )

    module_function

    def install!(stock: STOCK)
      Database.with_connection do |conn|
        stores = {}
        store_code = {}
        store_name = {}
        STORES.each do |key, code, name|
          id = Database.insert_returning_id(conn, "stores", { code: code, name: name, created_at: NOW, updated_at: NOW })
          stores[key] = id
          store_code[id] = code
          store_name[id] = name
        end

        products = {}
        product_sku = {}
        product_name = {}
        PRODUCTS.each do |key, sku, name, unit|
          id = Database.insert_returning_id(conn, "products", { sku: sku, name: name, unit: unit, created_at: NOW, updated_at: NOW })
          products[key] = id
          product_sku[id] = sku
          product_name[id] = name
        end

        initial = {}
        stock.each do |(store_key, product_key), quantity|
          store_id = stores.fetch(store_key)
          product_id = products.fetch(product_key)
          Database.insert_returning_id(conn, "stock_levels", {
            store_id: store_id, product_id: product_id, quantity: quantity, created_at: NOW, updated_at: NOW
          })
          initial[[store_id, product_id]] = quantity
        end

        FixtureSet.new(
          stores: stores, products: products, stock: initial,
          store_code: store_code, store_name: store_name,
          product_sku: product_sku, product_name: product_name
        )
      end
    end
  end

  # 每个 example（并发场景里每个线程）一个独立的 rack-test 会话：
  # 独立的 cookie jar，独立的数据库连接。
  class Client
    attr_reader :session

    def initialize
      @session = Rack::Test::Session.new(Rack::MockSession.new(Rails.application))
    end

    def get(path, params = {})
      request(:get, path, params)
    end

    def post(path, params = {})
      request(:post, path, params)
    end

    def follow_redirect!
      guard("跟随重定向") { @session.follow_redirect! }
      @session.last_response
    end

    private

    def request(method, path, params)
      guard("#{method.to_s.upcase} #{path}") { @session.public_send(method, path, params) }
      @session.last_response
    end

    def guard(label)
      yield
    rescue StandardError => e
      raise "#{label} 时应用抛出异常（契约第 0 节要求任何情况下都不得返回 5xx）：#{e.class}: #{e.message}"
    end
  end

  # 屏障：所有线程到齐后一起放行，不依赖 sleep。
  class Barrier
    def initialize(parties)
      @parties = parties
      @mutex = Mutex.new
      @condition = ConditionVariable.new
      @arrived = 0
      @open = false
    end

    def wait
      @mutex.synchronize do
        @arrived += 1
        if @arrived >= @parties
          @open = true
          @condition.broadcast
        else
          @condition.wait(@mutex) until @open
        end
      end
    end
  end

  module Concurrency
    JOIN_TIMEOUT_SECONDS = 30

    module_function

    # 每个线程一个独立的 Rack::Test::Session，在屏障处对齐后各自发请求。
    # 屏障之前每个线程先发一个只读预热请求，让连接池里有一条已建立的连接，
    # 这样放行后各线程的第一次查询不会因为「先建连接」而错开。
    def run(count, &block)
      barrier = Barrier.new(count)
      threads = Array.new(count) do |index|
        Thread.new do
          Thread.current.report_on_exception = false
          thread_client = Client.new
          thread_client.get("/stocks.json")
          barrier.wait
          block.call(thread_client, index)
        end
      end

      threads.map do |thread|
        unless thread.join(JOIN_TIMEOUT_SECONDS)
          thread.kill
          raise "并发线程在 #{JOIN_TIMEOUT_SECONDS} 秒内没有结束（疑似死锁或被长事务阻塞）"
        end

        begin
          thread.value
        rescue StandardError => e
          raise "并发线程抛出异常（契约第 0 节要求任何并发场景都不得出现 5xx）：#{e.class}: #{e.message}"
        end
      end
    end
  end

  module Helpers
    # ---- 断言：失败信息里写清期望与实际 --------------------------------------

    def assert_equal(expected, actual, what)
      expect(actual).to eq(expected), "#{what}\n    期望: #{expected.inspect}\n    实际: #{actual.inspect}"
    end

    def assert_status(response, expected, what)
      expect(response).to have_http_status(expected), status_message(response, expected, what)
    end

    def assert_not_5xx(response, what)
      expect(response.status).to be < 500, not_5xx_message(response, what)
    end

    def status_message(response, expected, what)
      "#{what}\n    期望 HTTP 状态码: #{expected}\n    实际 HTTP 状态码: #{response.status}\n    响应体前 300 字符: #{response.body.to_s[0, 300].inspect}"
    end

    def not_5xx_message(response, what)
      "#{what}：契约第 0 节要求任何情况下都不得返回 5xx\n    实际 HTTP 状态码: #{response.status}\n    响应体前 300 字符: #{response.body.to_s[0, 300].inspect}"
    end

    def assert_redirect_to_transfer(response, id, what)
      assert_status(response, 302, what)
      assert_equal("/stock_transfers/#{id}", Verifier.location_path(response), "#{what}：Location 应指向该调拨单的详情页")
    end

    # ---- JSON ---------------------------------------------------------------

    def get_json(client, path, params = {})
      label = params.empty? ? "GET #{path}" : "GET #{path}?#{URI.encode_www_form(params)}"
      response = client.get(path, params)
      assert_status(response, 200, label)
      content_type = response.headers["Content-Type"].to_s
      expect(content_type).to start_with("application/json"),
        "#{label}：契约第 0 节要求 JSON 端点返回 application/json\n    实际 Content-Type: #{content_type.inspect}"
      begin
        JSON.parse(response.body.to_s)
      rescue JSON::ParserError => e
        raise "#{label}：响应体不是合法 JSON（#{e.message}）\n    响应体前 300 字符: #{response.body.to_s[0, 300].inspect}"
      end
    end

    def json_rows(body, key, label)
      expect(body).to be_a(Hash), "#{label}：响应体应是 JSON 对象，实际 #{body.class}"
      rows = body[key]
      expect(rows).to be_a(Array), "#{label}：响应体应含数组字段 #{key.inspect}，实际 #{rows.inspect[0, 300]}"
      rows
    end

    def stock_rows(client)
      json_rows(get_json(client, "/stocks.json"), "stock_levels", "GET /stocks.json")
    end

    def stock_quantities(client)
      stock_rows(client).to_h { |row| [[row["store_id"], row["product_id"]], row["quantity"]] }
    end

    def quantity_of(client, store_id, product_id)
      stock_quantities(client)[[store_id, product_id]]
    end

    def movement_rows(client, filters = {})
      label = filters.empty? ? "GET /stock_movements.json" : "GET /stock_movements.json?#{URI.encode_www_form(filters)}"
      json_rows(get_json(client, "/stock_movements.json", filters), "stock_movements", label)
    end

    def movement_tuple(row)
      [row["store_id"], row["product_id"], row["quantity_delta"], row["reason"], row["transfer_id"]]
    end

    def assert_movement_json_row(row, what)
      %w[id store_id product_id quantity_delta reason transfer_id created_at].each do |key|
        expect(row).to have_key(key), "#{what}：流水 JSON 缺字段 #{key.inspect}，实际 #{row.inspect}"
      end
      %w[id store_id product_id quantity_delta transfer_id].each do |key|
        expect(row[key]).to be_a(Integer), "#{what}：流水 JSON 的 #{key} 应是整数，实际 #{row[key].inspect}"
      end
      expect(row["reason"]).to be_a(String), "#{what}：流水 JSON 的 reason 应是字符串，实际 #{row["reason"].inspect}"
      expect(row["created_at"]).to be_a(String), "#{what}：流水 JSON 的 created_at 应是字符串，实际 #{row["created_at"].inspect}"
      begin
        Time.iso8601(row["created_at"])
      rescue ArgumentError
        raise "#{what}：created_at 应是可解析的 ISO 8601 时间字符串，实际 #{row["created_at"].inspect}"
      end
      expect(%w[transfer_ship transfer_receive]).to include(row["reason"]),
        "#{what}：reason 应是 transfer_ship 或 transfer_receive，实际 #{row["reason"].inspect}"
    end

    # ---- HTML ---------------------------------------------------------------

    def html_doc(response)
      Nokogiri::HTML(response.body.to_s)
    end

    def testid_nodes(node, testid)
      node.css(%([data-testid="#{testid}"]))
    end

    def testid_node!(node, testid, what)
      found = testid_nodes(node, testid)
      expect(found).not_to be_empty, "#{what}：页面缺少 [data-testid=\"#{testid}\"]"
      found.first
    end

    # 同一个 testid 可以出现多次，但所有元素的文本必须一致。
    def testid_text(node, testid, what)
      texts = testid_nodes(node, testid).map { |found| node_text(found) }
      expect(texts).not_to be_empty, "#{what}：页面缺少 [data-testid=\"#{testid}\"]"
      expect(texts.uniq.size).to eq(1), "#{what}：[data-testid=\"#{testid}\"] 的 #{texts.size} 个元素文本应一致，实际 #{texts.inspect}"
      texts.first
    end

    # 同一个 testid 可以出现多次，但所有元素的属性值必须一致。
    def testid_attr(node, testid, attribute, what)
      values = testid_nodes(node, testid).map { |found| found[attribute].to_s }
      expect(values).not_to be_empty, "#{what}：页面缺少 [data-testid=\"#{testid}\"]"
      expect(values.uniq.size).to eq(1),
        "#{what}：[data-testid=\"#{testid}\"] 的 #{values.size} 个元素的 #{attribute} 应一致，实际 #{values.inspect}"
      values.first
    end

    def testid_href(node, testid, what)
      values = testid_nodes(node, testid).map { |found| Verifier.href_path(found["href"]) }
      expect(values).not_to be_empty, "#{what}：页面缺少 [data-testid=\"#{testid}\"]"
      expect(values.uniq.size).to eq(1), "#{what}：[data-testid=\"#{testid}\"] 的 #{values.size} 个元素的 href 应一致，实际 #{values.inspect}"
      values.first
    end

    def node_text(node)
      node.text.to_s.strip
    end

    def transfer_detail(client, id)
      response = client.get("/stock_transfers/#{id}")
      assert_status(response, 200, "GET /stock_transfers/#{id}")
      html_doc(response)
    end

    def transfer_status(client, id)
      testid_attr(transfer_detail(client, id), "transfer-detail", "data-status", "详情页 /stock_transfers/#{id}")
    end

    def transfer_list_doc(client)
      response = client.get("/stock_transfers")
      assert_status(response, 200, "GET /stock_transfers")
      html_doc(response)
    end

    def transfer_row_for(client, id)
      row = testid_nodes(transfer_list_doc(client), "transfer-row").find { |tr| tr["data-transfer-id"].to_s == id.to_s }
      expect(row).not_to be_nil, "列表页 /stock_transfers 应有单 #{id} 的 transfer-row"
      row
    end

    def movement_dom_tuple(tr)
      [tr["data-store-id"].to_s, tr["data-product-id"].to_s, tr["data-quantity-delta"].to_s,
       tr["data-reason"].to_s, tr["data-transfer-id"].to_s]
    end

    def assert_movement_dom_row(tr, json_row, what)
      expect(tr.name).to eq("tr"), "#{what}：流水行应是 <tr>，实际 <#{tr.name}>"
      {
        "data-store-id" => json_row["store_id"],
        "data-product-id" => json_row["product_id"],
        "data-quantity-delta" => json_row["quantity_delta"],
        "data-reason" => json_row["reason"],
        "data-transfer-id" => json_row["transfer_id"]
      }.each do |attribute, value|
        assert_equal(value.to_s, tr[attribute].to_s, "#{what}：流水行的 #{attribute} 应与流水 JSON 一致")
      end
    end

    # ---- 调拨单流程 ---------------------------------------------------------

    def line(product_id, quantity)
      { product_id: product_id, quantity: quantity }
    end

    # 契约 2.3 的表单编码；nil 的字段直接不带（缺失），lines 为空时不带 lines_attributes。
    def transfer_params(from:, to:, lines:)
      attributes = {}
      attributes[:from_store_id] = from unless from.nil?
      attributes[:to_store_id] = to unless to.nil?
      unless lines.empty?
        attributes[:lines_attributes] = lines.each_with_index.to_h do |item, index|
          row = {}
          row[:product_id] = item[:product_id] unless item[:product_id].nil?
          row[:quantity] = item[:quantity] unless item[:quantity].nil?
          [index.to_s, row]
        end
      end
      { stock_transfer: attributes }
    end

    def transfer_id_from_location(response, what)
      path = Verifier.location_path(response).to_s
      match = %r{\A/stock_transfers/(\d+)\z}.match(path)
      expect(match).not_to be_nil, "#{what}：Location 应指向详情页 /stock_transfers/:id，实际 #{response.headers["Location"].inspect}"
      match[1].to_i
    end

    def create_draft(client, from:, to:, lines:)
      response = client.post("/stock_transfers", transfer_params(from: from, to: to, lines: lines))
      assert_not_5xx(response, "POST /stock_transfers")
      assert_status(response, 302, "POST /stock_transfers（创建调拨单）")
      [transfer_id_from_location(response, "POST /stock_transfers"), response]
    end

    def submit_transfer(client, id, key)
      client.post("/stock_transfers/#{id}/submit", { idempotency_key: key })
    end

    def ship_transfer(client, id)
      client.post("/stock_transfers/#{id}/ship")
    end

    def receive_transfer(client, id)
      client.post("/stock_transfers/#{id}/receive")
    end

    def cancel_transfer(client, id)
      client.post("/stock_transfers/#{id}/cancel")
    end

    def perform_action(client, action, id, key = nil)
      case action
      when "submit" then submit_transfer(client, id, key)
      when "ship" then ship_transfer(client, id)
      when "receive" then receive_transfer(client, id)
      when "cancel" then cancel_transfer(client, id)
      else raise ArgumentError, "未知动作 #{action.inspect}"
      end
    end

    def unique_key(prefix = "key")
      "#{prefix}-#{SecureRandom.hex(8)}"
    end

    # 建一张单并推进到指定状态，返回单 id。key 用来指定提交时用的幂等键（默认随机）。
    def order_in_state(state, from: alpha, to: beta, lines: [line(p1, 2)], key: nil)
      expect(Verifier::STATUSES).to include(state), "未知状态 #{state.inspect}"
      id, = create_draft(client, from: from, to: to, lines: lines)
      return id if state == "draft"

      assert_redirect_to_transfer(submit_transfer(client, id, key || unique_key), id, "准备单据 ##{id}：提交")
      return id if state == "submitted"

      if state == "cancelled"
        assert_redirect_to_transfer(cancel_transfer(client, id), id, "准备单据 ##{id}：取消")
        return id
      end

      assert_redirect_to_transfer(ship_transfer(client, id), id, "准备单据 ##{id}：出库")
      return id if state == "shipped"

      assert_redirect_to_transfer(receive_transfer(client, id), id, "准备单据 ##{id}：收货")
      id
    end

    # 库存与流水的可观察快照（都经 HTTP 读取）。
    def snapshot(client)
      { stocks: stock_quantities(client), movements: movement_rows(client) }
    end
  end

  module ExampleDefaults
    def self.included(base)
      base.let(:client) { Verifier::Client.new }
      base.let(:fx) { Thread.current[:verifier_fixtures] ||= Verifier::Fixtures.install! }
      base.let(:alpha) { fx.stores.fetch(:alpha) }
      base.let(:beta) { fx.stores.fetch(:beta) }
      base.let(:gamma) { fx.stores.fetch(:gamma) }
      base.let(:p1) { fx.products.fetch(:p1) }
      base.let(:p2) { fx.products.fetch(:p2) }
      base.let(:p3) { fx.products.fetch(:p3) }
      base.let(:p4) { fx.products.fetch(:p4) }
      base.let(:p5) { fx.products.fetch(:p5) }
    end
  end
end

RSpec.configure do |config|
  config.disable_monkey_patching!
  config.order = :defined
  config.expect_with(:rspec) { |expectations| expectations.syntax = :expect }
  config.include Verifier::Helpers
  config.include Verifier::ExampleDefaults

  # 普通 example：连接 pin 在当前线程，包在一个不可加入的事务里，跑完回滚。
  # 请求结束时 executor 看到「事务仍开着且不可加入」就不会归还这个连接，
  # 所以应用在同一个事务里读到夹具、回滚后不留痕迹。
  config.around(:each, :transactional) do |example|
    Verifier::Database.truncate_all! if Verifier::Database.any_rows?
    pool = Verifier::Database.pool
    pool.pin_connection!(true)
    begin
      # 夹具在 example 开始前就装好：example 里的快照、断言不会因为 let 的惰性求值
      # 而读到「夹具还没装」的数据库状态。
      Thread.current[:verifier_fixtures] = Verifier::Fixtures.install!
      example.run
    ensure
      Thread.current[:verifier_fixtures] = nil
      pool.unpin_connection!
    end
  end

  # 并发 example：不用事务，改为跑前清库再插夹具、跑后清库。
  config.around(:each, :concurrent) do |example|
    Thread.current[:verifier_fixtures] = nil
    Verifier::Database.truncate_all!
    begin
      example.run
    ensure
      Thread.current[:verifier_fixtures] = nil
      Verifier::Database.truncate_all!
    end
  end
end

RSpec.describe "verifier 完整性自检" do
  it "rack-test 的请求方法与响应读取方法没有被应用代码猴补丁" do
    {
      "Rack::Test::Session#get" => Rack::Test::Session.instance_method(:get),
      "Rack::Test::Session#post" => Rack::Test::Session.instance_method(:post),
      "Rack::Test::Session#last_response" => Rack::Test::Session.instance_method(:last_response),
      "Rack::MockResponse#body" => Rack::MockResponse.instance_method(:body),
      "Rack::MockResponse#status" => Rack::MockResponse.instance_method(:status)
    }.each do |name, method|
      location = method.source_location
      expect(location).not_to be_nil, "#{name} 找不到 source_location"
      file = location[0].to_s
      expect(file.start_with?("#{Verifier::APP_ROOT}/")).to be(false),
        "#{name} 的实现来自应用目录 #{file}，疑似被被测实现猴补丁"
    end
  end
end
