# 交付前验证记录

本文件记录交付前实际跑过的验证，供验收时核对。原始日志、契约覆盖表（契约每一条 → 断言所在位置）与变异体说明不在仓库里，可按需索取。

## 环境

Linux x86_64，Docker 29.7.1，Docker Compose v5.4.0。构建镜像时用 `--build-arg RUBYGEMS_MIRROR=<rubygems 镜像>`（验证机到 rubygems.org 约 15 KB/s；不带参数时 Dockerfile 直接用 rubygems.org）。

## 命令

```bash
git apply task/03-reference/solution.patch
cd task/02-workspace
docker compose up -d --wait
docker compose exec web bin/rails db:prepare
docker compose exec web bash /verifier/run.sh
docker compose down -v      # 清库后重跑
```

## 结果

| 对象 | 预期 | 实际（`run.sh`） |
|---|---|---|
| 参考解 | 通过 | 103 examples, 0 failures，退出码 0；连跑三轮（首轮 + 清库后两次），结果一致 |
| 参考解，容器网络设为 internal（无外网） | 通过 | 103 examples, 0 failures，退出码 0 |
| 另一份结构不同的正确实现 | 通过 | 103 examples, 0 failures，退出码 0；清库重跑两次一致 |
| 空提交（未打补丁的初始 workspace） | 失败 | 103 examples, 99 failures，退出码 1 |
| 只改测试文件（只在 `02-workspace/spec/` 加测试） | 失败 | 99 failures |
| 硬编码结果 | 失败 | 85 failures |
| 跳过状态校验 | 失败 | 13 failures |
| 出库不校验库存 | 失败 | 8 failures |
| 无幂等（同键可提交两张单） | 失败 | 6 failures |
| 不加行锁（先读后写） | 失败 | 2 failures（连跑三次都被抓到） |
| 参考解派生：去掉行锁 | 失败 | 2 failures |
| 参考解派生：跳过状态校验 | 失败 | 6 failures |
| 参考解派生：去掉幂等键唯一索引 | 失败 | 1 failure |

「internal」一行是把 compose 的默认网络设为 `internal: true`、不发布端口后跑同一条命令；容器内解析外网域名失败，`db:prepare` 与 `run.sh` 照常完成。

「另一份结构不同的正确实现」与参考解分别由两位工程师独立编写：表名与列名不同（`transfer_orders` / `transfer_items` / `inventory_ledger` / `submission_tokens`）、逻辑放在服务对象、用 `UPDATE … WHERE quantity >= ?` 扣库存、模板与路由写法不同。两者互不知道对方的实现，跑的是同一套 verifier。

## verifier 的独立性与覆盖

- verifier（`task/04-verifier/`）由未参与编写参考解的独立工程师设计，该工程师没有读过参考解的任何文件。两位工程师就契约 2.4 当时没写死的两处取法互发过一条消息；这两处随后补进了 `task/01-brief/contract.md`，verifier 只按契约断言。
- 断言只经 HTTP（rack-test）检查契约写明的可观察行为：路由、参数、状态码、页面锚点、流水字段、状态机、幂等与并发。夹具只写契约第 1 节给定的三张既有表；并发场景清库时表名从 `information_schema` 查询，不写死实现新增的表名。
- 覆盖：`stock_transfer_spec.rb` 80 个 example、`pages_spec.rb` 14 个、`regression_spec.rb` 5 个、`concurrency_spec.rb` 3 个（每个场景连做多轮）、`spec_helper.rb` 1 个完整性自检，合计 103 个。

## 运行期行为

- `run.sh` 先按 `spec/SHA256SUMS` 校验 spec 的 sha256 与文件清单，再在空库上 `db:migrate` 建测试库，把 spec 拷进容器内干净临时目录后跑 `bundle exec rspec`；退出码即 rspec 的退出码。
- 跑完不改动工作区（`db/schema.rb` 不变），测试库清空。
