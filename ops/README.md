# От сбоя HTTP до восстановления журнала

Лабораторный сценарий для публичного Nginx. На время проверки останавливаем
контейнер, наблюдаем сбой и возвращаем его в работу. Все события синтетические.

## Автоматический прогон

Нужны Bash, Docker с Compose v2, Python 3.11+, curl, OpenSSL и GNU realpath.
Запускать из корня репозитория со свободными портами 18080, 19090, 13000 и 16686.

```bash
bash ops/drill.sh
```

[Сценарий](drill.sh) создаёт отдельный Compose-проект с одноразовыми секретами.
Он проверяет пороги через promtool, дожидается успешной пробы, останавливает web
и ждёт уведомления Alertmanager. После запуска web проверяет пару событий
`firing → resolved`, находит трассу ошибки по записи Loki и сверяет восстановленные
строки SQLite с исходными. Копия проходит через хост. Сценарий переключает
журнал на восстановленную базу и при выходе удаляет только тома своего проекта.

```mermaid
flowchart TD
  P[Prometheus] -->|scrape| S[HTTP probe]
  S -->|GET /readyz| W[Nginx]
  S -->|JSON| L[Loki]
  S -->|OTLP| J[Jaeger]
  G[Grafana] --> P
  G --> L
  G --> J
  P -->|alerts| A[Alertmanager]
  A -->|Bearer webhook| D[SQLite journal]
  D --> B[Verified snapshot]
```

## Ручная смена

```bash
export LAB_SECRETS="$HOME/.ggvpn-lab-secrets"
bash ops/secrets.sh   # один раз, каталог должен быть новым
lab=(docker compose -p ggvpn-lab -f compose.yaml -f ops/compose.yaml)
"${lab[@]}" up -d --build
"${lab[@]}" ps
```

Открыть [панель Grafana](http://127.0.0.1:13000/d/ggvpn-ops) под
`admin`. Пароль взять из файла `$LAB_SECRETS/grafana_password`.
Дождаться `lab_probe_success = 1` в [Prometheus](http://127.0.0.1:19090).
Для тренировки выполнить `"${lab[@]}" stop web`, дождаться срабатывания
[правила](monitoring/rules.yml) и пройти [инструкцию дежурного](INCIDENT.md).

| Сигнал | Как проверить |
|---|---|
| Доступность приложения | В Prometheus сравнить `lab_probe_success` и `up{job="synthetic"}` |
| Время запроса | `lab_probe_duration_seconds` измеряет HTTP со стороны пробы |
| Лог сбоя | В Grafana Explore выбрать Loki и запрос `{job="web-probe"} \|= "false"` |
| Трасса | Перейти по TraceID из лога или вставить ID в [Jaeger](http://127.0.0.1:16686) |
| Доставка | Проверить `lab_incident_transitions_total` и строки журнала |

Завершить через `"${lab[@]}" down`. Именованный том журнала сохраняется.
Метрики, дашборд-сессии, логи и трассы считаются временными. Для длительной
эксплуатации понадобятся политика хранения и отдельная защита телеметрии.

## Доступ и ротация

[Скрипт](secrets.sh) генерирует два независимых секрета по 32 случайных байта.
Compose монтирует каждый файл только нужным сервисам. Пароль получает Grafana,
токен — Alertmanager и journal. Каталог на хосте имеет режим 0700, файлы 0444
для разных UID внутри контейнеров. Администратор Docker имеет доступ к файлам.
Секреты хранятся на диске открытым текстом. Использовать только локальный стенд.
Webhook работает внутри сети Compose по HTTP. Публичных портов у него нет.

Для ротации указать в `LAB_SECRETS` новый каталог, повторить генерацию и выполнить
`"${lab[@]}" up -d --force-recreate grafana journal alertmanager`. Это пересоздаёт
Grafana с чистой временной БД. Проверить вход и провести тест уведомления перед
удалением старых файлов. Для отката вернуть прежний путь и пересоздать сервисы.

## Резервная копия и проверка восстановления

Копируется только журнал инцидентов. SQLite Online Backup API даёт согласованный
снимок работающей базы. Следующие команды сохраняют его за пределами тома.
Для работы с важными данными нужна отдельная зашифрованная площадка и доверенное
хранилище контрольных сумм. В этом опыте копия остаётся на той же машине.

```bash
umask 077
archive=$(mktemp -d "$HOME/ggvpn-backup.XXXXXXXX")
id=$(date -u +%Y%m%dT%H%M%SZ)
"${lab[@]}" exec -T journal python -B recovery.py "/data/${JOURNAL_FILE:-events.sqlite}" "/data/$id.sqlite" > "$archive/sha256"
"${lab[@]}" cp "journal:/data/$id.sqlite" "$archive/events.sqlite"
chmod 600 "$archive/events.sqlite"
echo "$archive"
```

Восстановление в новый файл. При переносе на другой хост сначала поднять пустой
стенд и задать путь `archive`. Проверка выполняется до смены активной базы.

```bash
restore_id="restore-$(date -u +%Y%m%dT%H%M%SZ)"
"${lab[@]}" exec -T journal sh -c 'umask 077; cat > "/data/$1.input"' sh "$restore_id" < "$archive/events.sqlite"
"${lab[@]}" exec -T journal python -B recovery.py "/data/$restore_id.input" "/data/$restore_id.sqlite" --sha256 "$(cat "$archive/sha256")"
"${lab[@]}" exec -T journal python -B -c 'import journal,sys; from pathlib import Path; print(journal.history(Path(sys.argv[1]))[-5:])' "/data/$restore_id.sqlite"
```

[Код восстановления](recovery.py) проверяет SHA-256, `integrity_check` и схему.
При занятом пути назначения операция завершается ошибкой. Сравнить время и число
событий с ожидаемыми. Переключение выполняется отдельно, только при необходимости.
События после снимка останутся в прежней базе.

```bash
export JOURNAL_FILE="$restore_id.sqlite"
"${lab[@]}" up -d --force-recreate journal
```

Сохранить имя активной базы для следующих запусков. Чтобы вернуть исходную,
снять переменную через `unset JOURNAL_FILE` и пересоздать journal.
Резервирование ручное. RPO зависит от возраста копии, RTO измеряется на учениях.

## Развёртывание

[Argo CD и OpenStack](DEPLOY.md) используют общие файлы настроек dev и stage.
Каждый вариант разворачивает веб-часть отдельно. Стек наблюдаемости относится
к локальному сценарию Compose.
