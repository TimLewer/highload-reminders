{{- define "reminders-workload.labels" -}}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/part-of: reminders
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}
