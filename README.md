# 门店库存台账 · 库存调拨单与库存流水

一道可直接评测的题（B5 · Rails 单体 · 功能开发 · 中等）：任务说明、初始 workspace、参考解、verifier 四件齐全，另附来源与授权说明。

| 目录 | 内容 |
|---|---|
| `task/01-brief/` | 任务说明（`README.md`）与题面契约（`contract.md`） |
| `task/02-workspace/` | 初始 workspace：Rails 7.2 单体 + PostgreSQL 16.4，`docker compose` 一条命令起环境 |
| `task/03-reference/` | 参考解 `solution.patch`（在仓库根目录 `git apply`） |
| `task/04-verifier/` | verifier：`run.sh` 与 `spec/`（容器内 `bash /verifier/run.sh`） |
| `task/05-licenses/` | 来源与授权说明 |

## 用参考解验证一遍

```bash
git apply task/03-reference/solution.patch
cd task/02-workspace
docker compose up -d --wait
docker compose exec web bin/rails db:prepare
docker compose exec web bash /verifier/run.sh
docker compose down -v
```

`run.sh` 退出码 0 即全部通过。清库（`down -v`）后重跑，结果一致。
