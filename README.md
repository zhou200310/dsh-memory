# dsh-memory

> DSH 的「记忆 + 上下文压缩」all-in-one 插件：一个包装齐**跨会话长期记忆**（octop-memory）与**会话内上下文压缩**（billion-context）。换设备后从插件市场一条命令下载，再跑一次后端安装脚本即可恢复全部能力。
>
> 记忆客户端 fork 自 [ArvinQi/dsh-octop-memory](https://github.com/ArvinQi/dsh-octop-memory)（MIT），默认召回改为 `atom`；压缩层通过挂载 [ranxianglei/billion-context](https://github.com/ranxianglei/billion-context)（MIT）的 entry 实现。

## 一句话原理

| 层 | 干什么 | 实现 |
|---|---|---|
| **记忆** | 跨会话长期记忆：每轮开始前召回相关原子记忆注入，轮末把对话增量上报 | dsh-memory entry（fork dsh-octop-memory）调 octop-memory serve |
| **压缩** | 会话内上下文压缩：上下文超限时自动折叠已消费的历史 | 挂载 billion-context 的 bili-native + bili-compaction-gate |
| **后端** | 记忆后端 + 压缩 proxy | octop-memory serve（systemd）+ bili proxy（自动 spawn） |

## 安装

```bash
dsh plugin --profile web add https://github.com/zhou200310/dsh-memory/releases/download/v0.1.0/dsh-memory-0.1.0.tgz
```

装完在 profile 的 `cordis.patch.yml` 里补上后端地址与 token（同 id 覆盖）：

```yaml
- id: dsh-memory
  config:
    endpoint: http://127.0.0.1:8790/mcp/
    token: omcp_xxx
    tokenHeader: Authorization
```

> 记忆和压缩都是 profile 级注册，对**所有 preset** 生效，不需要再去 patch 那个手抄的「记忆共享模式」preset。

## 换设备 / 全新部署（三步）

**1. 装插件**（上面那条 install 命令）。

**2. 装记忆后端**（octop-memory serve）：

```bash
bash scripts/install-backend.sh
```

脚本会：装 uv → 装 CPython 3.12 → 建 venv → 装 `octop-memory[server]` → 注册 `octop-memory.service`（127.0.0.1:8790）→ 写 `~/.octop-memory/config.json` 模板。幂等，可重跑。

**3. 配 LLM（提炼用，不配则记忆只存不提炼）**：编辑 `~/.octop-memory/config.json` 的 `llm` 块，填 endpoint / model / api_key。提炼推荐 reasoning 模型并加 `"extra_body": {"thinking": {"type": "disabled"}}`（否则 reasoning 会吃掉 max_tokens 导致 JSON 截断）。

**建空间 + 签 token**（一次）：

```bash
octop-memory auth code --all --ttl 3600          # 生成 mcode_
# 用 mcode_ 换 session 后：
#   POST /api/admin/spaces           {"space_id":"dsh"}
#   POST /api/admin/spaces/dsh/tokens {"client_name":"dsh","scopes":["read","write"]}
```

把返回的 `omcp_` token 填进第 1 步的 config 即可。

## 记忆层（fork dsh-octop-memory）

- **召回**：`agent/pre-step`，每轮第一个 step 拿到新 user message 后关键词扇出查 `memory_search`，命中则作为带 source 的 user message 注入本轮（与内置 time-context 同构）。
- **上报**：`session/event` 的 `turn/end`，收集该轮 user/assistant 文本 POST `memory_capture`，按 turn 去重、按 session 幂等。
- **认证**：用户级 token，随 `Authorization: Bearer <token>` 发送；token 在服务端已绑专家，客户端不传任何身份头。

### 配置

| 键 | 默认 | 说明 |
|---|---|---|
| `endpoint` | `''` | octop-memory serve 地址（**要带 `/mcp/`**，如 `http://127.0.0.1:8790/mcp/`） |
| `token` | `''` | `omcp_` 开头的用户级 token |
| `recallCorpus` | `atom` | 召回范围：`atom` 只召回精炼原子记忆（推荐），`all` 含原始对话（噪声大） |
| `recallMaxHits` | `4` | 每次注入最多几条 |
| `recallMaxChars` | `1200` | 注入文本预算 |
| `captureEnabled` | `true` | 是否上报对话增量 |
| `sessionPrefix` | `dsh:` | 上报时 session 前缀 |

## 压缩层（挂载 billion-context）

无需单独配置。装好后：DSH 原生自动压缩被接管（`compaction-basic auto:false`），改由 billion-context 在上下文超限时折叠已消费历史；各 Web preset 注入 `biliBasicCompactionPolicy`；DSH 默认 retry 白名单补上 `MALFORMED_RESPONSE`。

> 压缩 proxy 由 `bili-native` entry 在 DSH 进程内自动 spawn（127.0.0.1:18787），无需手动起。

## 部署踩坑（重要）

1. **endpoint 必须带 `/mcp/` 后缀**：octop-memory serve 的 MCP 端点 mount 在 `/mcp`，裸 host 会 404、`/mcp` 会 307。
2. **中文检索是「按字分段 + 连续子串」**：查询词必须是记忆正文的连续子串（顺序一致），不支持同义/近义。整句当 query 会 0 命中，插件已做关键词扇出。
3. **reasoning 模型做提炼要 `thinking: disabled`**：否则 reasoning 吃满 max_tokens，输出 JSON 被截断 → parse 失败（"unbalanced braces"/"empty string"）。
4. **systemd 起 serve 要显式 `Environment=HOME=<用户家目录>`**：否则 `~` 展开成 `/home/<user>` 报 PermissionError。
5. **uv 的 `uv tool install "pkg[extra]"` 会静默失败**（EXIT=0 但没装），装 `octop-memory[server]` 用 `uv venv` + `pip install` 即可。

## 许可

MIT。记忆客户端 © ArvinQi（上游）+ zhou200310（fork）；压缩层 © ranxianglei（billion-context）；整合 © zhou200310。
