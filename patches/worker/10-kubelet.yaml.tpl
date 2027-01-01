# Workers keep the v1alpha1 kubelet block: KubeletConfig (Talos 1.14) has no extraMounts, and the built-in
# /var/mnt mount is read-only rslave, while Longhorn's data path needs the rshared rw bind below.
machine:
  kubelet:
    image: ghcr.io/siderolabs/kubelet:v{{ .KubernetesVersion }}
    defaultRuntimeSeccompProfileEnabled: true
    disableManifestsDirectory: true
    extraConfig:
      podPidsLimit: 4096
    extraMounts:
      - destination: /var/mnt/longhorn
        type: bind
        source: /var/mnt/longhorn
        options:
          - bind
          - rshared
          - rw
---
apiVersion: v1alpha1
kind: KubeletConfig
$patch: delete
