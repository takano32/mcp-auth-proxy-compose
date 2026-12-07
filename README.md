# mcp-auth-proxy-compose

外のエージェント（ChatGPT・Gemini など）から MCP サーバーに入るときの認証の入口。
[sigbit/mcp-auth-proxy](https://github.com/sigbit/mcp-auth-proxy) v2.11.1（ghcr の arm64 イメージ、MIT）を、ホスト名ごとに1つずつ立てる。
ログインは Google。通った要求だけを、固定の Bearer（`AGENT_MCP_TOKEN`）を付けて上流の MCP サーバーへ流す。

## 形

```
外 ──443──> Caddy（~/opt/caddy-compose、ホスト名で分ける）
  nilkani06.no32.tk  ─> mcp-auth-proxy-nilkani06  127.0.0.1:10390 ─> 六世の MCP サーバー                     127.0.0.1:10790
  zerozari00.no32.tk ─> mcp-auth-proxy-zerozari00 127.0.0.1:10380 ─> 坂本さんの MCP サーバー                 127.0.0.1:10780
  chrome.no32.tk     ─> mcp-auth-proxy-chrome     127.0.0.1:10301 ─> chrome-devtools-mcp-compose の gateway  127.0.0.1:10701
```

- 番号は持ち主ごとの帯に置き、下2桁で組にする：sigbit `127.0.0.1:103NN` → サービス `127.0.0.1:107NN`（`TLS_LISTEN` は `104NN`）。帯は 共用 `01`〜`79`、坂本さん `80`〜`89`、六世 `90`〜`99`。`10300` と `10700` は空けておく。
- ホスト名ごとに sigbit を分けるのは、sigbit の `EXTERNAL_URL` が1つだけで、発行者（issuer）も戻り先もそこから作られるため（[設定の資料](https://sigbit.github.io/mcp-auth-proxy/docs/configuration)）。1つの sigbit で2つのホスト名を受けられるかは試していない。
- 複数のシステム（六世、坂本さん、これから増えるもの）が使う前提で、インスタンスごとに分けてある：
  - 設定と秘密：`.env` の変数名の頭がインスタンス名（`NILKANI06_*`、`ZEROZARI00_*`）。各サービスには自分の頭の変数だけが渡るので、片方の `AGENT_MCP_TOKEN` や `GOOGLE_ALLOWED_USERS` はもう片方に効かない。
  - データ：`data/<インスタンス>/`（署名の鍵、HMAC の秘密、登録されたクライアントとトークン）。ほかのインスタンスと共有しない。
  - サービス：compose のサービスが別なので、片方だけ止めたり起こし直したりできる。
- `network_mode: host` で、待ち受けは 127.0.0.1 だけ。TLS は前の Caddy が持つので `NO_AUTO_TLS`。`TLS_LISTEN` は使わないが、既定の `:443` が Caddy とぶつからないよう `127.0.0.1:104NN` に逃がしてある（`NO_AUTO_TLS` のときは実際には開かない）。
- `TRUSTED_PROXIES` は CIDR で書く（`127.0.0.1/32`）。素の `127.0.0.1` だと起動時に panic する（2026-11-26 実測）。

## 使い方

```sh
cd ~/opt/mcp-auth-proxy-compose
cp .env.example .env && chmod 600 .env    # 値を入れる。.env と data/ は版管理の外
docker compose up -d
docker compose restart mcp-auth-proxy-zerozari00   # 片方だけ起こし直す
docker compose stop mcp-auth-proxy-nilkani06       # 片方だけ止める
docker compose logs -f mcp-auth-proxy-nilkani06
```

## インスタンスを足す（3つ目から）

N を次の番号にする（例：03）。名前 `<name>`（小文字）、ホスト名 `<host>`。

1. `compose.yml` の既存のサービスを1つ写して、`mcp-auth-proxy-<name>`、`container_name`、`command: ["http://127.0.0.1:107NN"]`、`EXTERNAL_URL: https://<host>`、`LISTEN: 127.0.0.1:103NN`、`TLS_LISTEN: 127.0.0.1:104NN`、変数の頭 `<NAME>_*`、`./data/<name>:/data` を書き換える。
2. `.env.example` と `.env` に `<NAME>_GOOGLE_CLIENT_ID`、`<NAME>_GOOGLE_CLIENT_SECRET`、`<NAME>_GOOGLE_ALLOWED_USERS`、`<NAME>_AGENT_MCP_TOKEN` を足す。トークンはほかと別に作る（`python3 -c 'import secrets;print(secrets.token_urlsafe(32))'`）。
3. `mkdir -m 700 data/<name>` してから `docker compose up -d mcp-auth-proxy-<name>`（ほかのインスタンスは止まらない）。
4. 確かめる：`curl -s -o /dev/null -w '%{http_code}\n' -X POST 127.0.0.1:103NN/mcp` が 401、`curl -s 127.0.0.1:103NN/.well-known/oauth-authorization-server` の issuer が `https://<host>/`。
5. DNS の `<host>` がこの箱（<箱の IP>）を向いたのを `dig +short <host>` で確かめてから、下の Caddy のサイトを足す。Google のクライアントにリダイレクト URI `https://<host>/.auth/google/callback` を足す（下）。

## Caddy に足すサイト

Caddy の `Caddyfile` は版管理の外（~/opt/caddy-compose の `.gitignore`）。ホスト名ごとに1つ：

```caddy
nilkani06.no32.tk {
	reverse_proxy 127.0.0.1:10390
}
```

- 足したら `docker compose exec -w /etc/caddy caddy caddy validate --config /etc/caddy/Caddyfile`、通ってから `caddy reload`（再起動はしない）。
- DNS がこの箱を向く前に足さない。証明書の取得が失敗を繰り返して、Let's Encrypt の回数制限に当たるおそれがある。`*.no32.tk` はワイルドカードで別の箱（<別の箱の IP>）を向いているので、個別のレコードが要る（2026-11-26 時点）。
- `/.well-known/...`、`/.idp/*`、`/.auth/*`、`/mcp` は全部 sigbit が持つので、Caddy でパスを分けない。

## ブラウザ（chrome.no32.tk）

3つ目のインスタンス。上流は `~/opt/chrome-devtools-mcp-compose` の gateway（`docker compose up -d gateway`）で、ログインした人（メールアドレス）
ごとに Chrome のコンテナを1つ起こし、その人の MCP セッションは全部それを共有する（人と人はタブもクッキーも分かれる。ChatGPT は
ツールを呼ぶたびに新しいセッションを開くので、セッションごとにすると呼び出しの間でブラウザが変わってしまう。作りと確かめたことは
`~/opt/chrome-devtools-mcp-compose/README.md` の「HTTP で出す」）。2026-12-03 に足した。

- `.env` の `CHROME_*` 4つ。Google のクライアントは六世と同じものを仮に写した（`ZEROZARI00_*` と同じ流儀）。`CHROME_AGENT_MCP_TOKEN` は新しく
  作り、同じ値を `~/opt/chrome-devtools-mcp-compose/.env` の `CHROME_AGENT_MCP_TOKEN` に写してある（回し直すときは両方を同時に）。
- `HEADER_MAPPING: /email:X-Forwarded-Email` を入れてある。gateway はこれを Chrome の持ち主の鍵にする（人ごとに1つ。別の人は別の
  Chrome で、別の人の札は使えない）。**外すと、全員が `default` の1つの Chrome を共有する。**
- Caddy のサイトは、DNS（`chrome.no32.tk` の A がこの箱）が公開リゾルバでそろってから足す。上の「Caddy に足すサイト」と同じ形：

```caddy
chrome.no32.tk {
	reverse_proxy 127.0.0.1:10301
}
```

- Google のクライアントにリダイレクト URI `https://chrome.no32.tk/.auth/google/callback` を足す（無いと Google が `redirect_uri_mismatch` で断る）。

## 手でやること（takano32）

- `zerozari00.no32.tk` の DNS をこの箱に向ける（今はワイルドカードで別の箱に行く）。向いたら Caddyfile の注釈の `zerozari00.no32.tk` のサイトを生かして reload。
- Google の画面で、リダイレクト URI `https://zerozari00.no32.tk/.auth/google/callback` を足す（`https://nilkani06.no32.tk/.auth/google/callback` は登録済み）。OAuth の同意画面は Testing のままなので、ログインする人をテストユーザーに入れる。
- `.env` の `ZEROZARI00_GOOGLE_ALLOWED_USERS` に坂本さんのアドレスを入れる（今は仮に takano32 だけ）。入れたら `docker compose up -d mcp-auth-proxy-zerozari00`。
- 六世の MCP サーバー本体（10790）は、六世のリポの `skills/ops/mcp-serve` にある。本流の claude が子として起こすので、MCP サーバーの登録と本流の再起動が要る（手順はあちらの `SKILL.md`）。起きるまでは、ログインまでは通り、その先が 502 になる。坂本さんの側（10780）は口があり、鍵を求めるのは gateway の起こし直しのあと。
- 六世の `.env` に `AGENT_MCP_ADMIN_USERS=<takano32 の Google のメールアドレス>` を足す。六世の MCP サーバーが管理チャンネル並みに扱う人の一覧で、足すまでは誰がログインしても厳格な分離のレーンになる。ここの `NILKANI06_GOOGLE_ALLOWED_USERS` に人を足しても、あちらに書かない限りその人は厳格な分離のまま。

## 六世の側：ログインした人を上流へ渡す

`mcp-auth-proxy-nilkani06` には `HEADER_MAPPING: /email:X-Forwarded-Email` を入れてある（2026-11-26）。Google でログインした人のメールアドレスが、`X-Forwarded-Email` で六世の MCP サーバーに届く。六世の MCP サーバーはこれで人ごとにレーン（会話の宛先）を分け、`AGENT_MCP_ADMIN_USERS` に書いてある人のレーンだけを管理チャンネル並みに扱う。

- sigbit は、対応づけたヘッダの名前を外から来た要求からいったん消し、自分で確かめた値で入れ直す。メールアドレスが取れなかったときは消したままにする（v2.11.0 のソース `pkg/mcp-proxy/main.go` で確かめた）。外から同じ名前のヘッダを付けても、上流には届かない。
- 六世の側は、`boot.env` の `NILKANI_MCP_SERVE_USER_HEADER=X-Forwarded-Email` と組で効く。**この2つは必ず一緒に入れ、外すときも一緒に外す**。sigbit の設定だけを外すと、外から付けたヘッダがそのまま上流に届き、六世がそれを信じる。
- 同じ箱の中で鍵（`NILKANI06_AGENT_MCP_TOKEN`）を読めるプロセスは、sigbit を通さずに 10790 へ要求を送り、ヘッダを自分で付けられる。鍵は `.env`（600）にあり、読めるのは takano32 の権限で動くプロセスだけ。
- 実際にログインした要求でヘッダが届くところは、ログインが要るので確かめていない。つないだあと、六世の MCP の道具 `whoami` を呼ぶと、誰と見分けられたかとレーンの扱いが返る。

## 坂本さんの側に要ること

坂本さん（Hermes、~/zerozari00）の側で要るもの。2026-11-26 時点の状態も書く。

- MCP サーバー本体を `127.0.0.1:10780` の `/mcp` で待ち受ける。**ある**：~/zerozari00 の `hermes-plugins/mcp-serve-http` が、gateway の起動時に `hermes mcp-serve`（stdio）を supergateway で HTTP に出している。sigbit は受けたパスをそのまま上流へ渡すので、エージェントが叩く `/mcp` がそのまま届く。
- sigbit から付いてくる固定の Bearer（`Authorization: Bearer <ZEROZARI00_AGENT_MCP_TOKEN>`、六世用とは別の値）を確かめる。**入れた（再起動待ち）**：~/zerozari00 の 5d37277 で、`.env` に `AGENT_MCP_TOKEN` があれば口がその鍵を求めるようにした（supergateway の `SUPERGATEWAY_API_KEY`）。違う値や無いものは 401。値は ~/zerozari00/.env（gitignore、600）に写してある。**いま動いている口は鍵なしのままで、坂本さんの gateway を起こし直すと効く**（起こし直しは takano32）。
- 秘密の置き場：向こうの決まりどおりリポの `.env`。変数名は `AGENT_MCP_TOKEN`（雛形 `.env.example` に枠を足した）。こちらの `ZEROZARI00_AGENT_MCP_TOKEN` と同じ値にそろえる。回し直すときは両方を同時に変える。
- Google ログインの戻り先は `https://zerozari00.no32.tk/.auth/google/callback`。これは sigbit が受けるので、坂本さんの MCP サーバーは関わらない。Google のクライアントは2案：
  - 六世と同じクライアントにリダイレクト URI を足す（今の `.env` はこの形で、同じ ID と秘密を写してある）。手間は少ないが、同意画面の名前とテストユーザーが共通になる。
  - 坂本さん用に別のクライアントを作り、`ZEROZARI00_GOOGLE_CLIENT_ID` と `ZEROZARI00_GOOGLE_CLIENT_SECRET` を差し替える。片方の秘密を回し直してももう片方に響かない。
- ログインした人のメールを上流で使いたいときは、sigbit の `HEADER_MAPPING`（例 `/email:X-Forwarded-Email`）で渡せる。六世の側には入れた（上の「六世の側：ログインした人を上流へ渡す」）。坂本さんの側には入れていない。

## 確かめたこと（2026-11-26）

- 2つとも起きて 127.0.0.1:10390 と 10380 だけで待ち受ける。片方を `restart` してももう片方は動いたまま。
- 未ログインの `POST /mcp` は 401 と `WWW-Authenticate: Bearer resource_metadata="https://<host>/.well-known/oauth-protected-resource/mcp"`。`/.well-known/oauth-authorization-server` の issuer はそれぞれ自分のホスト名。データは `data/nilkani06/` と `data/zerozari00/` に別々にできた。
- 手元で偽の上流（10790 で 200 を返す python）を立てて試し、未ログインの要求が上流まで届かないことを見た。確かめたあと偽の上流は止めた。
- Caddy に `nilkani06.no32.tk` を足して reload、Let's Encrypt の証明書を tls-alpn-01 で取れた。外から `https://nilkani06.no32.tk/mcp` が 401、クライアントの動的登録 `/.idp/register` が通り、`/.idp/auth` から `/.auth/login`、`/.auth/google` を経て Google の認可画面へ、戻り先 `https://nilkani06.no32.tk/.auth/google/callback` で飛ぶところまで。Google で実際にログインする先は試していない。既存の `a1-free.no32.tk` は前と同じ 200 と 308。
- `mcp-auth-proxy-nilkani06` に `HEADER_MAPPING` を足して、そのコンテナだけ作り直した（`docker compose up -d mcp-auth-proxy-nilkani06`）。起きて 10390 で待ち受け、未ログインの `POST /mcp` は `X-Forwarded-Email` を付けても 401、issuer は同じ。坂本さんの側のコンテナは動いたままだった。
- 坂本さんの口に鍵を足した版を、空いた番号（10798）で hermes の代わりに `cat` を当てて試した：`/healthz` 200、鍵なしの `POST /mcp` 401、鍵ありで 200、鍵は `ps` に出ない、止めると番号が空く。
