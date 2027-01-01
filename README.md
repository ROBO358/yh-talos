# yh-talos

Talos Linux cluster IaC for `yh-cluster`.

This repository manages:

- Talos machine configuration (via [topf](https://github.com/postfinance/topf) 0.7.0 or later: `topf.yaml` + `patches/`)
- Cluster secrets (SOPS + age, age key in 1Password)
- Cluster lifecycle tasks (bootstrap, apply, upgrade, destroy, rebuild)
- **CNI (Cilium) bootstrap manifest** — rendered from `cilium/values.yaml` into `patches/control-plane/50-cilium.yaml` (`inlineManifests`)

Kubernetes workloads, Flux GitOps, and **day-2 Cilium management** (HelmRelease, CRDs) are in [homelab-gitops](https://github.com/ROBO358/homelab-gitops).

See [CLAUDE.md](./CLAUDE.md) for details on the repository split, Cilium bootstrap/handoff flow, and version synchronization rules.

## クラスタ再構築手順

### いつ使うか

| 状況 | 操作 |
|---|---|
| ノード設定を変更した（IP・CNI・バージョン等） | `task apply` |
| ノードに届く通信の許可を変更した | [1 台ずつ試してから確定する](#ノードに届く通信) |
| etcd・kubelet データをリセットして一から起動し直す | `task rebuild` |
| 設定変更 + リセット両方必要（上記組み合わせ） | `task apply` → `task rebuild` |
| Kubernetes API の CA をローテーションする（再構築なし） | [ノードの参加を許可](#ノードの参加を許可する)してから `talosctl rotate-ca`（手順は CLAUDE.md） |

> **EPHEMERAL vs STATE**: `task rebuild` は EPHEMERAL パーティション（etcd・kubelet データ）のみ消去する。  
> STATE パーティション（Machineconfig・IP 設定）は保持されるため、事前に `task apply` で最新設定を書き込んでおく必要がある。

### 前提条件

- WSL2 から `192.168.1.0/24` への疎通確認（`talosctl version --nodes 192.168.1.201` で応答があること）
- 1Password CLI (`op.exe`) でログイン済み
- `export TALOSCONFIG=./talosconfig`（ファイルが無ければ `task talosconfig` で作る）
- 必要ツール: `talosctl`, `topf`, `sops`, `helm`, `task`, `yq`

### 手順

#### 1. 設定を全ノードの STATE に書き込む

`topf.yaml` や `patches/` を変更した場合、または最後の apply から時間が経っている場合に実行する。

```bash
task apply:dry-run
task apply
```

- topf が `secrets.yaml`（SOPS）を復号して各ノードの config を生成し、1 台ずつ差分を表示・確認しながら no-reboot で適用する
- "Applied configuration without a reboot" は設定変更なし（STATE と同じ内容）を意味する
- c1 で接続 timeout が出ても exit 0 なら問題ない（STATE は書き込まれている）

#### 2. クラスタを再構築する

```bash
task rebuild --yes
```

内部フロー（自動実行）:

1. **destroy**: 全 6 ノードの EPHEMERAL を並列に消去してリブート。各ノードを自身の IP でエンドポイント指定して独立して reset するため、1 ノードが再起動しても他ノードへの reset が影響を受けない
2. **ノード復帰待ち**: 全ノードが `talosctl version` に応答するまでポーリング
3. **bootstrap**: `topf apply --auto-bootstrap` で最初の CP の etcd を初期化。`cluster.inlineManifests` から Cilium を展開
4. **kubeconfig**: `~/.kube/config` に `admin@yh-cluster` コンテキストをマージ（既存は `admin@yh-cluster-1` にリネーム）

#### 3. コンテキストを切り替える

```bash
kubectl config use-context admin@yh-cluster
```

#### 4. 動作確認

```bash
# 全ノードが Ready（Cilium 起動まで数分かかる）
kubectl get nodes -o wide

# Cilium DaemonSet が全ノードで Running（6/6）
kubectl -n kube-system get ds cilium

# kube-proxy が存在しないこと（Cilium が置き換え）
kubectl -n kube-system get ds kube-proxy

# Cilium 内部ステータス
kubectl -n kube-system exec $(kubectl -n kube-system get pod -l k8s-app=cilium -o name | head -1) -- cilium status --brief

# CoreDNS が Running（Pod ネットワーク疎通の確認）
kubectl -n kube-system get pod -l k8s-app=kube-dns
```

### トラブルシューティング

**ノードが `talosctl version` に応答しない**  
ネットワーク疎通を確認する。WSL2 は再起動後にルーティングが消えることがある。

```bash
ip route show | grep 192.168
# 192.168.1.0/24 のルートがなければ Windows 側の VPN / ルーティング設定を確認
```

**bootstrap 後にノードが `NotReady` のまま**  
Cilium の起動に数分かかる。`kubectl -n kube-system get pod -l k8s-app=cilium` で Pod が `Running` になるまで待つ。

**一部ノードが `timed out` と表示された**  
destroy 後のウェイトループでタイムアウトしたノードは手動で復旧する。

```bash
# ノードの状態確認
talosctl --nodes 192.168.1.XXX --endpoints 192.168.1.XXX version

# 応答がなければ BMC/iDRAC でハードリセット
# 応答があれば手動でリブート
talosctl --nodes 192.168.1.XXX --endpoints 192.168.1.XXX reboot
```

全ノード復帰後、続きから再開できる:

```bash
task bootstrap --yes
task kubeconfig
```

## etcd のバックアップと復元

homelab-gitops の `infrastructure/talos-backup` が、毎日 3 時 30 分（JST）に etcd の snapshot を取り、`secrets.yaml` と同じ age の鍵で暗号化して、Cloudflare R2 の bucket `yh-cluster-etcd` に 31 日間残す。

### 復元する

コントロールプレーンを 2 台以上失い、etcd が過半数を取り戻せないときに使う。1 台だけなら残りの 2 台で動き続けるので、復元しない。必要ツールは `talosctl`, `topf`, `sops`, `task`, `yq`, `age`, `podman`, `kubectl`, `flux`。

1. 復元に使うファイルを用意する。動いているコントロールプレーンが残っていれば、その etcd は R2 のバックアップより新しい。手順 3 で消えるので、先に取り出す。

   ```bash
   export TALOSCONFIG=./talosconfig   # 無ければ task talosconfig で作る
   talosctl --nodes <残った台の IP> --endpoints <残った台の IP> copy /var/lib/etcd/member/snap/db output
   ```

   残っていなければ、Cloudflare の画面で R2 の `yh-cluster-etcd` を開いて最新のファイルをダウンロードし、中身を確かめてから復号する。

   ```bash
   task etcd:check-backup FILE=<ダウンロードしたファイル>
   task etcd:decrypt-backup FILE=<ダウンロードしたファイル>
   ```

2. 台を交換したときは、新しい台に設定を入れる。

   ```bash
   task apply:node NODE=<ホスト名>
   ```

3. コントロールプレーンの etcd を消す。ワーカーと Longhorn のデータには触れない。

   ```bash
   for n in 192.168.1.201 192.168.1.202 192.168.1.203; do
     talosctl --nodes $n --endpoints $n reset --system-labels-to-wipe EPHEMERAL --graceful=false --reboot
   done
   ```

4. 3 台とも etcd の `STATE` が `Preparing` になったら、1 台で復元する。残りの 2 台は自動で加わる。`task bootstrap` は空の etcd を作るので使わない。

   ```bash
   for n in 192.168.1.201 192.168.1.202 192.168.1.203; do talosctl --nodes $n --endpoints $n service etcd; done
   talosctl --nodes 192.168.1.201 --endpoints 192.168.1.201 bootstrap --recover-from=./output/etcd.snapshot
   ```

   残った台から取り出したファイルには hash が無いので、`--recover-from=./output/db --recover-skip-hash-check` にする。

   API サーバーが応答したら、[ノードの参加を許可](#ノードの参加を許可する)してから `task health` で確かめる。

5. ワーカーを再起動する。etcd の世代が巻き戻るので、動き続けていた Pod は古いキャッシュを使うおそれがある。

   ```bash
   task reboot:workers
   rm -f output/etcd.snapshot output/db
   ```

詳しくは [Talos の Disaster Recovery](https://docs.siderolabs.com/talos/v1.14/build-and-extend-talos/cluster-operations-and-maintenance/disaster-recovery) を見る。

### 復元できることを確かめる

Talos か Kubernetes を更新したら、最新のファイルをダウンロードして、手元の一時的な etcd に復元する。クラスタには影響しない。

```bash
task etcd:check-backup FILE=<ダウンロードしたファイル>
```

## ノードに届く通信

各ノードは、次の表の通信だけを受け付け、ほかは Talos の Ingress Firewall で捨てる（`patches/all/50-firewall.yaml.tpl` と `patches/control-plane/12-firewall.yaml.tpl`）。ノードの IP は `topf.yaml` から埋め込むので、ノードを足したら全ノードに適用すればよい。ノードは IPv6 を使わない。

| ポート | 許可する送信元 |
|---|---|
| Talos API 50000 | LAN |
| Gateway 80・443、Kubernetes API 6443 | LAN、Pod |
| kubelet 10250、Cilium 4240・4244、metrics 9100・9962・9963 | 全ノード、Pod |
| Cilium 8472/udp・51871/udp | 全ノード |
| etcd 2379・2380 | CP |
| etcd の metrics 2381、trustd 50001 | worker |

- LAN には、ノードと VPN のクライアントを含む。Pod は、同じノードの Pod を指す。別のノードの Pod は、そのノードのアドレスで届く。
- VPN の設定を変えて送信元が LAN の外になると、Talos API にも Kubernetes API にもつながらなくなる。
- Gateway に新しいポートの listener を足すときと、`hostNetwork` の Pod を新しいポートで待ち受けさせるときは、許可も足す。Gateway 以外の LoadBalancer の Service と NodePort は、Cilium が先に処理するので、ここでは制限できない。

許可を間違えると、ノードの設定を変える手段がなくなる。`task apply` の代わりに次の手順で、1 台ずつ試してから確定する。確定しなければ 5 分で元に戻る。

```bash
task render
task apply:try NODE=<ホスト名>
# API の接続が張り直されるまで 1 分ほど待ち、クラスタの状態を確かめる
task apply:confirm NODE=<ホスト名>
```

張られている接続は、許可を間違えても切れない。最初の 1 台は、確定したあとに再起動し、戻ることを確かめてから次のノードに進む。

---

## イメージの署名

ノードは、`patches/all/40-image-verification.yaml` にあるイメージを取得するとき、配布元の署名を確かめ、合わなければ取得しない。取得済みのイメージは確かめ直さない。

- Pod の event に `failed to verify image` と出たら、上流が署名の方法を変えたかを確かめ、規則を直して `task apply` で全ノードに適用する。再起動は要らない。
- 署名を確かめるための公開鍵の一覧は、`tuf-repo-cdn.sigstore.dev` から取得する。

---

## ノードの参加を許可する

homelab-gitops の policy `restrict-node-bootstrap` が、bootstrap token によるノードの証明書の要求を拒否する。動いているクラスタでノードの追加、初期化、CA のローテーションをするときと、etcd を復元するときは、admin の context（`task kubeconfig`）で先に policy を外す。外さないと、ノードは `NotReady` のままになる。

```bash
flux suspend kustomization policies
kubectl delete validatingadmissionpolicybinding restrict-node-bootstrap
```

全ノードが `Ready` になったら戻す。

```bash
flux resume kustomization policies
```

---

## Roadmap

### Done
- [x] Talos cluster setup (3 control planes + 3 workers)
- [x] SOPS + age encryption for cluster secrets (age key stored in 1Password)
- [x] Taskfile automation (render, apply, bootstrap, upgrade, health, reboot, destroy, rebuild)
- [x] Flux bootstrap → [homelab-gitops](https://github.com/ROBO358/homelab-gitops)
- [x] Cilium CNI — kube-proxy replacement + WireGuard encryption + L2 Announcements + Gateway API + Hubble (bootstrap via `inlineManifests`, day-2 in homelab-gitops)
- [x] Worker nodes prepared for Longhorn — `siderolabs/iscsi-tools` + `siderolabs/util-linux-tools` extensions, `/var/mnt/longhorn` kubelet extraMount

### Next (managed in homelab-gitops)

- [ ] Longhorn — persistent storage on worker NVMe with 3x replication + default StorageClass
- [ ] Ingress Controller (ingress-nginx) — HTTP/HTTPS routing
- [ ] RBAC — cluster access control
