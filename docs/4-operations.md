# ДЗ № 4. Управление трафиком, доставка и наблюдаемость

Продолжаем систему напоминаний из [ДЗ 2](2-architecture.md) на платформе из [ДЗ 3](3-platform.md). Чарты общие для dev и prod. Канареечный релиз не используем.

## MAPPING

Ingress принимает HTTPS на 443, завершает TLS и передаёт запрос в gateway. Для связей 2a–2d используем отдельный VirtualService для reminders-api. Настройки одинаковы в обоих окружениях.

| Связь | Операция, идемпотентность | Бюджет / попытка / попыток / пауза | Ресурс и маршрут | timeout | retries |
|---|---|---|---|---|---|
| 2a | pollInbox, да | 180 мс / 180 мс / 1 / нет | reminders-api / pollInbox | 180ms | attempts: 0 |
| 2b | createReminder, да (тот же ID и поля) | 250 мс / 250 мс / 1 / нет | reminders-api / createReminder | 250ms | attempts: 0 |
| 2c | cancelReminder, да | 220 мс / 220 мс / 1 / нет | reminders-api / cancelReminder | 220ms | attempts: 0 |
| 2d | listReminders, да | 180 мс / 180 мс / 1 / нет | reminders-api / listReminders | 180ms | attempts: 0 |
| 1a | pollInbox, да | 250 мс / 250 мс / 1 / нет | клиент; reminders / pollInbox | 220ms на ingress | attempts: 0 |
| 1b | createReminder, да | 350 мс / 350 мс / 1 / нет | клиент; reminders / createReminder | 320ms на ingress | attempts: 0 |
| 1c | cancelReminder, да | 300 мс / 300 мс / 1 / нет | клиент; reminders / cancelReminder | 270ms на ingress | attempts: 0 |
| 1d | listReminders, да | 250 мс / 250 мс / 1 / нет | клиент; reminders / listReminders | 220ms на ingress | attempts: 0 |
| 3a | poll_inbox, да | 90 мс / 35 мс / 2 / до 5 мс | SQL-клиент API | 90 мс | SQLSTATE 08 или 57014, если осталось время |
| 3b | create_reminder, да | 160 мс / 150 мс / 1 / нет | SQL-клиент API | 150 мс | нет |
| 3c | cancel_reminder, да | 140 мс / 130 мс / 1 / нет | SQL-клиент API | 130 мс | нет |
| 3d | list_reminders, да | 90 мс / 35 мс / 2 / до 5 мс | SQL-клиент API | 90 мс | SQLSTATE 08 или 57014, если осталось время |
| 4a | dispatch_due, срок не дублируется | 250 мс / 250 мс / 1 / нет | SQL-клиент scheduler | 250 мс | следующий тик через 1 с |
| 4b | audit_due, да | 600000 мс / 600000 мс / 1 / нет | SQL-клиент scheduler (отдельный пул) | 600 с | вручную при сбое |
| 4c | purge_notifications, может удалить следующий пакет | 500 мс / 500 мс / 1 / нет | SQL-клиент scheduler (отдельный пул) | 500 мс | следующий запуск через минуту |

Внешний клиент сохраняет таймауты 250/350/300/250 мс из BUDGET. Для ingress вычитаем 30 мс внешнего транспорта. S2 и S3 можно повторить вручную с тем же ID, автоматических повторов нет. Для связи 2 n=1, поэтому retries.attempts=0, perTryTimeout, retryOn и backoff не задаём. В клиенте gateway также нет повторов. SQL-таймауты и повторы остаются контрактом приложений из ДЗ 2, Istio их не выполняет.

PeerAuthentication требует STRICT mTLS для подов приложения. Исключение только для admin-порта 9090, который также отдаёт /metrics. В шифровании внешнего HTTPS и внутреннего HTTP-трафика ничего не меняется. Остальные порты и маршруты остаются защищены mTLS внутри mesh.

## POOL

DestinationRule reminders-api, host reminders-api.reminders.svc.cluster.local.

| Поле | Значение | Что даёт |
|---|---|---|
| trafficPolicy.loadBalancer.simple | LEAST_REQUEST | Выбираем менее занятый экземпляр API |
| trafficPolicy.connectionPool.tcp.maxConnections | 100 | Ограничиваем число соединений к экземпляру; при исчерпании пула запрос может быть отклонён |
| trafficPolicy.connectionPool.http.http1MaxPendingRequests | 100 | Ограничиваем очередь ожидания соединения |
| trafficPolicy.connectionPool.http.http2MaxRequests | 200 | Ограничиваем число одновременных запросов |
| trafficPolicy.outlierDetection.consecutive5xxErrors | 5 | После пяти последовательных ошибок экземпляр может быть исключён |
| trafficPolicy.outlierDetection.interval / baseEjectionTime / maxEjectionPercent | 5s / 30s / 50% | Проверяем сбои раз в 5 с, временно убираем плохие экземпляры из балансировки; не исключаем больше половины |

