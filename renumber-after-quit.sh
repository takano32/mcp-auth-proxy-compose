#!/usr/bin/env bash
# 番号の帯（共用 01〜79、坂本さん 80〜89、六世 90〜99）への付け替えのうち、六世の本流の /quit の後でしかできない残り。
#
#   六世の MCP サーバー（skills/mcp-serve/server.py）は本流の claude の子で、新しい番号 10790 で待つのは
#   /quit で起き直したあと。それまで 10701 を持っているので、gateway を 10701 に移せない。
#   六世の入口 sigbit が 10301 を持っているので、chrome の入口も 10301 に移せない。
#
# やること（どれも冪等。済んでいる段は何もしない。どこかで失敗したら止まる）:
#   1. 10790 で六世の MCP サーバーが待つのを待つ（WAIT 秒まで。/quit の前に nohup で起こしておいてもよい）
#   2. 六世の入口 sigbit を 10390 → 上流 10790 で起こし直す（10301 が空く）
#   3. 10701 から六世の古いサーバーが居なくなるのを待ち、ブラウザの gateway を 10701 で起こし直す
#   4. chrome の入口 sigbit を 10301 → 上流 10701 で起こし直す
#   5. Caddy の nilkani06.no32.tk を 10390、chrome.no32.tk を 10301 へ（Caddyfile は中身だけ書き換える。inode を変えない）、validate して reload
#   6. 六世の ~/.claude.json の chrome-devtools（user スコープ）を HTTP 型 10701 に（違っていれば書く。効くのは次の起動か /mcp）
#   7. 坂本さんの config.yaml の chrome-devtools を HTTP 型 10701 に（違っていれば書き、enabled を false→true で読み直させる）
#   8. 確かめる：外から3つのホスト名の /mcp が 401（未ログイン）で、resource_metadata が同じホスト名
#
# 秘密（CHROME_AGENT_MCP_TOKEN）は ~/opt/chrome-devtools-mcp-compose/.env から読み、出力しない。
# systemctl と sudo は使わない。
set -euo pipefail

WAIT="${WAIT:-900}"
AUTH_DIR="$HOME/opt/mcp-auth-proxy-compose"
CHROME_DIR="$HOME/opt/chrome-devtools-mcp-compose"
CADDY_DIR="$HOME/opt/caddy-compose"
ZZ_DIR="$HOME/zerozari00"

log() { printf '[%s] %s\n' "$(date -u +%H:%M:%S)" "$*"; }
die() { log "止める: $*"; exit 1; }

# 127.0.0.1:<port> で待っているか
listening() { ss -ltnH "( sport = :$1 )" | grep -q "127.0.0.1:$1 "; }
# 127.0.0.1:<port> を持っているプロセス名（docker の公開ポートは空）
owner() { ss -ltnpH "( sport = :$1 )" 2>/dev/null | sed -n 's/.*users:(("\([^"]*\)".*/\1/p' | head -1; }
wait_listen() { local p=$1 t=${2:-60} i; for ((i = 0; i < t; i++)); do listening "$p" && return 0; sleep 1; done; return 1; }
wait_free() { local p=$1 t=${2:-60} i; for ((i = 0; i < t; i++)); do listening "$p" || return 0; sleep 1; done; return 1; }
code() { curl -s -o /dev/null -w '%{http_code}' -m 15 -X POST "$1"; }

# ---- 1. 六世の MCP サーバーが 10790 で待つ ----
log "1. 10790（六世の MCP サーバー）を待つ（最大 ${WAIT} 秒）"
wait_listen 10790 "$WAIT" || die "10790 が開かない。本流が /quit で起き直したか、logs/mcp-serve.jsonl の最後の start を見る"
[[ "$(owner 10790)" == python3 ]] || die "10790 を持っているのが python3 でない（$(owner 10790)）"
[[ "$(code http://127.0.0.1:10790/mcp)" == 401 ]] || die "10790 の /mcp が鍵なしで 401 を返さない"
log "   10790 ok"

# ---- 2. 六世の入口 sigbit 10390 → 10790 ----
log "2. 六世の入口 sigbit を 10390 で起こす"
(cd "$AUTH_DIR" && docker compose up -d --no-deps mcp-auth-proxy-nilkani06)
wait_listen 10390 60 || die "10390 が開かない（docker logs mcp-auth-proxy-nilkani06）"
[[ "$(code http://127.0.0.1:10390/mcp)" == 401 ]] || die "10390 の /mcp が 401 でない"
log "   10390 ok"

# ---- 3. gateway を 10701 で ----
log "3. 10701 から六世の古いサーバーが居なくなるのを待つ"
for ((i = 0; i < 120; i++)); do [[ "$(owner 10701)" == python3 ]] || break; sleep 1; done
[[ "$(owner 10701)" == python3 ]] && die "10701 をまだ python3 が持っている（古い六世の MCP サーバー？ ss -ltnp | grep 10701）"
if listening 10701 && curl -sf -m 5 http://127.0.0.1:10701/healthz >/dev/null; then
  log "   gateway はもう 10701 で待っている"
