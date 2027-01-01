# Drops everything except the ports listed here and in patches/control-plane/12-firewall.yaml.tpl.
# 192.168.1.0/24 includes the VPN clients. 10.244.0.0/16 are the pods of the same node; those of other nodes arrive with
# the address of their node.
apiVersion: v1alpha1
kind: NetworkDefaultActionConfig
ingress: block
---
apiVersion: v1alpha1
kind: NetworkRuleConfig
name: talos-api
portSelector:
  ports:
    - 50000
  protocol: tcp
ingress:
  - subnet: 192.168.1.0/24
---
# The Envoy of each node answers the addresses of the Gateways, on the ports of their listeners.
apiVersion: v1alpha1
kind: NetworkRuleConfig
name: gateways
portSelector:
  ports:
    - 80
    - 443
  protocol: tcp
ingress:
  - subnet: 192.168.1.0/24
  - subnet: 10.244.0.0/16
---
apiVersion: v1alpha1
kind: NetworkRuleConfig
name: agents
portSelector:
  ports:
    - 4240 # Cilium health
    - 4244 # Hubble
    - 9100 # node-exporter
    - 9962 # Cilium agent metrics
    - 9963 # Cilium operator metrics
    - 10250 # kubelet
  protocol: tcp
ingress:
  - subnet: 10.244.0.0/16
{{- range .Nodes }}
  - subnet: {{ .IP }}/32
{{- end }}
---
apiVersion: v1alpha1
kind: NetworkRuleConfig
name: pod-network
portSelector:
  ports:
    - 8472 # VXLAN
    - 51871 # WireGuard
  protocol: udp
ingress:
{{- range .Nodes }}
  - subnet: {{ .IP }}/32
{{- end }}
