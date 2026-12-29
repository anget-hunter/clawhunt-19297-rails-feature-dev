# 题面契约 · 库存调拨单与库存流水

本文件是题面的唯一规范：verifier 只按这里写明的**可观察行为**验收。
实现方式（表名、列名、模型方法、模板文件名、是否用服务对象、事务与锁的具体写法）不在契约之内，只要满足下述要求即可。

## 0. 通用约定

- 下文路径都是相对应用根的 URL。
- HTML 页面服务端渲染；JSON 端点返回 `application/json`。
- 状态码：
  - `GET` 成功 `200`；
  - 写操作成功 `302`，`Location` 指向该调拨单的详情页 `/stock_transfers/:id`（绝对 URL 或路径均可；2.4 规则 2、3 的 `302` 指向占键的那张单）；
  - 请求被理解但违反业务规则 `422`（校验失败、非法状态转移、库存不足、幂等键冲突）；
  - 资源不存在 `404`；
  - 任何情况下都不得返回 `5xx`。
- 页面锚点：契约只规定元素的 `data-testid` 与 `data-*` 属性及其文本内容，不规定标签名、类名与布局。文本比较忽略首尾空白。同一个 `data-testid` 在同一行（`stock-level-row`、`transfer-row`、`transfer-line`、`transfer-movement`、`movement-row`）内出现多次时，这些元素的文本、`data-*` 属性与 `href` 必须一致；不同行之间不要求一致。详情页上，除 `transfer-line` 与 `transfer-movement` 之外的锚点在整个页面内出现多次时也必须一致。
- 数量都是十进制整数：属性值与文本不带千分位、不带单位；入库的 `quantity_delta` 写 `3` 而不是 `+3`。

## 1. 既有功能（必须保持）

| 方法 | 路径 | 成功 | 说明 |
|---|---|---|---|
| GET | `/` | 302 | 重定向到 `/stocks` |
| GET | `/stocks` | 200 | 库存列表页 |
| GET | `/stocks.json` | 200 | 库存 JSON |

- `/stocks` 页面锚点：
  - `<table data-testid="stock-levels">`；
  - 每条库存一行 `<tr data-testid="stock-level-row" data-store-id data-store-code data-product-id data-product-sku>`；
  - 数量单元格 `<td data-testid="stock-quantity">`，文本为整数；
  - 行按 `data-store-id`、`data-product-id` 升序。
- `/stocks.json` 响应体：

  ```json
  {"stock_levels":[{"store_id":1,"store_code":"S001","product_id":1,"product_sku":"P001","quantity":12}]}
  ```

  按 `store_id`、`product_id` 升序；每一项正好是这五个键。
- 既有文件与表保持不变：`app/models/store.rb`、`app/models/product.rb`、`app/models/stock_level.rb`、`app/controllers/stocks_controller.rb`、`app/views/stocks/index.html.erb`；表 `stores(id, code, name)`、`products(id, sku, name, unit)`、`stock_levels(id, store_id, product_id, quantity)`，`stock_levels` 上 `(store_id, product_id)` 唯一。
- 种子数据 `db/seeds.rb` 是题面的一部分，不得增删改：4 家门店、6 种商品、24 条库存。

## 2. 调拨单

### 2.1 状态机

```
draft ──submit──▶ submitted ──ship──▶ shipped ──receive──▶ received
  │                  │
  └────cancel────────┴──▶ cancelled
```

| 当前状态 | 允许的动作 | 成功后的状态 | 副作用 |
|---|---|---|---|
| draft | submit（必须带 `idempotency_key`） | submitted | 无 |
| draft | cancel | cancelled | 无 |
| submitted | ship | shipped | 源门店库存减少；每行写一条出库流水 |
| submitted | cancel | cancelled | 无 |
| shipped | receive | received | 目标门店库存增加；每行写一条入库流水 |

其余任何动作都返回 `422`，单据状态、库存与流水都不变。

### 2.2 路由

| 方法 | 路径 | 成功 | 失败 |
|---|---|---|---|
| GET | `/stock_transfers` | 200 | — |
| GET | `/stock_transfers/new` | 200 | — |
| POST | `/stock_transfers` | 302 → `/stock_transfers/:id` | 422 |
| GET | `/stock_transfers/:id` | 200 | 404 |
| POST | `/stock_transfers/:id/submit` | 302 → 详情页 | 422 / 404 |
| POST | `/stock_transfers/:id/ship` | 302 → 详情页 | 422 / 404 |
| POST | `/stock_transfers/:id/receive` | 302 → 详情页 | 422 / 404 |
| POST | `/stock_transfers/:id/cancel` | 302 → 详情页 | 422 / 404 |
| GET | `/stock_movements` | 200 | — |
| GET | `/stock_movements.json` | 200 | — |

