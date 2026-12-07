{{- define "message-worker.labels" -}}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Values.image.tag | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end -}}

{{- define "message-worker.required" -}}
{{- $_ := required "image.repository is required" .Values.image.repository -}}
{{- $_ := required "azure.tenantId is required" .Values.azure.tenantId -}}
{{- $_ := required "azure.workerClientId is required" .Values.azure.workerClientId -}}
{{- $_ := required "azure.serviceBusNamespace is required" .Values.azure.serviceBusNamespace -}}
{{- $_ := required "azure.queueName is required" .Values.azure.queueName -}}
{{- $_ := required "azure.storageAccountUrl is required" .Values.azure.storageAccountUrl -}}
{{- $_ := required "azure.containerName is required" .Values.azure.containerName -}}
{{- end -}}