Лимиты выбраны оценочно. Реальные значения нужно проверить под нагрузкой. В dev с одной репликой исключение экземпляра ограничено, резервных подов нет.

## Argo CD

В deploy/argocd два AppProject и два Application: reminders-dev и reminders-prod. Оба берут deploy/reminders с ветки hw4, но используют свои values. Кластеры разные, адреса условные. Пространства имён reminders, istio-ingress и monitoring должны быть созданы заранее. Для каждого проекта разрешён только наш Git-репозиторий, свой кластер, эти три namespace и конкретные виды ресурсов. Cluster-scoped ресурсы не разрешаем.

Dev синхронизируется автоматически, prune удаляет ресурсы, убранные из Git, selfHeal исправляет отклонения. Prod синхронизируем вручную после проверки dev; удаление ресурсов отдельно подтверждаем при sync, автоматического selfHeal нет. Ревизия одна, ветка hw4, но prod получает изменения только после ручной синхронизации.

В prod Argo CD игнорирует /spec/replicas только у Deployment reminders-api. RespectIgnoreDifferences=true сохраняет это поле при sync, а сам Helm-чарт не задаёт replicas при включённом HPA. Числом реплик управляет HPA (12–18, CPU 65%).

Второй source каждого Application доставляет каталог monitoring рекурсивно. PodMonitor и PrometheusRule — Kubernetes CRD, поэтому отдельный Helm-чарт для них не нужен. Ресурсы применяются в monitoring, а Telemetry и Gateway — в istio-ingress. Prometheus Operator уже установлен по ДЗ 3. Считаем, что Argo CD и Alertmanager доступны; для существующего Alertmanager условно используем Service alertmanager в monitoring с портом web (при развёртывании сверить имя).

## SCRAPE

Все объекты сбора лежат в monitoring/scrape/pod-monitors.yaml. Prometheus выбирает PodMonitor из namespace monitoring с меткой release: monitoring. PodMonitor выбирает поды в нужном namespace напрямую, поэтому scheduler без Service тоже собирается.

| Источник | Вид и имя | Селектор | Порт | Путь | interval |
|---|---|---|---|---|---|
| gateway (приложение) | PodMonitor reminders-app | part-of=reminders, name=gateway | admin (9090) | /metrics | 15s |
| reminders-api (приложение) | PodMonitor reminders-app | part-of=reminders, name=reminders-api | admin (9090) | /metrics | 15s |
| scheduler (обработчик сроков) | PodMonitor reminders-app | part-of=reminders, name=scheduler | admin (9090) | /metrics | 15s |
| gateway (Istio proxy) | PodMonitor reminders-proxy | part-of=reminders, name=gateway | http-envoy-prom (15090) | /stats/prometheus | 15s |
| reminders-api (Istio proxy) | PodMonitor reminders-proxy | part-of=reminders, name=reminders-api | http-envoy-prom (15090) | /stats/prometheus | 15s |
| scheduler (Istio proxy) | PodMonitor reminders-proxy | part-of=reminders, name=scheduler | http-envoy-prom (15090) | /stats/prometheus | 15s |
| Istio ingress gateway | PodMonitor reminders-ingress | app=istio-ingressgateway, istio=ingressgateway | http-envoy-prom (15090) | /stats/prometheus | 15s |

В таблице part-of и name обозначают метки app.kubernetes.io/part-of и app.kubernetes.io/name. Первые 6 источников находятся в reminders, ingress — в istio-ingress.

Самое короткое окно rate — 5 мин. При интервале 15 с получаем около 20 измерений, больше необходимых четырёх. На каждом целевом порту timeout сбора 10 с. Приложения отдают /metrics на существующем admin-порту 9090 (контракт образов). Для него выключен mTLS, для обычных запросов сохраняется STRICT. Метрики Envoy доступны на отдельном служебном HTTP-порту 15090, который не является входом приложения. Отключаем merge-metrics на подах и не собираем объединённый endpoint 15020, так что ряды приложения и прокси не дублируются. У ingress отдельный PodMonitor и метка metrics_source=ingress для SLI. REQUESTS из ДЗ 3 не пересчитываем.

## SLI