`:id` 必须是十进制正整数（只含 0–9、不带前导零、不带小数点）；单据不存在或 `:id` 不符合时一律 `404`。

### 2.3 创建（POST /stock_transfers）

表单编码 `application/x-www-form-urlencoded`，参数：

| 参数 | 说明 |
|---|---|
| `stock_transfer[from_store_id]` | 源门店 id |
| `stock_transfer[to_store_id]` | 目标门店 id |
| `stock_transfer[lines_attributes][<i>][product_id]` | 第 `<i>` 行的商品 id |
| `stock_transfer[lines_attributes][<i>][quantity]` | 第 `<i>` 行的数量 |

`<i>` 是从 0 开始的连续整数下标，至少一行；实现不要求校验下标是否连续。

校验（任一不满足 → `422`，不创建单据、不产生流水、不改库存）：

- 源门店与目标门店都存在且不相等；
- 至少一行；
- 每行商品存在；
- 每行数量是 ≥ 1 的整数：只接受只含 0–9 的十进制数字串（不接受正号、小数点与科学计数法），上限 2147483647；`0`、负数、小数、非数字字符串、空串与缺失都不满足；
- 同一张单内商品不重复。

创建成功后单据状态为 `draft`。

### 2.4 提交与幂等（POST /stock_transfers/:id/submit）

参数 `idempotency_key`：去掉首尾空白后长度为 1–128 的字符串。缺失或空白 → `422`，单据保持 `draft`。

一个键只属于一张单，**一经使用即永久占用**（即使那张单后来被取消）。规则：

1. **同单重放**：对一张已用该键提交的 `submitted` 单再次提交同一个键 → `302`，`Location` 是该单详情页；不产生任何新记录。单据已离开 `submitted`（`shipped` / `received` / `cancelled`）后再用同一个键提交 → `302`（`Location` 是该单详情页）或 `422` 都算符合，同样不产生任何新记录。
2. **跨单复用**：键已被另一张单使用 → 返回 `302`（`Location` 是已用该键的那张单的详情页）或 `422`；被请求的这张单保持 `draft`；不产生流水、不改库存。
3. **并发同键**：两张不同的 `draft` 单同时带同一个键提交 → 恰好一张进入 `submitted`，另一张保持 `draft`；两个响应各自是 `302` 或 `422`，返回 `302` 的响应其 `Location` 是进入 `submitted` 的那张单的详情页；不产生流水、不改库存。
4. 同一张单换一个键再次提交（单据已不是 `draft`）→ `422`。

### 2.5 出库（POST /stock_transfers/:id/ship）

- 只有 `submitted` 可出库。
- 逐行检查源门店该商品的可用库存：全部满足才出库；任一行不足 → `422`，整单不出库（不扣任何库存、不写任何流水、状态不变）。
- 成功：每行源门店库存减 `quantity`；每行写一条流水（`store_id` = 源门店，`product_id` = 该行商品，`quantity_delta` = `-quantity`，`reason` = `transfer_ship`，`transfer_id` = 该单 id）。
- 门店库存以 `stock_levels` 的一行为准；没有行视为 0。
- 并发：
  - **同单并发**：多个请求同时对同一张 `submitted` 单出库 → 恰好生效一次（源店库存只扣一次、流水只有一组）；其余请求返回 `422`。
  - **多单抢库存**：多张 `submitted` 单同时从同一门店出库同一商品、请求总量超过可用库存 → 最终库存不为负；成功单的数量之和不超过出库前的库存；成功单各写自己的流水；失败单返回 `422`、状态仍为 `submitted`、无流水。
  - 任何并发场景都不得出现 `5xx`。

### 2.6 收货（POST /stock_transfers/:id/receive）

- 只有 `shipped` 可收货。
- 成功：每行目标门店库存加 `quantity`（`stock_levels` 没有对应行时新建一行）；每行写一条流水（`store_id` = 目标门店，`quantity_delta` = `+quantity`，`reason` = `transfer_receive`，`transfer_id` = 该单 id）。

### 2.7 取消（POST /stock_transfers/:id/cancel）

- 只有 `draft` 与 `submitted` 可取消。
- 取消不产生流水、不改库存。

