# GG VPN · Инфраструктура сервиса и проверка релизов в Kubernetes

[![Verify portfolio](https://github.com/Traaaable/ggvpn-devops-portfolio/actions/workflows/verify.yml/badge.svg)](https://github.com/Traaaable/ggvpn-devops-portfolio/actions/workflows/verify.yml)

GG VPN — сервис подписок с Telegram-ботом, личным кабинетом и оплатой.
В [разборе проекта](docs/CASE.md) я описал, как автоматизировал подключение
серверов через Terraform и Ansible и как использовал ИИ для анализа логов.

В открытой части проекта можно изучить [конфигурацию bot, web и worker](examples/ggvpn-app)
и [шаблон агента мониторинга](examples/ansible). Это обезличенные фрагменты.
Для экспериментов с Docker и Helm здесь есть отдельный стенд на статическом
Nginx. Он запускается без исходников сервиса и доступа к рабочей инфраструктуре.

## Что проверяет стенд

В исходном Helm chart имя ConfigMap было задано вручную. При смене имени
релиза Pod ссылался на отсутствующий ConfigMap. Ошибка проявлялась при установке,
хотя сам YAML оставался валидным.

Теперь Deployment и ConfigMap используют общий шаблон имени. Проверки идут на трёх уровнях.

1. [Контрактные тесты](tests/test_chart.py) сверяют ссылки между ресурсами
   после `helm template` для разных имён релиза и наборов параметров.
2. [Helm test](charts/ggvpn-web/templates/tests/test-connection.yaml) обращается
   к Service и сравнивает SHA-256 полученной страницы с ожидаемым значением.
3. [Интеграционный тест](scripts/integration.sh) устанавливает два релиза в одном
   namespace. Затем обновляет страницу и порт, воспроизводит сбой загрузки
   образа и возвращает последнюю проверенную ревизию.

| Задача | Где смотреть |
|---|---|
| Запустить Nginx от UID 101 с доступом на запись в `/tmp` | [Dockerfile](docker/web/Dockerfile) и [Compose](compose.yaml) |
| Проверить probes, лимиты, HPA, Ingress, PDB и NetworkPolicy | [Helm chart](charts/ggvpn-web) и [руководство](docs/RUNBOOK.md) |
| Сопоставить результаты с условиями испытаний | [Отчёт о локальных проверках](docs/VALIDATION.md) и [GitHub Actions](https://github.com/Traaaable/ggvpn-devops-portfolio/actions) |
| Посмотреть многоэтапную сборку Go-приложения | [DNSTT](examples/dnstt) |

## Docker: быстрый запуск

Нужны Docker Engine и Docker Compose v2. Команды выполняются из корня репозитория.

```bash
docker compose up -d --build --wait
curl -fsS http://127.0.0.1:18080/
curl -fsS http://127.0.0.1:18080/healthz
docker compose down
```

Порт доступен только на loopback. При занятом порте:
`PORTFOLIO_HTTP_PORT=18082 docker compose up -d --build --wait`.
Контейнеру не нужны `.env`, токены, SSH, Docker socket или пользовательские данные.

## Kubernetes: быстрый запуск

Нужны Helm 3.14+ либо Helm 4, kubectl и тестовый Kubernetes 1.27+.
Chart использует закреплённый официальный Nginx-образ, поэтому собирать
и публиковать свой образ для первого запуска не требуется.

```bash
# Просмотрите доступные контексты и выберите именно тестовый кластер.
kubectl config get-contexts
export KUBE_CONTEXT=your-test-context

helm --kube-context "$KUBE_CONTEXT" install demo charts/ggvpn-web \
  -n portfolio-demo --create-namespace -f values-dev.yaml --wait --timeout 180s
helm --kube-context "$KUBE_CONTEXT" test demo -n portfolio-demo --logs
kubectl --context "$KUBE_CONTEXT" -n portfolio-demo \
  port-forward svc/demo-ggvpn-web 18080:80
```

В другом терминале: `curl -fsS http://127.0.0.1:18080/`.
Остановка port-forward — `Ctrl+C`. Удаление:

```bash
helm --kube-context "$KUBE_CONTEXT" uninstall demo -n portfolio-demo
kubectl --context "$KUBE_CONTEXT" delete namespace portfolio-demo
```

Удаляйте namespace только если создали его специально для этой работы.

## Проверки

Для интеграционного сценария нужны Python 3, Bash, Helm и kubectl.

```bash
python3 -m venv .venv
. .venv/bin/activate
pip install -r requirements-dev.txt
bash scripts/check.sh
bash scripts/docker-smoke.sh
bash scripts/dnstt-smoke.sh
KUBE_CONTEXT=your-test-context bash scripts/integration.sh
```

Интеграционный скрипт создаёт уникальный namespace с ограничениями Pod Security,
проверяет два имени релиза, обновление содержимого и порта, намеренно неудачное
обновление и восстановление прежней версии. В конце удаляет свой namespace.
Не запускайте нагрузочные эксперименты на рабочем кластере.

Порядок обновления, диагностика и дополнительные проверки Ingress, HPA
и NetworkPolicy описаны в [руководстве по эксплуатации](docs/RUNBOOK.md).

## Происхождение кода

В основе стенда лежит учебный chart `ggvpn-web` версии 0.2.0 с шаблонами Helm.
Примеры Docker и Ansible адаптированы из GG VPN. При доработке стенда,
написании тестов и документации я использовал Codex.