Берём сценарий S1, чтение входящих. Вместо edge-метрик из METRICS используем istio_requests_total и istio_request_duration_milliseconds_bucket входного Istio gateway. Telemetry добавляет scenario=S1 для GET /v1/inbox без query string, у остальных запросов scenario=other. Ряды выбираем по metrics_source=ingress, reporter=source и scenario=S1, чтобы не считать запрос повторно на sidecar приложения.

Хороший ответ для S1 — HTTP 200. Для задержки дополнительно нужен ответ не дольше 250 мс. Исключаем 400/401/403 как некорректные запросы. 429, 5xx и ошибки без успешного ответа считаем плохими; по метрикам Istio нельзя точно отделить запросы сверх допустимой нагрузки от обычных, поэтому все 429 учитываем как ошибки. Измеряем на входном Istio вместо прикладного gateway по условию ДЗ.

| НФТ ДЗ 1 | SLO и окно | Бюджет ошибок | Ряд и файл правил | Бакет | Алерт | Окна и порог | severity |
|---|---|---|---|---|---|---|---|
| S1 доступность ≥99,9% | ≥99,9%, 30 суток | 0,1%, 2 592 000 из 2 592 000 000 | reminders:s1_availability:ratio30d (monitoring/rules/s1.yaml) | — | S1AvailabilityBurnRate | 1h и 5m, >14,4 в обоих | page |
| S1 p99 ≤250 мс | ≥99%, 30 суток | 1%, 25 920 000 из 2 592 000 000 | reminders:s1_latency:ratio30d (monitoring/rules/s1.yaml) | le=250 мс | S1LatencyBurnRate | 1h и 5m, >14,4 в обоих | page |

За 30 суток считаем прирост счётчиков (increase) и делим число хороших событий на число всех подходящих запросов. Источник метрик один — ingress. По гистограмме берём бакет le=250, он уже есть в стандартном наборе Istio (миллисекунды), менять бакеты не нужно. Если нет трафика, доля не определяется. Полное окно имеет смысл только после накопления 30 суток данных.

Для алертов считаем плохую долю как 1 − хорошая доля по rate и делим на бюджет (0,001 или 0,01). Порог 14,4 означает 1,44% плохих запросов для доступности и 14,4% для задержки. За час при таком темпе расходуется 14,4 / (30 × 24) = 2% месячного бюджета. Алерт срабатывает только при превышении порога в обоих окнах. Prometheus выбирает PrometheusRule из monitoring по release: monitoring; Operator подключает его к Prometheus. В правиле заданы recording rules и два alert rules, Alertmanager получает оповещения.

В prod увеличиваем retention с 30 до 35 суток, чтобы покрыть полное окно SLO с запасом. При 15 с за 35 суток получаем 201 600 samples на ряд. Оценка для 20 000 активных рядов и 4 байт на sample: 20 000 × 201 600 × 4 ≈ 16,13 ГБ. На каждый Prometheus выделено 100 ГиБ с retentionSize 80 GB, запас есть под WAL, индекс и дополнительную кардинальность. Число рядов оценочное, реальный расход диска нужно измерить после запуска. В dev оставляем retention 3d, он нужен для проверки конфигурации, не для оценки полного SLO.

## Проверка

Нужны Helm 3.19+, kubeconform 0.7+, promtool 3.5+, Python 3 с PyYAML, curl и Terraform/OpenTofu 1.10+. Используем схемы Kubernetes 1.34.0, схему CustomResourceDefinition из [OpenAPI Kubernetes 1.34.0](https://github.com/kubernetes/kubernetes/blob/v1.34.0/api/openapi-spec/v3/apis__apiextensions.k8s.io__v1_openapi.json) и схемы самих CRD из [CRDs-catalog](https://github.com/datreeio/CRDs-catalog).

Из корня репозитория:

```bash
bash scripts/check-operations.sh
```

OpenTofu:

```bash
TF_BIN=tofu bash scripts/check-operations.sh
```

Скрипт загружает зависимости, выполняет helm lint и helm template для приложения и Helm-релизов платформы в обоих окружениях, проверяет манифесты через kubeconform -strict, проверяет Argo CD и monitoring, извлекает spec.groups из PrometheusRule для promtool check rules и повторяет init -backend=false / validate для infra/terraform и infra/platform.

Можно передать CHART_CACHE с абсолютным путём к каталогу скачанных чартов ДЗ 3, чтобы не скачивать их повторно. Например: `CHART_CACHE=/tmp/hw3-charts TF_BIN=tofu bash scripts/check-operations.sh`. Реальный кластер, доступность /metrics в образах, TLS-секреты и переключение БД здесь не проверяются.
