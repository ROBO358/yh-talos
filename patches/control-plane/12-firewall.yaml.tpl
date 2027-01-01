apiVersion: v1alpha1
kind: NetworkRuleConfig
name: kubernetes-api
portSelector:
  ports:
    - 6443
  protocol: tcp
ingress:
  - subnet: 192.168.1.0/24
  - subnet: 10.244.0.0/16
---
apiVersion: v1alpha1
kind: NetworkRuleConfig
name: etcd
portSelector:
  ports:
    - 2379-2380
  protocol: tcp
ingress:
{{- range .Nodes }}{{ if eq .Role "control-plane" }}
  - subnet: {{ .IP }}/32
{{- end }}{{ end }}
---
apiVersion: v1alpha1
kind: NetworkRuleConfig
name: from-workers
portSelector:
  ports:
    - 2381 # etcd metrics, without authentication. Prometheus arrives with the address of its worker.
    - 50001 # trustd, which signs the certificates of the workers
  protocol: tcp
ingress:
{{- range .Nodes }}{{ if eq .Role "worker" }}
  - subnet: {{ .IP }}/32
{{- end }}{{ end }}
