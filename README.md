# sigbit-docker

外のエージェント（ChatGPT・Gemini など）から MCP サーバーに入るときの認証の入口。
[sigbit/mcp-auth-proxy](https://github.com/sigbit/mcp-auth-proxy) v2.11.0（ghcr の arm64 イメージ、MIT）を、ホスト名ごとに1つずつ立てる。
ログインは Google。通った要求だけを、固定の Bearer（`AGENT_MCP_TOKEN`）を付けて上流の MCP サーバーへ流す。

## 形

```
外 ──443──> Caddy（~/opt/caddy-docker、ホスト名で分ける）
  nilkani06.no32.tk  ─> sigbit-nilkani06  127.0.0.1:10301 ─> 六世の MCP サーバー      127.0.0.1:10701
  zerozari00.no32.tk ─> sigbit-zerozari00 127.0.0.1:10302 ─> 坂本さんの MCP サーバー  127.0.0.1:10702
```

- 番号は下2桁で組にする：sigbit `127.0.0.1:1030N` → サービス `127.0.0.1:1070N`。
- ホスト名ごとに sigbit を分けるのは、sigbit の `EXTERNAL_URL` が1つだけで、発行者（issuer）も戻り先もそこから作られるため（[設定の資料](https://sigbit.github.io/mcp-auth-proxy/docs/configuration)）。1つの sigbit で2つのホスト名を受けられるかは試していない。
- 複数のシステム（六世、坂本さん、これから増えるもの）が使う前提で、インスタンスごとに分けてある：
  - 設定と秘密：`.env` の変数名の頭がインスタンス名（`NILKANI06_*`、`ZEROZARI00_*`）。各サービスには自分の頭の変数だけが渡るので、片方の `AGENT_MCP_TOKEN` や `GOOGLE_ALLOWED_USERS` はもう片方に効かない。
  - データ：`data/<インスタンス>/`（署名の鍵、HMAC の秘密、登録されたクライアントとトークン）。ほかのインスタンスと共有しない。
  - サービス：compose のサービスが別なので、片方だけ止めたり起こし直したりできる。
- `network_mode: host` で、待ち受けは 127.0.0.1 だけ。TLS は前の Caddy が持つので `NO_AUTO_TLS`。`TLS_LISTEN` は使わないが、既定の `:443` が Caddy とぶつからないよう `127.0.0.1:1040N` に逃がしてある（`NO_AUTO_TLS` のときは実際には開かない）。
- `TRUSTED_PROXIES` は CIDR で書く（`127.0.0.1/32`）。素の `127.0.0.1` だと起動時に panic する（2026-11-26 実測）。

## 使い方

```sh
cd ~/opt/sigbit-docker
cp .env.example .env && chmod 600 .env    # 値を入れる。.env と data/ は版管理の外
docker compose up -d
docker compose restart sigbit-zerozari00   # 片方だけ起こし直す
docker compose stop sigbit-nilkani06       # 片方だけ止める
docker compose logs -f sigbit-nilkani06
```

## インスタンスを足す（3つ目から）

N を次の番号にする（例：03）。名前 `<name>`（小文字）、ホスト名 `<host>`。

1. `compose.yml` の既存のサービスを1つ写して、`sigbit-<name>`、`container_name`、`command: ["http://127.0.0.1:1070N"]`、`EXTERNAL_URL: https://<host>`、`LISTEN: 127.0.0.1:1030N`、`TLS_LISTEN: 127.0.0.1:1040N`、変数の頭 `<NAME>_*`、`./data/<name>:/data` を書き換える。
2. `.env.example` と `.env` に `<NAME>_GOOGLE_CLIENT_ID`、`<NAME>_GOOGLE_CLIENT_SECRET`、`<NAME>_GOOGLE_ALLOWED_USERS`、`<NAME>_AGENT_MCP_TOKEN` を足す。トークンはほかと別に作る（`python3 -c 'import secrets;print(secrets.token_urlsafe(32))'`）。
3. `mkdir -m 700 data/<name>` してから `docker compose up -d sigbit-<name>`（ほかのインスタンスは止まらない）。
4. 確かめる：`curl -s -o /dev/null -w '%{http_code}\n' -X POST 127.0.0.1:1030N/mcp` が 401、`curl -s 127.0.0.1:1030N/.well-known/oauth-authorization-server` の issuer が `https://<host>/`。
5. DNS の `<host>` がこの箱（<箱の IP>）を向いたのを `dig +short <host>` で確かめてから、下の Caddy のサイトを足す。Google のクライアントにリダイレクト URI `https://<host>/.auth/google/callback` を足す（下）。

## Caddy に足すサイト

Caddy の `Caddyfile` は版管理の外（~/opt/caddy-docker の `.gitignore`）。ホスト名ごとに1つ：

```caddy
nilkani06.no32.tk {
	reverse_proxy 127.0.0.1:10301
}
```

- 足したら `docker compose exec -w /etc/caddy caddy caddy validate --config /etc/caddy/Caddyfile`、通ってから `caddy reload`（再起動はしない）。
- DNS がこの箱を向く前に足さない。証明書の取得が失敗を繰り返して、Let's Encrypt の回数制限に当たるおそれがある。`*.no32.tk` はワイルドカードで別の箱（<別の箱の IP>）を向いているので、個別のレコードが要る（2026-11-26 時点）。
- `/.well-known/...`、`/.idp/*`、`/.auth/*`、`/mcp` は全部 sigbit が持つので、Caddy でパスを分けない。

## 手でやること（takano32）

- `zerozari00.no32.tk` の DNS をこの箱に向ける（今はワイルドカードで別の箱に行く）。向いたら Caddyfile の注釈の `zerozari00.no32.tk` のサイトを生かして reload。
- Google の画面で、リダイレクト URI `https://zerozari00.no32.tk/.auth/google/callback` を足す（`https://nilkani06.no32.tk/.auth/google/callback` は登録済み）。OAuth の同意画面は Testing のままなので、ログインする人をテストユーザーに入れる。
- `.env` の `ZEROZARI00_GOOGLE_ALLOWED_USERS` に坂本さんのアドレスを入れる（今は仮に takano32 だけ）。入れたら `docker compose up -d sigbit-zerozari00`。
- 六世の MCP サーバー本体（10701）はまだ。上流が無いあいだは、ログインまでは通り、その先が 502 になる。坂本さんの側（10702）は口があり、鍵を求めるのは gateway の起こし直しのあと。

## 坂本さんの側に要ること

坂本さん（Hermes、~/zerozari00）の側で要るもの。2026-11-26 時点の状態も書く。

- MCP サーバー本体を `127.0.0.1:10702` の `/mcp` で待ち受ける。**ある**：~/zerozari00 の `hermes-plugins/mcp-serve-http` が、gateway の起動時に `hermes mcp-serve`（stdio）を supergateway で HTTP に出している。sigbit は受けたパスをそのまま上流へ渡すので、エージェントが叩く `/mcp` がそのまま届く。
- sigbit から付いてくる固定の Bearer（`Authorization: Bearer <ZEROZARI00_AGENT_MCP_TOKEN>`、六世用とは別の値）を確かめる。**入れた（再起動待ち）**：~/zerozari00 の 5d37277 で、`.env` に `AGENT_MCP_TOKEN` があれば口がその鍵を求めるようにした（supergateway の `SUPERGATEWAY_API_KEY`）。違う値や無いものは 401。値は ~/zerozari00/.env（gitignore、600）に写してある。**いま動いている口は鍵なしのままで、坂本さんの gateway を起こし直すと効く**（起こし直しは takano32）。
- 秘密の置き場：向こうの決まりどおりリポの `.env`。変数名は `AGENT_MCP_TOKEN`（雛形 `.env.example` に枠を足した）。こちらの `ZEROZARI00_AGENT_MCP_TOKEN` と同じ値にそろえる。回し直すときは両方を同時に変える。
- Google ログインの戻り先は `https://zerozari00.no32.tk/.auth/google/callback`。これは sigbit が受けるので、坂本さんの MCP サーバーは関わらない。Google のクライアントは2案：
  - 六世と同じクライアントにリダイレクト URI を足す（今の `.env` はこの形で、同じ ID と秘密を写してある）。手間は少ないが、同意画面の名前とテストユーザーが共通になる。
  - 坂本さん用に別のクライアントを作り、`ZEROZARI00_GOOGLE_CLIENT_ID` と `ZEROZARI00_GOOGLE_CLIENT_SECRET` を差し替える。片方の秘密を回し直してももう片方に響かない。
- ログインした人のメールを上流で使いたいときは、sigbit の `HEADER_MAPPING`（例 `/email:X-Forwarded-Email`）で渡せる（資料にある。試していない）。

## 確かめたこと（2026-11-26）

- 2つとも起きて 127.0.0.1:10301 と 10302 だけで待ち受ける。片方を `restart` してももう片方は動いたまま。
- 未ログインの `POST /mcp` は 401 と `WWW-Authenticate: Bearer resource_metadata="https://<host>/.well-known/oauth-protected-resource/mcp"`。`/.well-known/oauth-authorization-server` の issuer はそれぞれ自分のホスト名。データは `data/nilkani06/` と `data/zerozari00/` に別々にできた。
- 手元で偽の上流（10701 で 200 を返す python）を立てて試し、未ログインの要求が上流まで届かないことを見た。確かめたあと偽の上流は止めた。
- Caddy に `nilkani06.no32.tk` を足して reload、Let's Encrypt の証明書を tls-alpn-01 で取れた。外から `https://nilkani06.no32.tk/mcp` が 401、クライアントの動的登録 `/.idp/register` が通り、`/.idp/auth` から `/.auth/login`、`/.auth/google` を経て Google の認可画面へ、戻り先 `https://nilkani06.no32.tk/.auth/google/callback` で飛ぶところまで。Google で実際にログインする先は試していない。既存の `a1-free.no32.tk` は前と同じ 200 と 308。
- 坂本さんの口に鍵を足した版を、空いた番号（10798）で hermes の代わりに `cat` を当てて試した：`/healthz` 200、鍵なしの `POST /mcp` 401、鍵ありで 200、鍵は `ps` に出ない、止めると番号が空く。
