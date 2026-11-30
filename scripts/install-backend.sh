#!/usr/bin/env bash
# dsh-memory 后端安装器：装 octop-memory serve（跨会话记忆后端）并注册成 systemd 服务。
#
# 用法：
#   bash scripts/install-backend.sh                 # 以当前用户装 + 起服务
#   TARGET_USER=Harness bash scripts/install-backend.sh
#   SKIP_SYSTEMD=1 bash scripts/install-backend.sh  # 只装 Python 后端，不碰 systemd
#
# 幂等：可重复跑，已装会跳过/覆盖。换设备后跑一次即恢复记忆后端。
set -euo pipefail

TARGET_USER="${TARGET_USER:-$(id -un)}"
TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
[ -n "$TARGET_HOME" ] || { echo "ERROR: user $TARGET_USER not found" >&2; exit 1; }

VENV="$TARGET_HOME/.local/octop-memory-venv"
LOCAL_BIN="$TARGET_HOME/.local/bin"
PORT="${OCTOP_MEMORY_PORT:-8790}"

echo "==> dsh-memory backend installer (user=$TARGET_USER, home=$TARGET_HOME)"

# 1. uv ----------------------------------------------------------------
if command -v uv >/dev/null 2>&1; then
  echo "==> uv found: $(uv --version)"
else
  echo "==> installing uv ..."
  curl -fsSL https://astral.sh/uv/install.sh | sh
fi
export PATH="$LOCAL_BIN:$PATH"
command -v uv >/dev/null 2>&1 || { echo "ERROR: uv install failed" >&2; exit 1; }

# 2. Python 3.12 -------------------------------------------------------
echo "==> ensuring CPython 3.12 ..."
uv python install 3.12

# 3. venv + octop-memory[server] --------------------------------------
if [ -x "$VENV/bin/octop-memory" ]; then
  echo "==> venv exists at $VENV, (re)installing octop-memory[server] ..."
else
  echo "==> creating venv $VENV ..."
  uv venv "$VENV" --python 3.12
fi
"$VENV/bin/pip" install --no-cache-dir "octop-memory[server]"

"$VENV/bin/octop-memory" --version

# 4. systemd -----------------------------------------------------------
if [ "${SKIP_SYSTEMD:-0}" = "1" ]; then
  echo "==> SKIP_SYSTEMD=1, not touching systemd."
  exit 0
fi

UNIT_SRC="$TARGET_HOME/.octop-memory/octop-memory.service"
mkdir -p "$TARGET_HOME/.octop-memory"
cat > "$UNIT_SRC" <<EOF
[Unit]
Description=Octop Memory MCP + admin HTTP service (dsh-memory backend)
After=network.target

[Service]
Type=simple
User=$TARGET_USER
Group=$TARGET_USER
Environment=HOME=$TARGET_HOME
ExecStart=$VENV/bin/octop-memory serve --host 127.0.0.1 --port $PORT
Restart=on-failure
RestartSec=5
WorkingDirectory=$TARGET_HOME

[Install]
WantedBy=multi-user.target
EOF
echo "==> unit written to $UNIT_SRC"

if command -v sudo >/dev/null 2>&1; then
  sudo cp "$UNIT_SRC" /etc/systemd/system/octop-memory.service
  sudo systemctl daemon-reload
  sudo systemctl enable --now octop-memory.service
  sudo systemctl is-active octop-memory.service
else
  echo "==> sudo not available; run manually:"
  echo "    cp $UNIT_SRC /etc/systemd/system/octop-memory.service"
  echo "    systemctl daemon-reload && systemctl enable --now octop-memory.service"
fi

# 5. config 模板（若不存在）--------------------------------------------
CONFIG="$TARGET_HOME/.octop-memory/config.json"
if [ ! -f "$CONFIG" ]; then
  echo "==> writing default config template to $CONFIG (llm endpoint left empty — fill it or export OCTOPMEMORY_LLM_API_KEY)"
  cat > "$CONFIG" <<'EOF'
{
  "llm": {
    "endpoint": "",
    "model": "deepseek-v4.1-flash",
    "model_heavy": "deepseek-v4.1-flash",
    "api_key": "",
    "extra_body": { "thinking": { "type": "disabled" } }
  },
  "extraction": {
    "max_tokens": 4096,
    "keep_rules": "值得保留为长期记忆的信息：①关于用户「鱼片」的稳定事实与偏好（设备、账号、习惯、作息、性格、喜好）；②用户明确做出的决策、承诺与计划；③用户下达的长期规矩或约定；④未完成、需将来跟进的事项。只记录跨会话仍成立的内容。",
    "skip_rules": "忽略以下信息：①助手自身的工作过程、调试步骤、代码实现细节、系统配置改动；②一次性任务执行的中间过程；③寒暄闲聊、无信息量对话；④纯技术排查过程。"
  }
}
EOF
  chmod 600 "$CONFIG"
fi

echo "==> done. health:"
curl -s "http://127.0.0.1:$PORT/healthz" && echo
