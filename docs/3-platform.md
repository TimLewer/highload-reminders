# ДЗ № 3. Развёртывание системы напоминаний

![C4 Deployment для prod](diagrams/deployment.svg)

[Исходник диаграммы](diagrams/deployment.puml)

## Окружения

Используем Yandex Cloud, регион `ru-central1` (G1 из [ДЗ 1](1-requirements.md)). Для dev берём одну зону (`a`), для prod три (`a`, `b`, `d`). Это нужно, чтобы пережить отказ одной зоны без потери подтверждённых записей (D1 и D2 из [ДЗ 2](2-architecture.md)).

Путь запроса: NLB → Istio ingress gateway → gateway → reminders-api. TLS завершается на ingress gateway, запросы `/v1/` передаются в gateway. NLB создаётся через Service типа LoadBalancer. В Terraform резервируем IP, открываем NodePort `32443` и порты health check. Узлы и БД находятся в частной сети.

`infra/terraform` — сеть, Kubernetes 1.34 и PostgreSQL 18. `infra/platform` — Istio 1.31.4 (base → istiod → gateway) и kube-prometheus-stack 77.13.0 (CRD, Operator, Prometheus).

На каждое окружение приходится два state-файла в Object Storage. Для блокировки используем таблицу `terraform-locks` в YDB Document API (`LockID`, String). Бакет, адрес YDB, папку облака, пароли БД, адрес администратора и контекст kubeconfig задаём при запуске. IP берём из `ingress_ip`.

