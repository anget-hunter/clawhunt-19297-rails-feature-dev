require_relative "boot"

require "rails"
require "active_model/railtie"
require "active_record/railtie"
require "action_controller/railtie"
require "action_view/railtie"

module StockLedger
  class Application < Rails::Application
    config.load_defaults 7.2

    config.eager_load = false

    # 不需要 SQL 注释与 schema cache；关掉后跑迁移不会在源码目录里生成额外文件
    config.active_record.query_log_tags_enabled = false
    config.active_record.use_schema_cache_dump = false
  end
end
