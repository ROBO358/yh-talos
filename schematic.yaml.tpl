customization:
  extraKernelArgs:
    - lockdown=confidentiality
{{- if eq .Node.Role "worker" }}
  systemExtensions:
    officialExtensions:
      - siderolabs/iscsi-tools
      - siderolabs/util-linux-tools
{{- end }}