[Настройка блокировки](https://yandex.cloud/en/docs/ydb/tutorials/terraform-state-lock).

## REPLICAS

По [ДЗ 2](2-architecture.md): 4248 HTTP-запросов/с, 80 сроков/с и 10,336 МБ/с суммарного трафика. Время CPU на запрос берём оценочное, проверяем нагрузочным тестом S1–S5.

| Сервис | Нагрузка | Request / limit приложения | Расчёт | Реплики prod |
|---|---|---|---|---|
| gateway | 4000, 40, 8, 200 RPS (S1–S4) | 500m, 256 МиБ / 1000m, 512 МиБ | 4000 × 0,40 + 40 × 0,70 + 8 × 0,50 + 200 × 0,50 = 1732 мс CPU/с. При 70% request получаем 350 мс CPU/с на под (около 858 RPS) | Нужно 5, ставим 9 (по 3 на зону). При отказе зоны остаётся 6 |
| reminders-api | 4248 RPS | 750m, 512 МиБ / 1500m, 768 МиБ | 4000 × 0,75 + 40 × 2 + 8 × 1 + 200 × 1,25 = 3338 мс CPU/с. При 65% request получаем 487,5 мс CPU/с (около 620 RPS) | Нужно 7, HPA 12–18. При отказе зоны остаётся минимум 8 |
| scheduler | 80 сроков/с, 8 проверок БД/с и ежедневная сверка | 500m, 512 МиБ / 1000m, 1024 МиБ | 80 × 3 + 8 × 1,5 + 100 = 352 мс CPU/с на все шарды. При 70% request получается около 79 сроков/с, при 75% — около 87 | 3, по одному на зону |

Scheduler использует блокировки PostgreSQL. При обрыве соединения шард может взять другой под.

HPA: CPU контейнера `app`, порог 65%, от 12 до 18 реплик (+50%). После отказа зоны на один ingress gateway приходится 2124 RPS: 2124 × 0,10 ≈ 212m CPU. Берём request 350m.

## REQUESTS

1000m = 1 CPU. На Istio proxy добавляем 100m и 128 МиБ к каждому поду приложения. В prod считаем ещё один под API под канареечный релиз.

| Компонент | Dev, CPU / МиБ | Prod, CPU / МиБ |
|---|---:|---:|
| gateway | 350m / 320 | 9 × (600m, 384) = 5400m / 3456 |
| reminders-api | 450m / 512 | 18 × (850m, 640) = 15 300m / 11 520 |
| scheduler | 350m / 384 | 3 × (600m, 640) = 1800m / 1920 |
| Канареечный API | — | 850m / 640 |
| Istio | 500m / 512 | 2000m / 2048 |
| Мониторинг | 500m / 1024 | 2000m / 8192 |
| **Итого** | **2150m / 2752** | **27 350m / 27 776** |

В dev для istiod учитываем 250m / 256 МиБ, для ingress gateway 200m / 192 МиБ, для Prometheus 300m / 768 МиБ и для Operator 100m / 128 МиБ. В prod: 3 istiod по 300m / 320 МиБ, 3 ingress gateway по 350m / 320 МиБ, 2 Prometheus по 750m / 3584 МиБ и Operator 200m / 512 МиБ. В таблице также учтён резерв платформы.

## NODES

Dev: один узел standard-v3, 4 vCPU и 8 ГиБ. Для подов остаётся примерно 3000m и 6 ГиБ.

Prod: 6 узлов (по 2 на зону), по 8 vCPU и 32 ГиБ. Для подов на узле остаётся 7000m и 28 ГиБ. Всего 42 000m и 168 ГиБ, при отказе зоны 28 000m и 112 ГиБ. После запуска сверяем с Allocatable и requests системных подов.

A — API, G — gateway, S — scheduler, C — канареечный API, D — istiod, I — ingress gateway, M — Prometheus, O — Operator, R — резерв платформы (350m и 640 МиБ). X и Y — оставшиеся зоны после отказа.

| Режим | Узел | Поды и запас | CPU / МиБ |
|---|---|---|---:|
| Dev | a-1 | Все dev-поды и резерв | 2150m / 2752 |
| Prod | a-1, b-1, каждый | 3A + 2G + D + M | 4800m / 6592 |
| Prod | a-2, b-2, каждый | 3A + G + S + I | 4100m / 3264 |
| Prod | d-1 | 3A + 2G + D + O + R | 4600m / 4160 |
| Prod | d-2 | 3A + G + S + I + C | 4950m / 3904 |
| Отказ зоны | X-1 | 5A + 3G + S + O | 6850m / 5504 |
| Отказ зоны | X-2 | 4A + 2G + D + 2I + M + R | 6700m / 8512 |
| Отказ зоны | Y-1 | 5A + 2G + D + 2S | 6950m / 5568 |
| Отказ зоны | Y-2 | 4A + 2G + D + I + M + C | 6850m / 8192 |

После отказа зоны размещаем API по 9 реплик, gateway по 5 и 4. Максимум на узле 6950m из 7000m. Всё помещается по расчёту, но запас небольшой: 650m на 4 узла. Фактическое размещение нужно проверить. При потере зоны с томом Prometheus работает вторая реплика.

## STORAGE

| Хранилище | Расчёт | Dev / prod |
|---|---|---|
| PostgreSQL | 284,4288 ГБ из [ДЗ № 1](1-requirements.md) (год напоминаний и 31 день уведомлений). На шард приходится 33,11 ГиБ. С учётом индексов, 20 ГиБ WAL и заполнения диска до 80%: (33,11 × 2 + 20) / 0,8 ≈ 108 ГиБ на хост | Dev: 1 хост, 2 vCPU / 8 ГиБ, SSD 10 ГиБ. Prod: 8 шардов по 3 хоста, 4 vCPU / 16 ГиБ, SSD 128 ГиБ на хост. Бэкапы 7 / 14 дней |
| Prometheus | SSD для метрик и WAL | Dev: 10 ГиБ, лимит блоков 8 GB. Prod: 2 тома по 100 ГиБ в разных зонах, лимит блоков 80 GB на реплику |

API и scheduler подключаются к БД по TLS (порт 6432). Хосты шарда берём из `postgres_shard_hosts`, primary выбираем через `target_session_attrs=read-write`. Scheduler обрабатывает сроки и создаёт уведомления в одной транзакции. На шард приходится около 531 SQL-запроса/с плюс фоновые операции. Производительность проверяем на стенде.

В prod commit ждёт WAL на primary и одной синхронной реплике. При отказе зоны остаётся копия подтверждённой записи (D1). Для D2 проверяем переключение primary и переподключение: до 120 с в 95% случаев.

[Репликация](https://yandex.cloud/en/docs/managed-postgresql/concepts/replication), [подключение](https://yandex.cloud/en/docs/managed-postgresql/operations/connect/fqdn).

## Helm и проверка

Для gateway, API и scheduler используем общий чарт `reminders-workload`. Настройки окружений в `values-dev.yaml` и `values-prod.yaml`. В prod PDB допускает одну недоступную реплику каждого приложения при плановом обслуживании, spread constraints распределяют поды по зонам.

Под получает трафик после успешного `/readyz`. При остановке: 5 с `preStop`, 20 с на завершение запросов по SIGTERM и 10 с для Istio proxy. Общий grace period 45 с. Istio работает как native sidecar. Образы, TLS-секрет `reminders-tls` и секреты подключения задаём при развёртывании.

[Завершение sidecar](https://kubernetes.io/docs/concepts/workloads/pods/sidecar-containers/).

Проверка из корня репозитория:

```bash
bash scripts/check-platform.sh
```

Для OpenTofu:

```bash
TF_BIN=tofu bash scripts/check-platform.sh
```

Нужны Terraform/OpenTofu ≥ 1.10, Helm ≥ 3.19 и kubeconform ≥ 0.7. Проверяем манифесты dev и prod по схемам Kubernetes 1.34.0 и Istio, рендерим чарты платформы, запускаем `init -backend=false` и `validate` для обеих конфигураций. Реальное развёртывание, запуск образов и переключение БД не проверяются.
