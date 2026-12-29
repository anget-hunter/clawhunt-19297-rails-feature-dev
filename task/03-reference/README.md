# 参考解 · 库存调拨单与库存流水

入口：`solution.patch`，在**仓库根目录** `git apply`（不是 `task/02-workspace/` 里）。

## 怎么应用

```bash
# 仓库根目录
git apply --check task/03-reference/solution.patch   # 干跑，确认能打上
git apply task/03-reference/solution.patch           # 打补丁

cd task/02-workspace
docker compose up -d --wait
docker compose exec web bin/rails db:prepare
docker compose exec web bash /verifier/run.sh        # 验收（verifier 由独立工程师编写）
```

补丁只改 `task/02-workspace/`：不含绝对路径、不含二进制、不含文件模式变更。在干净检出上
`git apply --check` 与 `git apply` 都通过，打完后 `git status` 只出现 `task/02-workspace/` 下的改动。
没有改动 `Gemfile`、`Gemfile.lock`、`config/database.yml`、`Dockerfile`、`docker-compose.yml`、
`db/seeds.rb`，也没有改动既有模型、`stocks_controller.rb` 与 `stocks/index.html.erb`。

## 补丁包含哪些文件（16 个，+935 / −1）

| 文件 | 说明 |
|---|---|
| `db/migrate/20261229000001_create_stock_transfers.rb` | 调拨单迁移 |
| `db/migrate/20261229000002_create_stock_transfer_lines.rb` | 调拨单明细迁移 |
| `db/migrate/20261229000003_create_stock_movements.rb` | 库存流水迁移 |
| `db/schema.rb` | 迁移后的 schema |
| `app/models/stock_transfer.rb` | 调拨单模型 |
| `app/models/stock_transfer_line.rb` | 调拨单明细模型 |
| `app/models/stock_movement.rb` | 库存流水模型 |
| `app/models/transfer_rule_violation.rb` | 异常类型（业务规则违反） |
| `app/models/idempotent_replay.rb` | 异常类型（幂等键已被占用） |
| `app/controllers/stock_transfers_controller.rb` | 调拨单控制器 |
| `app/controllers/stock_movements_controller.rb` | 库存流水控制器 |
| `app/views/stock_transfers/index.html.erb` | 调拨单列表页 |
| `app/views/stock_transfers/show.html.erb` | 调拨单详情页 |
| `app/views/stock_transfers/new.html.erb` | 调拨单新建页 |
| `app/views/stock_movements/index.html.erb` | 库存流水页 |
| `config/routes.rb` | 路由 |

## 对应契约条目

| 契约 | 补丁里对应的部分 |
|---|---|
| 0 状态码与「任何情况下都不得 5xx」 | 两个控制器 |
| 1 既有功能保持不变 | 补丁不涉及既有模型、库存控制器、库存视图与种子数据 |
| 2.1 状态机 | 调拨单模型 |
| 2.2 路由 | `config/routes.rb` |
| 2.3 创建与校验 | 调拨单模型、三份迁移 |
| 2.4 提交与幂等 | 调拨单模型、调拨单迁移 |
| 2.5 出库 | 调拨单模型、库存流水迁移 |
| 2.6 收货 | 调拨单模型、库存流水迁移 |
| 2.7 取消 | 调拨单模型 |
| 2.8 页面锚点 | 四个视图 |
| 2.9 流水 JSON | 库存流水控制器 |
| 3 不变量 | 调拨单模型、三份迁移 |
