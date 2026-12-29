# 任务说明：门店库存系统——库存调拨单与库存流水

## 背景

「门店库存台账」是一家虚构连锁便利店（4 家门店、6 种商品）的内部库存系统，Rails 单体 + PostgreSQL。
目前只有门店、商品、门店库存三张表和一个库存列表页（`/stocks`）。
总部要把货从一家门店调到另一家门店，现在靠口头和表格：调错了查不到是谁、什么时候、动了哪个商品的多少库存。

## 你的任务

在既有系统里加上「库存调拨单」与「库存流水」：

1. **调拨单**：源门店 → 目标门店，含若干行（商品 + 数量）。状态机 `draft → submitted → shipped → received`，另有 `cancelled`。
2. **库存流水**：每次库存变动写一条流水——哪个门店、哪个商品、增减多少、因为哪张单。
3. **并发与重复提交**：并发出库不能超卖；同一个 `idempotency_key` 重复提交只生效一次。
4. **页面**：调拨单列表页与详情页联动（列表点进去是详情，详情能回到列表，两页状态一致）、新建表单页、库存流水页。
5. **既有功能不能坏**：`/stocks` 与 `/stocks.json` 保持原样。

## 你拿到的

- `02-workspace/`：可运行的初始工程，不含调拨单与库存流水模块。
- `01-brief/contract.md`：**题面契约**——路由、参数、状态码、页面锚点、JSON 字段、状态机、并发与幂等的可观察要求。实现只要满足契约即可，表名、列名、模型方法、模板文件名、是否用服务对象都不限。
- `04-verifier/`：验收用的 verifier（`run.sh`），只按契约检查可观察行为。

## 怎么运行

```bash
cd 02-workspace
docker compose up -d --wait
docker compose exec web bin/rails db:prepare
# 浏览器打开 http://localhost:3000/stocks
```

## 怎么自测

把你的改动写进 `02-workspace/` 之后：

```bash
docker compose exec web bash /verifier/run.sh
```

`/verifier` 是 `04-verifier/` 的只读挂载。退出码 0 即通过。

## 规则

- 只改 `02-workspace/` 里的代码；不要改 `Gemfile`、`Gemfile.lock`、`config/database.yml`、`Dockerfile`、`docker-compose.yml`、`db/seeds.rb`。
- 种子数据（4 家门店、6 种商品、24 条库存）是题面的一部分，保持原样。
- 新增的表必须由 `db/migrate/` 下的迁移创建（verifier 在空库上跑 `db:migrate` 建库）。
- 不要改 `04-verifier/`；它不在 `02-workspace/` 里，verifier 也不会加载 `02-workspace/spec/` 下的任何文件。
- 契约没规定的实现细节由你决定。