else
  log "   gateway を 10701 で起こし直す"
  (cd "$CHROME_DIR" && docker compose --profile http up -d --no-deps gateway)
  wait_listen 10701 90 || die "10701 が開かない（docker logs chrome-devtools-mcp-gateway）"
  for ((i = 0; i < 60; i++)); do curl -sf -m 5 http://127.0.0.1:10701/healthz >/dev/null && break; sleep 1; done
  curl -sf -m 5 http://127.0.0.1:10701/healthz >/dev/null || die "10701 の /healthz が答えない"
fi
wait_free 10703 30 || die "10703 がまだ開いている"
log "   10701 ok（10703 は閉じた）"

# ---- 4. chrome の入口 sigbit 10301 → 10701 ----
log "4. chrome の入口 sigbit を 10301 で起こす"
wait_free 10301 30 || [[ -z "$(owner 10301)" || "$(docker inspect -f '{{.Config.Env}}' mcp-auth-proxy-chrome 2>/dev/null)" == *LISTEN=127.0.0.1:10301* ]] \
  || die "10301 がまだ六世の入口に使われている"
(cd "$AUTH_DIR" && docker compose up -d --no-deps mcp-auth-proxy-chrome)
wait_listen 10301 60 || die "10301 が開かない（docker logs mcp-auth-proxy-chrome）"
wait_free 10303 30 || die "10303 がまだ開いている"
[[ "$(code http://127.0.0.1:10301/mcp)" == 401 ]] || die "10301 の /mcp が 401 でない"
iss=$(curl -s -m 5 http://127.0.0.1:10301/.well-known/oauth-authorization-server | python3 -c 'import json,sys;print(json.load(sys.stdin)["issuer"])')
[[ "$iss" == https://chrome.no32.tk/ ]] || die "10301 の issuer が chrome.no32.tk でない（$iss）"
log "   10301 ok（issuer $iss）"

# ---- 5. Caddy ----
log "5. Caddyfile の番号を直す"
changed=$(python3 - "$CADDY_DIR/Caddyfile" <<'PY'
import sys
p = sys.argv[1]
t = open(p, encoding="utf-8").read()
out, depth, head = [], 0, None
for line in t.split("\n"):
    s = line.strip()
    if depth == 0 and s.endswith("{") and not s.startswith("#"):
        head = s
    if depth == 0 and s.startswith("#"):
        line = line.replace("sigbit 127.0.0.1:10303 → ~/opt/chrome-devtools-mcp-compose の gateway 127.0.0.1:10703",
                            "sigbit 127.0.0.1:10301 → ~/opt/chrome-devtools-mcp-compose の gateway 127.0.0.1:10701")
    elif head and head.startswith("nilkani06.no32.tk"):
        line = line.replace("reverse_proxy 127.0.0.1:10301", "reverse_proxy 127.0.0.1:10390")
    elif head and head.startswith("chrome.no32.tk"):
        line = line.replace("reverse_proxy 127.0.0.1:10303", "reverse_proxy 127.0.0.1:10301")
    depth += line.count("{") - line.count("}")
    if depth == 0:
        head = None
    out.append(line)
n = "\n".join(out)
if n != t:
    with open(p, "r+", encoding="utf-8") as f:  # 中身だけ書き換える（bind mount の inode を保つ）
        f.seek(0); f.write(n); f.truncate()
    print("changed")
else:
    print("same")
PY
)
(cd "$CADDY_DIR" && docker compose exec -T caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null 2>&1) \
  || die "Caddyfile の validate が通らない（控えは手で戻す）"
if [[ "$changed" == changed ]]; then
  (cd "$CADDY_DIR" && docker compose exec -T -w /etc/caddy caddy caddy reload >/dev/null 2>&1) || die "caddy reload に失敗"
  log "   書き換えて reload した"
else
  log "   もう新しい番号だった"
fi

# ---- 6. 六世の chrome-devtools の登録 ----
log "6. 六世の ~/.claude.json の chrome-devtools を確かめる"
python3 - "$CHROME_DIR/.env" <<'PY'
import json, os, sys, tempfile
tok = None
for l in open(sys.argv[1], encoding="utf-8"):
    if l.startswith("CHROME_AGENT_MCP_TOKEN="):
        tok = l.split("=", 1)[1].strip().strip("\"'")
if not tok:
    sys.exit("CHROME_AGENT_MCP_TOKEN が読めない")
p = os.path.expanduser("~/.claude.json")
d = json.load(open(p, encoding="utf-8"))
want = {"type": "http", "url": "http://127.0.0.1:10701/mcp",
        "headers": {"Authorization": "Bearer " + tok, "X-Forwarded-Email": "nilkani06@no32.tk"}}
if d.get("mcpServers", {}).get("chrome-devtools") == want:
    print("   もう新しい登録だった")
    sys.exit(0)
d.setdefault("mcpServers", {})["chrome-devtools"] = want
st = os.stat(p)
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(p), prefix=".claude.json.")
with os.fdopen(fd, "w", encoding="utf-8") as f:
    json.dump(d, f, ensure_ascii=False, indent=2)
os.chmod(tmp, st.st_mode & 0o777)
os.replace(tmp, p)
print("   書き換えた（効くのは次の起動か /mcp の Reconnect）")
PY

# ---- 7. 坂本さんの chrome-devtools の登録 ----
log "7. 坂本さんの config.yaml の chrome-devtools を確かめる"
(
  cd "$ZZ_DIR"
  export HOME="$ZZ_DIR/.home" PATH="$ZZ_DIR/.home/.local/bin:/home/takano32/.bun/bin:$PATH"
  unset HERMES_HOME
  tok=$(python3 -c '
import sys
for l in open(sys.argv[1], encoding="utf-8"):
    if l.startswith("CHROME_AGENT_MCP_TOKEN="):
        print(l.split("=", 1)[1].strip().strip("\"\x27")); break' "$CHROME_DIR/.env")
  [[ -n "$tok" ]] || { echo "CHROME_AGENT_MCP_TOKEN が読めない" >&2; exit 1; }
  cur_url=$(hermes config get mcp_servers.chrome-devtools.url 2>/dev/null | tail -1 || true)
  cur_mail=$(hermes config get mcp_servers.chrome-devtools.headers.X-Forwarded-Email 2>/dev/null | tail -1 || true)
  cur_cmd=$(hermes config get mcp_servers.chrome-devtools.command 2>/dev/null | tail -1 || true)
  if [[ "$cur_url" == http://127.0.0.1:10701/mcp && "$cur_mail" == zerozari00@no32.tk && "$cur_cmd" != */bunx ]]; then
    log "   もう新しい登録だった"
    exit 0
  fi
  hermes config set mcp_servers.chrome-devtools.enabled false >/dev/null 2>&1
  log "   enabled=false にした。gateway が外すのを 40 秒待つ"
  sleep 40
  hermes config unset mcp_servers.chrome-devtools.command >/dev/null 2>&1 || true
  hermes config unset mcp_servers.chrome-devtools.args >/dev/null 2>&1 || true
  hermes config set mcp_servers.chrome-devtools.url http://127.0.0.1:10701/mcp >/dev/null 2>&1
  hermes config set mcp_servers.chrome-devtools.headers.Authorization "Bearer $tok" >/dev/null 2>&1
  hermes config set mcp_servers.chrome-devtools.headers.X-Forwarded-Email zerozari00@no32.tk >/dev/null 2>&1
  hermes config set mcp_servers.chrome-devtools.enabled true >/dev/null 2>&1
  log "   書き換えて enabled=true に戻した（gateway は 30 秒ごとに拾う。gateway.log の MCP servers reconciled）"
)

# ---- 7b. 六世の chrome-devtools をつなぎ直す ----
# 六世の claude は gateway が 10701 に移る前に起きるので、起動時の接続は外れる。/quit をもう一度せず、
# /mcp reconnect を本流のペインに注入する（本流のターンが終わってから届く）。
log "7b. 六世の chrome-devtools を /mcp reconnect でつなぎ直す（注入）"
setsid -f python3 /home/takano32/nilkani06/skills/hindsight/mcp-reconnect.py chrome-devtools || log "   注入の起動に失敗（手で /mcp reconnect chrome-devtools）"

# ---- 8. 確かめる ----
log "8. 外から3つのホスト名の /mcp"
fail=0
for h in nilkani06.no32.tk zerozari00.no32.tk chrome.no32.tk; do
  hdr=$(curl -s -D - -o /dev/null -m 15 -X POST "https://$h/mcp" || true)
  # 外向きの HTTP プロキシを通ると先頭に「200 Connection Established」が付くので、最後のステータス行を読む
  c=$(printf '%s' "$hdr" | sed -n 's/^HTTP[^ ]* \([0-9]*\).*/\1/p' | tail -1)
  if [[ "$c" == 401 ]] && printf '%s' "$hdr" | grep -qi "resource_metadata=\"https://$h/"; then
    log "   $h 401 ok"
  else
    log "   $h が 401 でない（$c）"; fail=1
  fi
done
ss -ltnH | awk '{print $4}' | grep -E '^127\.0\.0\.1:(103|107)[0-9][0-9]$' | sort | sed 's/^/   待ち受け /'
((fail == 0)) || die "外からの確認が通らない"
log "済んだ"