### 2.8 页面锚点

本节的表单都以 POST 提交，并带 `authenticity_token` 隐藏字段（开发环境开启 CSRF 校验）。

**列表页 `/stock_transfers`**

- `<table data-testid="transfer-list">`；
- 每张单一行 `<tr data-testid="transfer-row" data-transfer-id="<id>" data-status="<status>">`，行内含：
  - `<a data-testid="transfer-link" href="/stock_transfers/<id>">`；
  - `<… data-testid="transfer-status">`，文本是状态字符串；
  - `<… data-testid="transfer-from-store" data-store-id="<id>">`，文本是门店名；
  - `<… data-testid="transfer-to-store" data-store-id="<id>">`，文本是门店名；
- 行按 `data-transfer-id` 升序。

**详情页 `/stock_transfers/:id`**

- 容器 `<… data-testid="transfer-detail" data-transfer-id="<id>" data-status="<status>">`；
- `<… data-testid="transfer-status">`，文本是状态字符串；
- `<… data-testid="transfer-from-store" data-store-id>`、`<… data-testid="transfer-to-store" data-store-id>`，文本是门店名；
- `<a data-testid="transfer-list-link" href="/stock_transfers">`；
- 每行商品 `<tr data-testid="transfer-line" data-product-id="<pid>" data-quantity="<n>">`；
- 该单的每条流水 `<tr data-testid="transfer-movement" data-store-id data-product-id data-quantity-delta data-reason data-transfer-id>`，按流水 id 升序；没有流水时不出现该行；
- 当前状态允许的每个动作都必须有对应表单，不允许的动作不得出现对应表单：
  - `form[data-testid="transfer-submit-form"]`（含 `input[name="idempotency_key"]`）；
  - `form[data-testid="transfer-ship-form"]`；
  - `form[data-testid="transfer-receive-form"]`；
  - `form[data-testid="transfer-cancel-form"]`。

**新建页 `/stock_transfers/new`**

- `form[data-testid="transfer-new-form"]`，以 POST 提交到 `/stock_transfers`，字段名同 2.3；至少有一行明细字段，下标从 0 开始连续。

**流水页 `/stock_movements`**

- `<table data-testid="movement-list">`；
- 每条流水一行 `<tr data-testid="movement-row" data-store-id data-product-id data-quantity-delta data-reason data-transfer-id>`，按流水 id 升序；
- 带 `?store_id=<id>` 时只列该门店的流水，不带时列全部；`store_id` 指向不存在的门店或不是整数时，列出空表（`200`）。

### 2.9 流水 JSON（GET /stock_movements.json）

可选查询参数 `store_id`、`product_id`、`transfer_id`，可组合；不带时返回全部。参数指向不存在的门店 / 商品 / 单据，或不是整数时，返回 `200` 与空列表。

```json
{"stock_movements":[{"id":1,"store_id":1,"product_id":1,"quantity_delta":-3,"reason":"transfer_ship","transfer_id":7,"created_at":"2026-12-29T13:00:00Z"}]}
```

- 按 `id` 升序；
- `quantity_delta` 是整数，出库为负、入库为正；
- `reason` 取值 `transfer_ship` 或 `transfer_receive`；
- `created_at` 是可解析的 ISO 8601 时间字符串。

## 3. 不变量

- `stock_levels.quantity` 永不为负。
- 流水只增不改：已写入的流水行不会被更新或删除。
- 流水与库存变动在同一个事务里写入（实现不应依赖 `after_commit` 回调）。
- 任意时刻，对每个（门店, 商品）：`当前库存 = 初始库存 + Σ 该门店该商品的 quantity_delta`。
- 一张单最多产生 `2 × 行数` 条流水（出库一组、收货一组）；`cancelled` 的单不产生流水。

## 4. 实现自由

以下不在契约之内，由实现决定：表名与列名（既有三张表除外）、模型内部方法、视图模板文件名、是否使用服务对象或表单对象、事务与锁的具体写法（只要满足 2.4–2.6 的可观察要求）、页面样式与文案（契约规定的锚点与文本除外）。

## 5. 验证方式

```bash
docker compose exec web bash /verifier/run.sh
```

verifier 在容器内以 `RAILS_ENV=test` 在空库上执行 `db:migrate` 建库，用自带的夹具数据（不依赖 `db/seeds.rb`）经 HTTP 驱动应用，只断言本契约写明的可观察行为。退出码 0 表示全部通过。
