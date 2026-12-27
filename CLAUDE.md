# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## 概要

[topf](https://github.com/postfinance/topf) を使った Talos Linux クラスタの IaC 管理リポジトリ。
**Talos machine config とクラスタライフサイクル**、および **CNI (Cilium) のブートストラップ manifest** をここで管理する。
Kubernetes ワークロードおよび Cilium の日常運用（HelmRelease による管理）は [homelab-gitops](https://github.com/ROBO358/homelab-gitops) を参照。

- クラスタ名: `yh-cluster`
- 構成: Control Plane 3台 (c1-c3) + Worker 3台 (w1-w3)
- VIP: `192.168.1.200:6443`（Control Plane 3台が共有）
- Talos: `v1.14.7` / Kubernetes: `v1.36.7`
- CNI: Cilium（kube-proxy 置き換え）

## リポジトリ分担

| 責務 | yh-talos（ここ） | [homelab-gitops](https://github.com/ROBO358/homelab-gitops) |
|---|---|---|
| Talos machine config (`topf.yaml` + `patches/`) | ✓ | |
| クラスタ証明書・シークレット (SOPS) | ✓ | |
| クラスタライフサイクル (bootstrap/apply/upgrade/destroy/rebuild) | ✓ | |
| **CNI (Cilium) のブートストラップ manifest** | ✓ | |
| Flux v2 本体・Kustomization | | ✓ |
| **CNI (Cilium) の日常運用** (HelmRelease / CRD) | | ✓ |
| その他インフラ (Ingress, Storage, Secrets 等) | | ✓ |
| アプリケーションワークロード | | ✓ |

### CNI ブートストラップの方針

Cilium はクラスタの CNI として動作するため、**Flux が起動する前にクラスタネットワークが必要**という鶏と卵の問題がある。これを解決するため、Cilium の初期展開は Talos の `inlineManifests` 経由で行い、起動後は Flux の `HelmRelease` に管理を引き継ぐ。

**フロー**:

1. `task cilium:render`: `cilium/values.yaml` を元に `helm template` で manifest を生成し、`patches/control-plane/50-cilium.yaml`（コミット対象）に `cluster.inlineManifests` として書き出す
2. `task bootstrap` / `task rebuild`: Talos がクラスタ初期化時に Cilium を展開 → クラスタネットワークが確立
3. Flux が homelab-gitops を sync → Cilium の `HelmRelease` が **既存リソースを引き継ぐ**
4. 以降、Cilium の設定変更・バージョンアップは homelab-gitops 側で管理

bootstrap 時の Talos は存在しないリソースのみ作成するため、ステップ 3 で Flux の HelmRelease と管理権競合は発生しない。ただし Talos 1.13 以降の `talosctl upgrade-k8s` は、inline manifest を既存リソースへ server-side apply で強制適用し、manifest から消えたリソースを prune する。このため:

- `cilium/values.yaml` は homelab-gitops の HelmRelease の `spec.values` と同一に保つ
- manifest は helm-controller と同じ minor の Helm で描画する。Helm 4.1 と 4.3 は chart の null 値の扱いが逆で、cilium DaemonSet の引数が変わる。`task cilium:render` は Helm の minor が `CILIUM_HELM_MINOR` と違うと止まる
- `upgrade-k8s` の前に `task upgrade:k8s:dry-run` を実行し、Cilium のリソースに annotation 以外の差分が無いことを確認する

### Cilium バージョンの同期

Cilium のバージョンは **両リポジトリで一致させる必要がある**:

- yh-talos: `Taskfile.yml` の `CILIUM_VERSION` 変数（`cilium/values.yaml` ではない）
- homelab-gitops: `infrastructure/cilium/controller/helmrelease.yaml` の `spec.chart.spec.version`

片方のみ更新すると次回リビルド時に想定外のバージョン変動が発生する。**両方を同じコミット/PR 単位で更新し、`task cilium:render` の出力もコミットする**。

## よく使うコマンド

すべての操作は `task` (Taskfile) 経由で行う。SOPS の復号が要る task は 1Password の承認を求める。

```bash
task                        # タスク一覧
task talosconfig            # ./talosconfig を生成（以降の talosctl 系 task が使う）
task render                 # 全ノードの machine config を ./output に生成（秘密情報を含む）
task apply:dry-run          # 全ノードの差分を確認（exit code 2 = 差分あり）
task apply                  # 全ノードに適用（1 台ずつ、差分を確認しながら no-reboot）
task apply:node NODE=c1-k8s-yh  # 特定ノードのみ適用
task secrets:decrypt        # secrets.yaml の内容確認
task secrets:edit           # secrets.yaml をエディタで編集
task kubeconfig             # admin kubeconfig を取得して ~/.kube/config にマージ
task upgrade:talos          # Talos アップグレード（1 台ずつ drain 付き）
task upgrade:talos:node NODE=w1-k8s-yh  # 特定ノードのみ Talos アップグレード
task upgrade:k8s:dry-run    # Kubernetes アップグレード計画と manifest 差分の確認
task upgrade:k8s            # Kubernetes アップグレード
task bootstrap              # クラスタ初期化（初回のみ・確認プロンプトあり）
task rebuild                # クラスタ再構築（destroy → bootstrap → kubeconfig）
task destroy                # 全ノードの EPHEMERAL 消去・再起動（IP・Machineconfig は保持）
task health                 # クラスタ全体のヘルスチェック（talosctl health）
task health:nodes           # 全ノードの Talos マシンステータス確認
task etcd:check-backup FILE=<path>    # R2 から取得した etcd のバックアップを手元で復元して確かめる
task etcd:decrypt-backup FILE=<path>  # 同じファイルを ./output/etcd.snapshot に復号する
task reboot:node NODE=192.168.1.201  # 特定ノードをリブート
task reboot:workers         # Worker を1台ずつ drain してリブート
task reboot:controlplanes   # CP を1台ずつリブート（etcd クォーラム維持）
```

## ファイル構成と役割

| ファイル | 役割 | コミット |
|---|---|---|
| `topf.yaml` | クラスタ名・endpoint・バージョン・ノード定義 | ✓ |
| `schematic.yaml.tpl` | Image Factory の schematic（ロールで分岐） | ✓ |
| `patches/all/` | 全ノード共通の patch（install disk、hostname、IP、CNI なし 等） | ✓ |
| `patches/control-plane/` | CP の patch（OIDC、etcd、VIP、kube-proxy 無効、Cilium manifest） | ✓ |
| `patches/worker/` | Worker の patch（kubelet と Longhorn の bind mount） | ✓ |
| `secrets.yaml` | クラスタシークレット（SOPS 暗号化済み） | ✓ |
| `.sops.yaml` | 暗号化ルール（公開鍵のみ・秘密情報なし） | ✓ |
| `cilium/values.yaml` | Cilium ブートストラップ用 Helm values。**チャートバージョンは含まない** | ✓ |
| `talosconfig` | `task talosconfig` が生成するクライアント設定 | ✗ |
| `output/` | `task render` が生成するノード設定（秘密情報を含む） | ✗ |

patch は `patches/all/` → `patches/<role>/` の順に、各ディレクトリ内はファイル名順に strategic merge される。`.yaml.tpl` は Go template（`{{ .Node.Host }}` 等）。

## patch の方針（Talos 1.14 の config 形式）

Talos 1.14 は machine config の多くを v1alpha1 から個別の document（`KubeAPIServerConfig`、`KubeletConfig` 等）へ移した。同じ設定を両方に書くとエラーになる。

- **OIDC** は `KubeAuthenticationConfig` の `jwt` に書く（`oidc-*` の `extraArgs` は拒否される）。Dex と連動するので、issuer や client ID を変えるときは homelab-gitops 側と合わせる
- **匿名アクセスは `/livez`・`/readyz`・`/healthz` に限って許可する**。Talos 1.14 は kube-apiserver の static pod に認証なしの HTTP probe を付けるため、匿名を完全に無効にすると startup probe が失敗し、kube-apiserver が再起動を繰り返す
- **CNI なし**は `KubeFlannelCNIConfig` を `$patch: delete` で消して表す
- **Worker の kubelet は v1alpha1 の `machine.kubelet` に残している**。`KubeletConfig` には `extraMounts` が無く、kubelet が標準で持つ `/var/mnt` は `ro`・`rslave` なので、Longhorn のデータパスに要る `rshared`・`rw` の bind mount を表せないため
  - Talos は v1alpha1 の `extraMounts` を deprecated にしており、将来削除する（[siderolabs/talos#13716](https://github.com/siderolabs/talos/issues/13716): user volume があれば不要という判断）
  - 一方 Longhorn の Talos 向け手順（1.13）は、`UserVolumeConfig` を使う場合でも `/var/mnt/longhorn` を `rshared`・`rw` で kubelet に mount するよう求めている
  - Talos の推奨形（Longhorn 用の `UserVolumeConfig`）に移るには、Worker のディスク（NVMe 1 本）で EPHEMERAL を縮める必要があり、Worker を 1 台ずつ初期化して replica を再構築することになる
  - Talos が削除を予告したら、まず Worker 1 台で「`UserVolumeConfig` + `extraMounts` なし」で Longhorn が動くかを検証してから残りに広げる
- **Talos 1.14 が新規クラスタ向けに入れる `SecurityProfileConfig`（workloadIsolation）・`VolumeConfig EPHEMERAL`（secure mount）・`FilesystemTrimConfig` は `$patch: delete` で外している**（`patches/all/40-keep-pre-1.14-behavior.yaml`）。workloadIsolation は kubelet と Pod をホストの `iscsid` に届かない名前空間へ移し、Longhorn が使えなくなる可能性がある。有効にする場合は Longhorn の動作を個別に検証する

## シークレット管理

### アーキテクチャ

age 秘密鍵を 1Password に保管し、`op item get --reveal` で都度取得して `SOPS_AGE_KEY` 環境変数に渡す。topf は `sops` を呼んで `secrets.yaml` を復号する。

```
1Password (Private/talhelper-age-key)
    ↓ op item get --reveal
SOPS_AGE_KEY 環境変数（その task のプロセス内のみ）
    ↓
sops / topf
```

### ファイルの区別

- `secrets.yaml` … クラスタ CA・トークン等の Credentials（`talosctl gen secrets` と同じ形式）。SOPS 暗号化済みなのでコミット可
- `.sops.yaml` … 暗号化ルールと age **公開鍵**のみ。Credentials ではない
- 平文の secrets（`*.plain`）・`output/`・`talosconfig` … 作成してもコミットしない

### 秘密情報を表示しない

`task render` の出力や `talosctl get machineconfig` には CA 秘密鍵が含まれる。Talos 1.14 では鍵が `KubeAPIServerCAConfig` などの新しい document に入るため、v1alpha1 の項目名で除外しても漏れる。内容を確認するときは、表示する項目を明示的に選ぶ（許可リスト方式）か、値を hash にして比較する。

### 1Password CLI の注意点

実行環境は WSL2 のため `op` コマンドは Windows 版 `op.exe` のエイリアス。
Taskfile の `vars.sh:` は非インタラクティブシェルで実行されるためエイリアスが展開されない。
`OP_CMD` 変数が起動時に `command -v op` で自動検出する（ネイティブ Linux `op` があれば `op`、なければ `op.exe`）。

`op run` は **使用不可**（Windows プロセスが WSL2 の Linux バイナリを起動できないため）。

### CA のローテーション

Kubernetes API の CA は `talosctl rotate-ca` で無停止（ノード再起動なし）でローテーションできる。

```bash
talosctl -n 192.168.1.201 rotate-ca --talos=false --kubernetes=true \
  --control-plane-nodes 192.168.1.201,192.168.1.202,192.168.1.203 \
  --worker-nodes 192.168.1.211,192.168.1.212,192.168.1.213 \
  --dry-run=false > <権限600のファイル>
```

- ノードは IP で明示する。自動検出は c1 を VIP（`192.168.1.200`）として扱うため、途中で VIP が移ると同じノードを 2 回処理しうる
- 出力に新しい CA の秘密鍵が含まれる。画面に出さずファイルに保存し、`secrets.yaml` の `certs.k8s` を更新したら消去する
- 完了後、Kubernetes API を使う Pod は古い CA を読み込んだままなので再起動する（Longhorn の instance-manager は対象外）
- admin kubeconfig（1Password の break-glass を含む）と、`~/.kube/config` の OIDC context の CA 証明書を作り直す
- aggregator CA と discovery の secret は自動ローテーションの対象外

## ノード情報

| ホスト名 | IP | 役割 |
|---|---|---|
| c1-k8s-yh | 192.168.1.201 | Control Plane（VIP ホルダー） |
| c2-k8s-yh | 192.168.1.202 | Control Plane |
| c3-k8s-yh | 192.168.1.203 | Control Plane |
| w1-k8s-yh | 192.168.1.211 | Worker |
| w2-k8s-yh | 192.168.1.212 | Worker |
| w3-k8s-yh | 192.168.1.213 | Worker |

## 設定を変えるとき

- `topf.yaml` や `patches/` を変えたら、`task apply:dry-run` で差分を確認してから `task apply` を実行する
- バージョン変更（`talosVersion` / `kubernetesVersion`）は `task upgrade:talos` / `task upgrade:k8s` を使う。`kubernetesVersion` は `upgrade-k8s` の後に実機と一致させておく（`topf apply` が古い版へ戻すため）
- `task bootstrap` は **etcd を初期化する破壊的操作**。既存クラスタでは絶対に実行しない
- `KubeFlannelCNIConfig` の削除と kube-proxy の無効化は Cilium 前提の設定。変更しない
- **Cilium の日常の設定変更は homelab-gitops 側の HelmRelease で行う**。`cilium/values.yaml` はブートストラップ manifest の生成にのみ使われる

## Worker ノードと Longhorn

### system extensions と kubelet mount

Worker 3台（w1〜w3）は Longhorn の CSI ドライバに必要な拡張と bind mount が設定済み：

| 設定 | 値 | 理由 |
|---|---|---|
| `schematic.yaml.tpl` の `systemExtensions` | `siderolabs/iscsi-tools`, `siderolabs/util-linux-tools` | iSCSI ボリューム操作 / fstrim |
| `patches/worker/10-kubelet.yaml.tpl` の `extraMounts` | `/var/mnt/longhorn` (bind/rshared/rw) | Longhorn データパス |

CP ノードには上記設定は不要（Longhorn は Worker にのみ展開）。全ノードの schematic に `lockdown=confidentiality` の kernel 引数を入れている（Talos 1.14 の SecureBoot の既定は `integrity`）。

### Talos アップグレード

`task upgrade:talos` は CP、Worker の順に 1 台ずつ drain してアップグレードする。

- Worker の drain は、Longhorn の最後の健全な replica を持つノードでは PDB に止められ、replica の再構築完了を待つ。再構築には 25 分程度かかることがあるため、`--drain-timeout=45m` にしている
- 次のノードへ進む前に、Longhorn の全 volume が `healthy` に戻ったことを確認する
- Talos 1.8 以降の upgrade はシステムディスクを消さない（`--preserve` は常に有効）

### machine.files の注意点

`machine.files` の `op: create` は**ファイルを作成する**操作であり、ディレクトリは作成できない。`/var/mnt/longhorn` をディレクトリとして準備したい場合に `op: create` を使うと、同名のファイルが作成されて kubelet が起動失敗する。

`/var/mnt/longhorn` は containerd が kubelet コンテナ起動時に自動生成するため、`machine.files` による事前作成は不要。
