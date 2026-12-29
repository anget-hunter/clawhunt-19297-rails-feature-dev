# 门店库存台账（初始 workspace）

虚构连锁便利店的内部库存系统：门店、商品、门店库存三张表，一个库存列表页。
Rails 7.2 单体 + PostgreSQL 16.4，全部跑在 docker compose 里。

## 起环境

```bash
docker compose up -d --wait            # 首次会构建镜像（构建时联网装 Gemfile.lock 里的依赖）
docker compose exec web bin/rails db:prepare
```

浏览器打开 <http://localhost:3000/stocks>。

- 源码目录 bind mount 到容器 `/app`，改代码立即生效；
- `../04-verifier` 只读挂到 `/verifier`；
- 运行期与 verifier 都不需要外网。

## 常用命令

```bash
docker compose exec web bin/rails db:prepare      # 建库 + 迁移 + 种子
docker compose exec web bash /verifier/run.sh     # 跑验收 verifier
docker compose down -v                            # 清库（含数据卷）
```

## 目录

```
app/controllers/application_controller.rb
app/controllers/stocks_controller.rb      库存列表（HTML + JSON）
app/models/store.rb  product.rb  stock_level.rb
app/views/layouts/application.html.erb
app/views/stocks/index.html.erb
config/                                   Rails 配置（database.yml 读 PGHOST / PGUSER / PGPASSWORD）
db/migrate/                               三张既有表的迁移
db/seeds.rb                               虚构种子数据（题面的一部分，不要改）
public/app.css
Dockerfile  docker-compose.yml  Gemfile  Gemfile.lock
```

## 可选：构建时换镜像源

rubygems.org 慢的时候，构建镜像可以传一个 rubygems 镜像（默认不传，直接用 rubygems.org）：

```bash
docker compose build --build-arg RUBYGEMS_MIRROR=https://mirrors.tuna.tsinghua.edu.cn/rubygems
```
