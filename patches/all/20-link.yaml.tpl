apiVersion: v1alpha1
kind: LinkConfig
name: enp1s0
addresses:
  - address: {{ .Node.IP }}/24
routes:
  - gateway: 192.168.1.1
